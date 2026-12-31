import SwiftUI
import UIKit

@main
struct MeloTubeApp: App {
    @StateObject private var player = Player()

    var body: some Scene {
        WindowGroup {
            RootView(player: player)
                .preferredColorScheme(.dark)
        }
    }
}

private enum AppTheme {
    static let bg = Color(red: 0.055, green: 0.055, blue: 0.098)       // #0E0E19
    static let panel = Color(red: 0.110, green: 0.106, blue: 0.180)    // #1C1B2E
    static let accent = Color(red: 0.745, green: 0.643, blue: 1.0)     // #BEA4FF
    static let accentDeep = Color(red: 0.19, green: 0.13, blue: 0.31)
    static let muted = Color(red: 0.667, green: 0.659, blue: 0.753)    // #AAA8C0
}

private enum MainTab: Hashable {
    case explore
    case library
    case queue
}

private enum LibraryFilter: String, CaseIterable, Identifiable {
    case liked = "Yêu thích"
    case offline = "Đã tải"
    case recent = "Gần đây"
    var id: String { rawValue }
}

struct RootView: View {
    @ObservedObject var player: Player
    @State private var selectedTab: MainTab = .explore
    @State private var showFullPlayer = false
    @State private var showSleepSheet = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                ExploreView(
                    player: player,
                    showSleepSheet: $showSleepSheet
                )
                .tag(MainTab.explore)
                .tabItem {
                    Label("Khám phá", systemImage: "magnifyingglass")
                }

                LibraryView(
                    player: player,
                    showSleepSheet: $showSleepSheet
                )
                .tag(MainTab.library)
                .tabItem {
                    Label("Thư viện", systemImage: "heart.fill")
                }

                QueueView(
                    player: player,
                    showSleepSheet: $showSleepSheet
                )
                .tag(MainTab.queue)
                .tabItem {
                    Label("Hàng đợi", systemImage: "list.bullet")
                }
            }
            .tint(AppTheme.accent)

            if player.current != nil {
                MiniPlayerBar(player: player) {
                    showFullPlayer = true
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 54)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: player.current != nil)
        .sheet(isPresented: $showFullPlayer) {
            FullPlayerSheet(
                player: player,
                showSleepSheet: $showSleepSheet
            )
        }
        .sheet(isPresented: $showSleepSheet) {
            SleepTimerSheet(player: player)
        }
    }
}

// MARK: - Explore & Search

private struct ExploreView: View {
    @ObservedObject var player: Player
    @Binding var showSleepSheet: Bool

    @State private var query = ""
    @State private var heading = ""
    @State private var results: [Song] = []
    @State private var searching = false
    @State private var searchError: String?
    @FocusState private var isFocused: Bool

    private let client = InnerTubeClient.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HeaderBar(
                    title: "MeloTube",
                    remaining: player.remaining,
                    onTimerTap: { showSleepSheet = true }
                )

                searchBar

                if let error = searchError ?? player.error {
                    Text(error)
                        .font(.callout)
                        .foregroundColor(.orange)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }

                if heading.isEmpty {
                    heroCard
                    moodGrid
                    if !player.recent.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Nghe gần đây")
                                .font(.title3.bold())
                            ForEach(Array(player.recent.prefix(6))) { song in
                                SongRow(
                                    song: song,
                                    player: player,
                                    onTap: { player.play(song, in: player.recent) }
                                )
                            }
                        }
                    }
                } else {
                    HStack {
                        Button {
                            withAnimation {
                                heading = ""
                                results = []
                                searchError = nil
                            }
                        } label: {
                            Label("Khám phá", systemImage: "chevron.left")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(AppTheme.accent)
                        }
                        Spacer()
                        if !results.isEmpty {
                            Button {
                                if let first = results.first {
                                    player.play(first, in: results)
                                }
                            } label: {
                                Label("Phát tất cả", systemImage: "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(AppTheme.accent)
                            }
                        }
                    }

                    Text(heading)
                        .font(.title3.bold())

                    if searching {
                        HStack(spacing: 10) {
                            ProgressView().tint(AppTheme.accent)
                            Text("Đang tìm trên YouTube...")
                                .foregroundColor(AppTheme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    } else if results.isEmpty {
                        Text("Không tìm thấy bài phù hợp. Thử từ khóa hoặc đường dẫn khác.")
                            .foregroundColor(AppTheme.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(results) { song in
                                SongRow(
                                    song: song,
                                    player: player,
                                    onTap: { player.play(song, in: results) }
                                )
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, player.current != nil ? 110 : 28)
        }
        .background(AppBackground())
        .scrollDismissesKeyboard(.immediately)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(AppTheme.muted)
            TextField("Tìm bài hát, ca sĩ hoặc dán link YouTube", text: $query)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($isFocused)
                .onSubmit { runSearch(query) }

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(AppTheme.muted)
                }
                .accessibilityLabel("Xóa từ khóa")
            }

            Button {
                if let pasted = UIPasteboard.general.string, !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    query = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                    runSearch(query)
                }
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.accent)
                    .padding(6)
                    .background(AppTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }
            .accessibilityLabel("Dán liên kết")
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(isFocused ? AppTheme.accent.opacity(0.75) : Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var heroCard: some View {
        ZStack(alignment: .leading) {
            LinearGradient(
                colors: [Color(red: 0.24, green: 0.16, blue: 0.42), Color(red: 0.10, green: 0.08, blue: 0.20)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(alignment: .leading, spacing: 12) {
                Label("GỢI Ý ĐÊM NAY", systemImage: "sparkles")
                    .font(.caption2.bold())
                    .tracking(1.4)
                    .foregroundColor(AppTheme.accent)
                Text("Lofi\nđêm khuya")
                    .font(.system(size: 34, weight: .heavy))
                    .lineSpacing(-2)
                Button {
                    runSearch("lofi Việt Nam nhẹ nhàng chill")
                } label: {
                    Label("Khám phá lofi", systemImage: "arrow.right")
                        .font(.subheadline.bold())
                        .foregroundColor(Color(red: 0.14, green: 0.09, blue: 0.22))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.95), in: Capsule())
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var moodGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nhạc theo tâm trạng")
                .font(.title3.bold())
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(MoodPreset.defaults) { mood in
                    Button {
                        query = mood.title
                        runSearch(mood.query, displayTitle: mood.title)
                    } label: {
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(colors: mood.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                            Image(systemName: mood.symbol)
                                .font(.title2)
                                .foregroundColor(.white.opacity(0.28))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(12)
                            Text(mood.title)
                                .font(.subheadline.bold())
                                .foregroundColor(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .padding(14)
                        }
                        .frame(height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.white.opacity(0.07), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func runSearch(_ raw: String, displayTitle: String? = nil) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isFocused = false
        searchError = nil
        player.error = nil

        if let playlistID = Song.parsePlaylistID(trimmed), !trimmed.contains("watch?v=") {
            heading = "Danh sách phát"
            searching = true
            results = []
            Task {
                defer { searching = false }
                do {
                    let items = try await client.playlist(id: playlistID)
                    results = items
                    if items.isEmpty {
                        searchError = "Danh sách phát này trống hoặc đang ở chế độ riêng tư."
                    }
                } catch {
                    searchError = (error as? LocalizedError)?.errorDescription ?? "Không tải được danh sách phát."
                }
            }
            return
        }

        if let videoID = Song.parseVideoID(trimmed) {
            let direct = Song(id: videoID, title: "YouTube · \(videoID)", artist: "YouTube")
            player.play(direct)
            query = ""
            if let playlistID = Song.parsePlaylistID(trimmed) {
                heading = "Danh sách phát"
                searching = true
                Task {
                    defer { searching = false }
                    if let items = try? await client.playlist(id: playlistID), !items.isEmpty {
                        results = items
                    }
                }
            }
            return
        }

        heading = displayTitle ?? "Kết quả · \(trimmed)"
        searching = true
        results = []
        Task {
            defer { searching = false }
            do {
                results = try await client.search(query: trimmed)
            } catch {
                searchError = (error as? LocalizedError)?.errorDescription ?? "Không tìm được trên YouTube."
            }
        }
    }
}

// MARK: - Library

private struct LibraryView: View {
    @ObservedObject var player: Player
    @Binding var showSleepSheet: Bool
    @State private var filter: LibraryFilter = .liked

    private var displayedSongs: [Song] {
        switch filter {
        case .liked:
            return player.liked
        case .offline:
            var seen = Set<String>()
            let combined = player.liked + player.recent + player.queue
            return combined.filter { song in
                guard player.cachedIDs.contains(song.id), !seen.contains(song.id) else { return false }
                seen.insert(song.id)
                return true
            }
        case .recent:
            return player.recent
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HeaderBar(
                    title: "Thư viện",
                    remaining: player.remaining,
                    onTimerTap: { showSleepSheet = true }
                )

                Picker("Bộ lọc", selection: $filter) {
                    ForEach(LibraryFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if filter == .offline {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bộ nhớ ngoại tuyến")
                                .font(.subheadline.bold())
                            Text("\(player.cachedIDs.count) bài · \(player.formattedCacheSize)")
                                .font(.caption)
                                .foregroundColor(AppTheme.muted)
                        }
                        Spacer()
                        if player.cacheSizeBytes > 0 {
                            Button("Xóa hết", role: .destructive) {
                                player.clearAllDownloads()
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    }
                    .padding(14)
                    .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 14))
                }

                if !displayedSongs.isEmpty {
                    Button {
                        if let first = displayedSongs.first {
                            player.play(first, in: displayedSongs)
                        }
                    } label: {
                        Label("Phát tất cả (\(displayedSongs.count))", systemImage: "play.fill")
                            .font(.subheadline.bold())
                            .foregroundColor(AppTheme.bg)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(AppTheme.accent, in: Capsule())
                    }
                }

                if displayedSongs.isEmpty {
                    Text(emptyMessage)
                        .foregroundColor(AppTheme.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(displayedSongs) { song in
                            SongRow(
                                song: song,
                                player: player,
                                onTap: { player.play(song, in: displayedSongs) }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, player.current != nil ? 110 : 28)
        }
        .background(AppBackground())
    }

    private var emptyMessage: String {
        switch filter {
        case .liked: return "Chưa có bài yêu thích. Nhấn biểu tượng trái tim để lưu bài."
        case .offline: return "Chưa có bài tải offline. Nhấn mũi tên xuống ở cạnh bài hát để tải."
        case .recent: return "Chưa có lịch sử nghe."
        }
    }
}

// MARK: - Queue

private struct QueueView: View {
    @ObservedObject var player: Player
    @Binding var showSleepSheet: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HeaderBar(
                title: "Hàng đợi",
                remaining: player.remaining,
                onTimerTap: { showSleepSheet = true }
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)

            HStack(spacing: 10) {
                TogglePill(
                    title: "Trộn bài",
                    systemImage: "shuffle",
                    active: player.shuffleEnabled,
                    action: { player.toggleShuffle() }
                )
                TogglePill(
                    title: player.repeatMode.label,
                    systemImage: player.repeatMode.systemImage,
                    active: player.repeatMode != .off,
                    action: { player.cycleRepeatMode() }
                )
                TogglePill(
                    title: "Gợi ý",
                    systemImage: "infinity",
                    active: player.autoplayRelated,
                    action: { player.toggleAutoplay() }
                )
            }
            .padding(.horizontal, 16)

            if player.queue.isEmpty {
                Spacer()
                Text("Hàng đợi đang trống.\nTìm một bài ở mục Khám phá để bắt đầu nghe.")
                    .foregroundColor(AppTheme.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 32)
                Spacer()
            } else {
                List {
                    ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, song in
                        Button {
                            player.play(song, in: player.queue)
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(player.current?.id == song.id ? AppTheme.accent : AppTheme.muted)
                                    .frame(width: 22)
                                ThumbnailView(url: song.thumbURL)
                                    .frame(width: 52, height: 38)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(song.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(player.current?.id == song.id ? AppTheme.accent : .white)
                                        .lineLimit(1)
                                    Text(song.artist)
                                        .font(.caption)
                                        .foregroundColor(AppTheme.muted)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if player.cachedIDs.contains(song.id) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.caption)
                                        .foregroundColor(AppTheme.accent)
                                }
                                if player.current?.id == song.id {
                                    Image(systemName: player.playing ? "waveform" : "pause.fill")
                                        .foregroundColor(AppTheme.accent)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(Color.clear)
                    }
                    .onDelete { offsets in
                        player.removeFromQueue(at: offsets)
                    }
                }
                .listStyle(.plain)
                .padding(.bottom, player.current != nil ? 96 : 0)
            }
        }
        .background(AppBackground())
    }
}

// MARK: - Full Player Sheet

private struct FullPlayerSheet: View {
    @ObservedObject var player: Player
    @Binding var showSleepSheet: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0

    private var song: Song? { player.current }

    var body: some View {
        VStack(spacing: 22) {
            Capsule()
                .fill(Color.white.opacity(0.25))
                .frame(width: 40, height: 5)
                .padding(.top, 10)

            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.title3.bold())
                        .padding(8)
                }
                Spacer()
                Text("Đang phát")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.muted)
                Spacer()
                Button { showSleepSheet = true } label: {
                    Image(systemName: player.remaining > 0 ? "moon.zzz.fill" : "moon.zzz")
                        .font(.title3)
                        .foregroundColor(player.remaining > 0 ? AppTheme.accent : .white)
                        .padding(8)
                }
            }

            if let song {
                ThumbnailView(url: song.artworkURL)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    .shadow(color: .black.opacity(0.45), radius: 20, y: 10)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(song.title)
                            .font(.title3.bold())
                            .lineLimit(2)
                        Text(song.artist)
                            .font(.subheadline)
                            .foregroundColor(AppTheme.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button { player.toggleDownload(song) } label: {
                        if player.downloadingIDs.contains(song.id) {
                            ProgressView().tint(AppTheme.accent)
                        } else {
                            Image(systemName: player.cachedIDs.contains(song.id) ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .font(.title2)
                                .foregroundColor(player.cachedIDs.contains(song.id) ? AppTheme.accent : AppTheme.muted)
                        }
                    }
                    Button { player.toggleLike(song) } label: {
                        Image(systemName: player.isLiked(song) ? "heart.fill" : "heart")
                            .font(.title2)
                            .foregroundColor(player.isLiked(song) ? AppTheme.accent : AppTheme.muted)
                    }
                }
            }

            if let error = player.error {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 6) {
                Slider(
                    value: Binding(
                        get: {
                            isScrubbing ? scrubValue : min(player.elapsed, max(1, player.duration))
                        },
                        set: { newValue in
                            scrubValue = newValue
                        }
                    ),
                    in: 0...max(1, player.duration),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if editing {
                            scrubValue = player.elapsed
                        } else {
                            player.seek(scrubValue)
                        }
                    }
                )
                .tint(AppTheme.accent)
                .disabled(player.duration <= 0)

                HStack {
                    Text(Song.formatTime(isScrubbing ? scrubValue : player.elapsed))
                    Spacer()
                    Text(Song.formatTime(player.duration))
                }
                .font(.caption.monospacedDigit())
                .foregroundColor(AppTheme.muted)
            }

            HStack(spacing: 24) {
                Button { player.toggleShuffle() } label: {
                    Image(systemName: "shuffle")
                        .font(.title3)
                        .foregroundColor(player.shuffleEnabled ? AppTheme.accent : AppTheme.muted)
                }
                Button { player.previousTrack() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title)
                }
                Button { player.toggle() } label: {
                    ZStack {
                        Circle()
                            .fill(AppTheme.accent)
                            .frame(width: 74, height: 74)
                        if player.loading {
                            ProgressView().tint(AppTheme.bg)
                        } else {
                            Image(systemName: player.playing ? "pause.fill" : "play.fill")
                                .font(.title)
                                .foregroundColor(AppTheme.bg)
                        }
                    }
                }
                Button { player.nextTrack(manual: true) } label: {
                    Image(systemName: "forward.fill")
                        .font(.title)
                }
                Button { player.cycleRepeatMode() } label: {
                    Image(systemName: player.repeatMode.systemImage)
                        .font(.title3)
                        .foregroundColor(player.repeatMode != .off ? AppTheme.accent : AppTheme.muted)
                }
            }

            if player.remaining > 0 {
                Label("Tự dừng sau \(Song.formatTime(Double(player.remaining)))", systemImage: "moon.zzz.fill")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(AppTheme.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AppTheme.accent.opacity(0.14), in: Capsule())
            }

            Spacer()
        }
        .padding(.horizontal, 22)
        .background(AppBackground())
        .tint(AppTheme.accent)
    }
}

// MARK: - Sleep Timer Sheet

private struct SleepTimerSheet: View {
    @ObservedObject var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var minutes = 30

    var body: some View {
        VStack(spacing: 22) {
            Text("Hẹn giờ dừng nhạc")
                .font(.title2.bold())

            HStack(spacing: 10) {
                ForEach([15, 30, 45, 60], id: \.self) { preset in
                    Button {
                        minutes = preset
                    } label: {
                        Text("\(preset)′")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(minutes == preset ? AppTheme.accent : AppTheme.panel, in: RoundedRectangle(cornerRadius: 12))
                            .foregroundColor(minutes == preset ? AppTheme.bg : .white)
                    }
                }
            }

            Stepper("\(minutes) phút", value: $minutes, in: 1...180)
                .padding()
                .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 12))

            Button {
                player.setSleepTimer(minutes: minutes)
                dismiss()
            } label: {
                Text("Bắt đầu hẹn giờ")
                    .font(.headline)
                    .foregroundColor(AppTheme.bg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(AppTheme.accent, in: Capsule())
            }

            if player.remaining > 0 {
                Button("Hủy hẹn giờ (\(Song.formatTime(Double(player.remaining))))", role: .destructive) {
                    player.setSleepTimer(minutes: 0)
                    dismiss()
                }
            }
        }
        .padding(24)
        .background(AppBackground())
        .presentationDetents([.medium])
        .tint(AppTheme.accent)
    }
}

// MARK: - Shared Components

private struct AppBackground: View {
    var body: some View {
        LinearGradient(
            colors: [AppTheme.accentDeep.opacity(0.65), AppTheme.bg, AppTheme.bg],
            startPoint: .topLeading,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

private struct HeaderBar: View {
    let title: String
    let remaining: Int
    let onTimerTap: () -> Void

    var body: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.title2.bold())
                    .foregroundColor(AppTheme.accent)
                Text(title)
                    .font(.title.bold())
            }
            Spacer()
            Button(action: onTimerTap) {
                Label(
                    remaining > 0 ? Song.formatTime(Double(remaining)) : "Hẹn giờ",
                    systemImage: "moon.zzz.fill"
                )
                .font(.caption.bold().monospacedDigit())
                .foregroundColor(remaining > 0 ? AppTheme.bg : AppTheme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    remaining > 0 ? AppTheme.accent : AppTheme.accent.opacity(0.14),
                    in: Capsule()
                )
            }
        }
    }
}

private struct MiniPlayerBar: View {
    @ObservedObject var player: Player
    let onTap: () -> Void

    var body: some View {
        if let song = player.current {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    ThumbnailView(url: song.thumbURL)
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(song.artist)
                            .font(.caption)
                            .foregroundColor(AppTheme.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button { player.toggle() } label: {
                        ZStack {
                            Circle()
                                .fill(AppTheme.accent)
                                .frame(width: 38, height: 38)
                            if player.loading {
                                ProgressView().tint(AppTheme.bg)
                            } else {
                                Image(systemName: player.playing ? "pause.fill" : "play.fill")
                                    .font(.subheadline.bold())
                                    .foregroundColor(AppTheme.bg)
                            }
                        }
                    }
                    Button { player.nextTrack(manual: true) } label: {
                        Image(systemName: "forward.fill")
                            .font(.subheadline)
                            .padding(8)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                GeometryReader { geo in
                    let ratio = player.duration > 0 ? min(1, max(0, player.elapsed / player.duration)) : 0
                    ZStack(alignment: .leading) {
                        Color.white.opacity(0.12)
                        AppTheme.accent.frame(width: geo.size.width * ratio)
                    }
                }
                .frame(height: 2)
            }
            .background(AppTheme.panel.opacity(0.96), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
            .onTapGesture(perform: onTap)
        }
    }
}

private struct SongRow: View {
    let song: Song
    @ObservedObject var player: Player
    let onTap: () -> Void

    var body: some View {
        let isActive = player.current?.id == song.id
        let isCached = player.cachedIDs.contains(song.id)
        let isDownloading = player.downloadingIDs.contains(song.id)

        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    ZStack(alignment: .bottomTrailing) {
                        ThumbnailView(url: song.thumbURL)
                            .frame(width: 72, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        if let text = song.durationText, !text.isEmpty {
                            Text(text)
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                                .padding(4)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(song.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(isActive ? AppTheme.accent : .white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(song.artist)
                            .font(.caption)
                            .foregroundColor(AppTheme.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            Button { player.toggleDownload(song) } label: {
                if isDownloading {
                    ProgressView()
                        .scaleEffect(0.8)
                        .tint(AppTheme.accent)
                        .frame(width: 28, height: 28)
                } else {
                    Image(systemName: isCached ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .font(.body)
                        .foregroundColor(isCached ? AppTheme.accent : AppTheme.muted)
                        .frame(width: 28, height: 28)
                }
            }

            Button { player.toggleLike(song) } label: {
                Image(systemName: player.isLiked(song) ? "heart.fill" : "heart")
                    .font(.body)
                    .foregroundColor(player.isLiked(song) ? AppTheme.accent : AppTheme.muted)
                    .frame(width: 28, height: 28)
            }
        }
        .contextMenu {
            Button {
                player.appendToQueue(song)
            } label: {
                Label("Thêm vào hàng đợi", systemImage: "text.append")
            }
            Button {
                player.toggleDownload(song)
            } label: {
                Label(isCached ? "Xóa bản tải offline" : "Tải nghe offline", systemImage: isCached ? "trash" : "arrow.down.circle")
            }
            Button {
                player.toggleLike(song)
            } label: {
                Label(player.isLiked(song) ? "Bỏ yêu thích" : "Yêu thích", systemImage: player.isLiked(song) ? "heart.slash" : "heart")
            }
        }
    }
}

private struct TogglePill: View {
    let title: String
    let systemImage: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundColor(active ? AppTheme.bg : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(active ? AppTheme.accent : AppTheme.panel, in: Capsule())
        }
    }
}

private struct ThumbnailView: View {
    let url: URL?

    var body: some View {
        ZStack {
            AppTheme.panel
            Image(systemName: "music.note")
                .foregroundColor(AppTheme.muted.opacity(0.6))
            if let url {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    }
                }
            }
        }
        .clipped()
    }
}
