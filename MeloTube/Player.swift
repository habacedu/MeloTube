import UIKit
import AVFoundation
import MediaPlayer
import SwiftUI

@MainActor final class Player: NSObject, ObservableObject {
    @Published var liked: [Song] = []
    @Published var recent: [Song] = []
    @Published var queue: [Song] = []
    @Published var current: Song?
    @Published var currentIndex: Int = -1
    @Published var playing = false
    @Published var loading = false
    @Published var error: String?
    @Published var elapsed: Double = 0
    @Published var duration: Double = 0
    @Published var remaining: Int = 0
    @Published var repeatMode: RepeatMode = .all
    @Published var shuffleEnabled = false
    @Published var autoplayRelated = true
    @Published var cachedIDs: Set<String> = []
    @Published var downloadingIDs: Set<String> = []
    @Published var cacheSizeBytes: Int64 = 0

    private let audio = AVPlayer()
    private let session = AVAudioSession.sharedInstance()
    private let client = InnerTubeClient.shared
    private let cache = AudioCache.shared

    private var timeObserver: Any?
    private var sleepTimer: Timer?
    private var sleepDeadline: Date?
    private var playJob: Task<Void, Never>?
    private var prefetchJob: Task<Void, Never>?
    private var artworkJob: Task<Void, Never>?
    private var generation = UUID()
    private var prefetched: (id: String, stream: StreamInfo)?
    private var currentStreamExpiresAt: Date?
    private var currentArtwork: MPMediaItemArtwork?
    private var currentArtworkID: String?
    private var wasPlayingBeforeInterruption = false
    private var isTransitioning = false
    private var isOfflineCurrent = false

    private enum Keys {
        static let liked = "melotube.v2.liked"
        static let recent = "melotube.v2.recent"
        static let queue = "melotube.v2.queue"
        static let legacySongs = "songs"
        static let repeatMode = "melotube.v2.repeatMode"
        static let shuffle = "melotube.v2.shuffle"
        static let autoplay = "melotube.v2.autoplay"
    }

    override init() {
        super.init()
        loadState()
        audio.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        configureObservers()
        Task { await refreshCacheState() }
    }

    // MARK: - Setup

    private func loadState() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Keys.liked),
           let decoded = try? JSONDecoder().decode([Song].self, from: data) {
            liked = decoded
        } else if let legacy = defaults.data(forKey: Keys.legacySongs),
                  let decoded = try? JSONDecoder().decode([Song].self, from: legacy) {
            liked = decoded
        }

        if let data = defaults.data(forKey: Keys.recent),
           let decoded = try? JSONDecoder().decode([Song].self, from: data) {
            recent = decoded
        }

        if let data = defaults.data(forKey: Keys.queue),
           let decoded = try? JSONDecoder().decode([Song].self, from: data) {
            queue = decoded
        }

        if let raw = defaults.string(forKey: Keys.repeatMode),
           let mode = RepeatMode(rawValue: raw) {
            repeatMode = mode
        }

        if defaults.object(forKey: Keys.shuffle) != nil {
            shuffleEnabled = defaults.bool(forKey: Keys.shuffle)
        }

        if defaults.object(forKey: Keys.autoplay) != nil {
            autoplayRelated = defaults.bool(forKey: Keys.autoplay)
        }
    }

    private func save(_ songs: [Song], key: String) {
        if let data = try? JSONEncoder().encode(songs) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func configureAudioSession() {
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            // Will retry on explicit resume()
        }
    }

    private func configureRemoteCommands() {
        let remote = MPRemoteCommandCenter.shared()
        bind(remote.playCommand) { $0.resume() }
        bind(remote.pauseCommand) { $0.pause() }
        bind(remote.togglePlayPauseCommand) { $0.toggle() }
        bind(remote.nextTrackCommand) { $0.nextTrack(manual: true) }
        bind(remote.previousTrackCommand) { $0.previousTrack() }

        remote.changePlaybackPositionCommand.isEnabled = true
        remote.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                self.seek(posEvent.positionTime)
            }
            return .success
        }
    }

    private func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
        command.isEnabled = true
        command.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in action(self) }
            return .success
        }
    }

    private func configureObservers() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(itemEnded(_:)),
            name: .AVPlayerItemDidPlayToEndTime,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(itemFailed(_:)),
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: session
        )
        center.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: session
        )
        center.addObserver(
            self,
            selector: #selector(appDidBecomeActive(_:)),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = audio.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.handleTimeUpdate(time)
            }
        }
    }

    // MARK: - Periodic Updates & Sleep Timer

    private func handleTimeUpdate(_ time: CMTime) {
        if checkSleepExpired() { return }

        guard let item = audio.currentItem else { return }

        if item.status == .failed || item.error != nil {
            handleItemFailure()
            return
        }

        let sec = time.seconds
        if sec.isFinite {
            elapsed = max(0, sec)
        }

        let itemDur = item.duration.seconds
        if itemDur.isFinite && itemDur > 0 {
            duration = itemDur
        } else if let fallback = current?.durationSeconds, fallback > 0 {
            duration = fallback
        }

        if duration > 20 && (duration - elapsed) <= 25 {
            prefetchNextIfNeeded()
        }

        if playing {
            publishNowPlaying()
        }
    }

    func setSleepTimer(minutes: Int) {
        sleepTimer?.invalidate()
        sleepTimer = nil

        if minutes <= 0 {
            sleepDeadline = nil
            remaining = 0
            return
        }

        let seconds = minutes * 60
        sleepDeadline = Date().addingTimeInterval(TimeInterval(seconds))
        remaining = seconds

        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkSleepExpired()
            }
        }
    }

    @discardableResult
    private func checkSleepExpired() -> Bool {
        guard let deadline = sleepDeadline else { return false }
        let left = deadline.timeIntervalSinceNow
        if left <= 0 {
            setSleepTimer(minutes: 0)
            stopPlayback(deactivateSession: true)
            return true
        }
        remaining = Int(ceil(left))
        return false
    }

    // MARK: - Queue & Library Management

    func isLiked(_ song: Song) -> Bool {
        liked.contains { $0.id == song.id }
    }

    func toggleLike(_ song: Song) {
        if let idx = liked.firstIndex(where: { $0.id == song.id }) {
            liked.remove(at: idx)
        } else {
            liked.insert(song, at: 0)
        }
        save(liked, key: Keys.liked)
    }

    func remember(_ song: Song) {
        recent.removeAll { $0.id == song.id }
        recent.insert(song, at: 0)
        if recent.count > 60 {
            recent = Array(recent.prefix(60))
        }
        save(recent, key: Keys.recent)
    }

    func appendToQueue(_ song: Song) {
        guard !queue.contains(where: { $0.id == song.id }) else { return }
        queue.append(song)
        save(queue, key: Keys.queue)
        if current == nil {
            play(song, in: queue)
        }
    }

    func removeFromQueue(at offsets: IndexSet) {
        let removedCurrent = currentIndex >= 0 && offsets.contains(currentIndex)
        queue.remove(atOffsets: offsets)
        save(queue, key: Keys.queue)
        if removedCurrent {
            if queue.isEmpty {
                current = nil
                currentIndex = -1
                stopPlayback(deactivateSession: true)
            } else {
                let nextIdx = min(currentIndex, queue.count - 1)
                play(queue[nextIdx], in: queue)
            }
        } else if let current {
            currentIndex = queue.firstIndex(where: { $0.id == current.id }) ?? -1
        }
    }

    func toggleShuffle() {
        shuffleEnabled.toggle()
        UserDefaults.standard.set(shuffleEnabled, forKey: Keys.shuffle)
        prefetched = nil
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
        UserDefaults.standard.set(repeatMode.rawValue, forKey: Keys.repeatMode)
        prefetched = nil
    }

    func toggleAutoplay() {
        autoplayRelated.toggle()
        UserDefaults.standard.set(autoplayRelated, forKey: Keys.autoplay)
    }

    // MARK: - Playback Core (Keep AVAudioSession alive across track switches!)

    func play(_ song: Song, in newQueue: [Song]? = nil, seekTo startPosition: Double = 0) {
        guard !checkSleepExpired() else { return }

        if let newQueue, !newQueue.isEmpty {
            queue = newQueue
            save(queue, key: Keys.queue)
        } else if !queue.contains(where: { $0.id == song.id }) {
            queue.append(song)
            save(queue, key: Keys.queue)
        }

        currentIndex = queue.firstIndex(where: { $0.id == song.id }) ?? -1
        current = song
        error = nil
        loading = true
        elapsed = startPosition
        duration = song.durationSeconds ?? 0
        isTransitioning = true

        // Cancel only pending resolve tasks — DO NOT deactivate AVAudioSession!
        generation = UUID()
        let token = generation
        playJob?.cancel()
        prefetchJob?.cancel()
        audio.pause()

        ensureArtwork(for: song)
        publishNowPlaying()

        let taskID = UIApplication.shared.beginBackgroundTask(withName: "MeloTubeTrackSwitch") { }

        playJob = Task {
            defer {
                if taskID != .invalid {
                    UIApplication.shared.endBackgroundTask(taskID)
                }
            }

            do {
                let item: AVPlayerItem
                var resolvedTitle = song.title
                var resolvedArtist = song.artist
                var resolvedDuration = song.durationSeconds

                if let localURL = await cache.localURL(for: song.id) {
                    isOfflineCurrent = true
                    currentStreamExpiresAt = nil
                    item = AVPlayerItem(url: localURL)
                } else {
                    isOfflineCurrent = false
                    let stream: StreamInfo
                    if let cached = prefetched, cached.id == song.id, cached.stream.expiresAt > Date() {
                        stream = cached.stream
                        prefetched = nil
                    } else {
                        stream = try await client.resolveStream(videoID: song.id)
                    }
                    guard !Task.isCancelled, token == generation, !checkSleepExpired() else { return }

                    currentStreamExpiresAt = stream.expiresAt
                    if let t = stream.title, !t.isEmpty { resolvedTitle = t }
                    if let a = stream.author, !a.isEmpty { resolvedArtist = a }
                    if let d = stream.durationSeconds, d > 0 { resolvedDuration = d }

                    let asset = AVURLAsset(
                        url: stream.url,
                        options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]
                    )
                    item = AVPlayerItem(asset: asset)
                }

                guard !Task.isCancelled, token == generation, !checkSleepExpired() else { return }

                let updated = Song(
                    id: song.id,
                    title: resolvedTitle,
                    artist: resolvedArtist,
                    durationText: resolvedDuration.map(Song.formatTime) ?? song.durationText,
                    durationSeconds: resolvedDuration
                )
                current = updated
                if let idx = queue.firstIndex(where: { $0.id == updated.id }) {
                    queue[idx] = updated
                    currentIndex = idx
                    save(queue, key: Keys.queue)
                }
                if let idx = liked.firstIndex(where: { $0.id == updated.id }) {
                    liked[idx] = updated
                    save(liked, key: Keys.liked)
                }
                remember(updated)
                if let d = resolvedDuration, d > 0 { duration = d }

                audio.replaceCurrentItem(with: item)
                if startPosition > 1 {
                    await audio.seek(to: CMTime(seconds: startPosition, preferredTimescale: 600))
                }

                loading = false
                isTransitioning = false
                startAudioSessionAndPlay()
            } catch {
                guard token == generation else { return }
                loading = false
                isTransitioning = false
                playing = false
                self.error = (error as? LocalizedError)?.errorDescription ?? "Không phát được bài này. Thử bài khác."
                publishNowPlaying()
            }
        }
    }

    private func startAudioSessionAndPlay() {
        guard !checkSleepExpired() else { return }
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            audio.play()
            playing = true
            publishNowPlaying()
        } catch {
            self.error = "Không kích hoạt được âm thanh nền trên iPhone."
        }
    }

    func toggle() {
        if loading {
            stopPlayback(deactivateSession: false)
            return
        }
        if playing {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        guard !checkSleepExpired() else { return }

        guard let currentItem = audio.currentItem else {
            if let song = current ?? queue.first ?? recent.first {
                play(song)
            }
            return
        }

        let expired = !isOfflineCurrent && (currentStreamExpiresAt.map { $0 <= Date() } ?? false)
        if expired || currentItem.status == .failed {
            if let song = current {
                play(song, seekTo: elapsed)
            }
            return
        }

        startAudioSessionAndPlay()
    }

    func pause() {
        wasPlayingBeforeInterruption = false
        audio.pause()
        playing = false
        publishNowPlaying()
    }

    private func stopPlayback(deactivateSession: Bool) {
        generation = UUID()
        playJob?.cancel()
        prefetchJob?.cancel()
        loading = false
        isTransitioning = false
        audio.pause()
        playing = false
        publishNowPlaying()
        if deactivateSession {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func seek(_ value: Double) {
        let clamped = max(0, min(value, max(1, duration)))
        elapsed = clamped
        audio.seek(to: CMTime(seconds: clamped, preferredTimescale: 600))
        publishNowPlaying()
    }

    func previousTrack() {
        guard !checkSleepExpired() else { return }
        if elapsed > 4 {
            seek(0)
            return
        }
        guard !queue.isEmpty else { return }
        let idx = currentIndex >= 0 ? currentIndex : 0
        let prevIdx = (idx - 1 + queue.count) % queue.count
        play(queue[prevIdx])
    }

    func nextTrack(manual: Bool) {
        guard !checkSleepExpired() else { return }

        if !manual && repeatMode == .one, let current {
            seek(0)
            startAudioSessionAndPlay()
            return
        }

        if let next = computeNextSong(manual: manual) {
            play(next)
            return
        }

        // Queue ended: try autoplay related if enabled
        if autoplayRelated, let current {
            let taskID = UIApplication.shared.beginBackgroundTask(withName: "MeloTubeAutoplay") { }
            loading = true
            Task {
                defer {
                    if taskID != .invalid {
                        UIApplication.shared.endBackgroundTask(taskID)
                    }
                }
                if let related = try? await client.related(videoID: current.id), !related.isEmpty {
                    let existingIDs = Set(queue.map(\.id))
                    let fresh = related.filter { !existingIDs.contains($0.id) }
                    if let first = fresh.first ?? related.first {
                        queue.append(contentsOf: fresh.isEmpty ? [first] : fresh)
                        save(queue, key: Keys.queue)
                        play(first)
                        return
                    }
                }
                loading = false
                stopPlayback(deactivateSession: true)
            }
            return
        }

        stopPlayback(deactivateSession: true)
    }

    private func computeNextSong(manual: Bool) -> Song? {
        guard !queue.isEmpty else { return nil }

        if shuffleEnabled && queue.count > 1 {
            let candidates = queue.indices.filter { $0 != currentIndex }
            if let pick = candidates.randomElement() {
                return queue[pick]
            }
        }

        let idx = currentIndex >= 0 ? currentIndex : -1
        let nextIdx = idx + 1
        if nextIdx < queue.count {
            return queue[nextIdx]
        }
        if repeatMode == .all || manual {
            return queue.first
        }
        return nil
    }

    // MARK: - Prefetch

    private func prefetchNextIfNeeded() {
        guard prefetchJob == nil,
              !shuffleEnabled,
              repeatMode != .one,
              let next = computeNextSong(manual: false),
              next.id != current?.id,
              prefetched?.id != next.id,
              !cachedIDs.contains(next.id) else {
            return
        }

        prefetchJob = Task {
            defer { prefetchJob = nil }
            if let stream = try? await client.resolveStream(videoID: next.id) {
                prefetched = (next.id, stream)
            }
        }
    }

    // MARK: - Offline Cache

    func refreshCacheState() async {
        cachedIDs = await cache.cachedIDs()
        cacheSizeBytes = await cache.totalSizeBytes()
    }

    func toggleDownload(_ song: Song) {
        if cachedIDs.contains(song.id) {
            Task {
                await cache.delete(videoID: song.id)
                await refreshCacheState()
            }
            return
        }

        guard !downloadingIDs.contains(song.id) else { return }
        downloadingIDs.insert(song.id)
        error = nil

        Task {
            defer { downloadingIDs.remove(song.id) }
            do {
                let stream = try await client.resolveStream(videoID: song.id)
                _ = try await cache.download(videoID: song.id, stream: stream)
                await refreshCacheState()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "Không tải được bài này."
            }
        }
    }

    func clearAllDownloads() {
        Task {
            await cache.clearAll()
            await refreshCacheState()
        }
    }

    var formattedCacheSize: String {
        ByteCountFormatter.string(fromByteCount: cacheSizeBytes, countStyle: .file)
    }

    // MARK: - Notifications

    @objc private func itemEnded(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem,
              item === audio.currentItem,
              !isTransitioning,
              !checkSleepExpired() else {
            return
        }
        nextTrack(manual: false)
    }

    @objc private func itemFailed(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem, item === audio.currentItem else { return }
        handleItemFailure()
    }

    private func handleItemFailure() {
        guard !loading else { return }
        if !isOfflineCurrent, let song = current,
           let expires = currentStreamExpiresAt, expires <= Date() {
            play(song, seekTo: elapsed)
            return
        }
        playing = false
        error = "Không phát được bài này. Nhấn thử lại hoặc chọn bài khác."
        publishNowPlaying()
    }

    @objc private func appDidBecomeActive(_ note: Notification) {
        checkSleepExpired()
        if playing { publishNowPlaying() }
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = playing
            audio.pause()
            playing = false
            publishNowPlaying()
        case .ended:
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if wasPlayingBeforeInterruption && options.contains(.shouldResume) {
                resume()
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    @objc private func handleRouteChange(_ note: Notification) {
        guard let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
              reason == .oldDeviceUnavailable else {
            return
        }
        pause()
    }

    // MARK: - Now Playing & Artwork

    private func ensureArtwork(for song: Song) {
        guard currentArtworkID != song.id else { return }
        currentArtworkID = song.id
        currentArtwork = nil
        artworkJob?.cancel()

        guard let url = song.artworkURL else { return }
        artworkJob = Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data),
                  currentArtworkID == song.id else {
                return
            }
            currentArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            publishNowPlaying()
        }
    }

    private func publishNowPlaying() {
        guard let current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.artist,
            MPMediaItemPropertyPlaybackDuration: max(0, duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsed),
            MPNowPlayingInfoPropertyPlaybackRate: playing ? max(audio.rate, 1.0) : 0.0
        ]
        if let artwork = currentArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
