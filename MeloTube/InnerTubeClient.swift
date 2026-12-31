import Foundation

enum InnerTubeError: LocalizedError {
    case invalidURL
    case badResponse(Int)
    case unplayable(String)
    case noStream
    case emptyResults

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Liên kết YouTube không hợp lệ."
        case .badResponse(let code):
            return "YouTube trả về mã lỗi \(code). Thử lại sau."
        case .unplayable(let reason):
            return reason.isEmpty ? "Video này không phát được." : reason
        case .noStream:
            return "Không tìm thấy luồng âm thanh trực tiếp cho bài này."
        case .emptyResults:
            return "Không tìm thấy bài hát phù hợp."
        }
    }
}

actor InnerTubeClient {
    static let shared = InnerTubeClient()

    private let session: URLSession

    private struct ClientProfile {
        let clientName: String
        let clientVersion: String
        let headerClientName: String
        let userAgent: String
        let contextClient: [String: Any]
    }

    private let playerProfiles: [ClientProfile] = [
        ClientProfile(
            clientName: "ANDROID_VR",
            clientVersion: "1.60.19",
            headerClientName: "28",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            contextClient: [
                "clientName": "ANDROID_VR",
                "clientVersion": "1.60.19",
                "androidSdkVersion": 32,
                "osName": "Android",
                "osVersion": "12L",
                "deviceMake": "Oculus",
                "deviceModel": "Quest 3",
                "hl": "vi",
                "gl": "VN"
            ]
        ),
        ClientProfile(
            clientName: "IOS",
            clientVersion: "20.10.4",
            headerClientName: "5",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_1 like Mac OS X;)",
            contextClient: [
                "clientName": "IOS",
                "clientVersion": "20.10.4",
                "deviceMake": "Apple",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.3.1.22D72",
                "hl": "vi",
                "gl": "VN"
            ]
        )
    ]

    private let webProfile = ClientProfile(
        clientName: "WEB",
        clientVersion: "2.20250220.00.00",
        headerClientName: "1",
        userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36",
        contextClient: [
            "clientName": "WEB",
            "clientVersion": "2.20250220.00.00",
            "hl": "vi",
            "gl": "VN"
        ]
    )

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    // MARK: - Resolve playable audio stream

    func resolveStream(videoID: String) async throws -> StreamInfo {
        guard Song.isValidVideoID(videoID) else { throw InnerTubeError.invalidURL }

        var lastError: Error = InnerTubeError.noStream

        for profile in playerProfiles {
            do {
                let body: [String: Any] = [
                    "context": ["client": profile.contextClient],
                    "videoId": videoID,
                    "contentCheckOk": true,
                    "racyCheckOk": true
                ]
                let json = try await post(endpoint: "player", body: body, profile: profile)
                return try parseStream(from: json, profile: profile)
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    private func parseStream(from json: [String: Any], profile: ClientProfile) throws -> StreamInfo {
        let playability = json["playabilityStatus"] as? [String: Any]
        let status = playability?["status"] as? String ?? ""
        if status != "OK" {
            let reason = (playability?["reason"] as? String) ?? ""
            throw InnerTubeError.unplayable(reason)
        }

        let details = json["videoDetails"] as? [String: Any]
        let title = details?["title"] as? String
        let author = details?["author"] as? String
        let lengthSeconds = (details?["lengthSeconds"] as? String).flatMap(Double.init)

        guard let streaming = json["streamingData"] as? [String: Any] else {
            throw InnerTubeError.noStream
        }

        let adaptive = (streaming["adaptiveFormats"] as? [[String: Any]]) ?? []
        let muxed = (streaming["formats"] as? [[String: Any]]) ?? []
        let allFormats = adaptive + muxed

        let headers = ["User-Agent": profile.userAgent]

        // 1. Prefer direct audio/mp4 (standard stereo mp4a.40.2 first, then any audio/mp4 by bitrate)
        let audioCandidates = allFormats.compactMap { item -> (URL, String, Int, Bool)? in
            guard item["signatureCipher"] == nil,
                  item["cipher"] == nil,
                  let rawURL = item["url"] as? String,
                  let url = URL(string: rawURL),
                  let mime = item["mimeType"] as? String,
                  mime.lowercased().hasPrefix("audio/mp4") else {
                return nil
            }
            let bitrate = (item["bitrate"] as? Int) ?? (item["averageBitrate"] as? Int) ?? 0
            let isAAC = mime.lowercased().contains("mp4a.40.2") || mime.lowercased().contains("mp4a.40.5")
            return (url, mime, bitrate, isAAC)
        }

        if let bestAudio = audioCandidates.max(by: { lhs, rhs in
            if lhs.3 != rhs.3 { return !lhs.3 && rhs.3 }
            return lhs.2 < rhs.2
        }) {
            return StreamInfo(
                url: bestAudio.0,
                mimeType: bestAudio.1,
                bitrate: bestAudio.2,
                isHLS: false,
                expiresAt: parseExpiry(from: bestAudio.0),
                headers: headers,
                title: title,
                author: author,
                durationSeconds: lengthSeconds
            )
        }

        // 2. Fallback: direct muxed video/mp4 (e.g. itag 18)
        let muxedCandidates = allFormats.compactMap { item -> (URL, String, Int)? in
            guard item["signatureCipher"] == nil,
                  item["cipher"] == nil,
                  let rawURL = item["url"] as? String,
                  let url = URL(string: rawURL),
                  let mime = item["mimeType"] as? String,
                  mime.lowercased().hasPrefix("video/mp4") else {
                return nil
            }
            let bitrate = (item["bitrate"] as? Int) ?? (item["averageBitrate"] as? Int) ?? 0
            return (url, mime, bitrate)
        }

        if let bestMuxed = muxedCandidates.max(by: { $0.2 < $1.2 }) {
            return StreamInfo(
                url: bestMuxed.0,
                mimeType: bestMuxed.1,
                bitrate: bestMuxed.2,
                isHLS: false,
                expiresAt: parseExpiry(from: bestMuxed.0),
                headers: headers,
                title: title,
                author: author,
                durationSeconds: lengthSeconds
            )
        }

        // 3. Fallback: HLS manifest
        if let hlsRaw = streaming["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsRaw) {
            return StreamInfo(
                url: hlsURL,
                mimeType: "application/x-mpegURL",
                bitrate: 0,
                isHLS: true,
                expiresAt: Date().addingTimeInterval(3600),
                headers: headers,
                title: title,
                author: author,
                durationSeconds: lengthSeconds
            )
        }

        throw InnerTubeError.noStream
    }

    private func parseExpiry(from url: URL) -> Date {
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let raw = items.first(where: { $0.name == "expire" })?.value,
           let ts = TimeInterval(raw) {
            return Date(timeIntervalSince1970: ts - 300)
        }
        return Date().addingTimeInterval(3.5 * 3600)
    }

    // MARK: - Search

    func search(query: String) async throws -> [Song] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let body: [String: Any] = [
            "context": ["client": webProfile.contextClient],
            "query": trimmed
        ]
        let json = try await post(endpoint: "search", body: body, profile: webProfile)

        var renderers: [[String: Any]] = []
        collectDicts(in: json, forKey: "videoRenderer", into: &renderers)

        var seen = Set<String>()
        var songs: [Song] = []

        for r in renderers {
            guard let id = r["videoId"] as? String,
                  Song.isValidVideoID(id),
                  !seen.contains(id),
                  let lengthText = extractText(r["lengthText"]),
                  !lengthText.isEmpty else {
                continue
            }
            seen.insert(id)
            let title = extractText(r["title"]) ?? id
            let artist = extractText(r["ownerText"])
                ?? extractText(r["longBylineText"])
                ?? extractText(r["shortBylineText"])
                ?? "YouTube"
            songs.append(
                Song(
                    id: id,
                    title: title,
                    artist: artist,
                    durationText: lengthText,
                    durationSeconds: Song.parseDurationText(lengthText)
                )
            )
            if songs.count >= 25 { break }
        }

        return songs
    }

    // MARK: - Playlist

    func playlist(id: String) async throws -> [Song] {
        let browseID = id.hasPrefix("VL") ? id : "VL" + id
        let body: [String: Any] = [
            "context": ["client": webProfile.contextClient],
            "browseId": browseID
        ]
        let json = try await post(endpoint: "browse", body: body, profile: webProfile)

        var renderers: [[String: Any]] = []
        collectDicts(in: json, forKey: "playlistVideoRenderer", into: &renderers)

        var seen = Set<String>()
        var songs: [Song] = []

        for r in renderers {
            guard let vid = r["videoId"] as? String,
                  Song.isValidVideoID(vid),
                  !seen.contains(vid) else {
                continue
            }
            seen.insert(vid)
            let title = extractText(r["title"]) ?? vid
            let artist = extractText(r["shortBylineText"]) ?? "YouTube"
            let lengthText = extractText(r["lengthText"])
            songs.append(
                Song(
                    id: vid,
                    title: title,
                    artist: artist,
                    durationText: lengthText,
                    durationSeconds: Song.parseDurationText(lengthText)
                )
            )
            if songs.count >= 100 { break }
        }

        return songs
    }

    // MARK: - Related / Autoplay

    func related(videoID: String) async throws -> [Song] {
        guard Song.isValidVideoID(videoID) else { return [] }
        let body: [String: Any] = [
            "context": ["client": webProfile.contextClient],
            "videoId": videoID
        ]
        let json = try await post(endpoint: "next", body: body, profile: webProfile)

        var renderers: [[String: Any]] = []
        collectDicts(in: json, forKey: "compactVideoRenderer", into: &renderers)

        var seen = Set<String>([videoID])
        var songs: [Song] = []

        for r in renderers {
            guard let vid = r["videoId"] as? String,
                  Song.isValidVideoID(vid),
                  !seen.contains(vid),
                  let lengthText = extractText(r["lengthText"]),
                  !lengthText.isEmpty else {
                continue
            }
            seen.insert(vid)
            let title = extractText(r["title"]) ?? vid
            let artist = extractText(r["longBylineText"])
                ?? extractText(r["shortBylineText"])
                ?? "YouTube"
            songs.append(
                Song(
                    id: vid,
                    title: title,
                    artist: artist,
                    durationText: lengthText,
                    durationSeconds: Song.parseDurationText(lengthText)
                )
            )
            if songs.count >= 15 { break }
        }

        return songs
    }

    // MARK: - Networking & JSON Helpers

    private func post(endpoint: String, body: [String: Any], profile: ClientProfile) async throws -> [String: Any] {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw InnerTubeError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(profile.headerClientName, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(profile.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw InnerTubeError.badResponse(0)
        }
        guard (200...299).contains(http.statusCode) else {
            throw InnerTubeError.badResponse(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.badResponse(http.statusCode)
        }
        return json
    }

    private func collectDicts(in node: Any, forKey target: String, into results: inout [[String: Any]]) {
        if let dict = node as? [String: Any] {
            if let match = dict[target] as? [String: Any] {
                results.append(match)
            }
            for (_, value) in dict {
                collectDicts(in: value, forKey: target, into: &results)
            }
        } else if let array = node as? [Any] {
            for item in array {
                collectDicts(in: item, forKey: target, into: &results)
            }
        }
    }

    private func extractText(_ node: Any?) -> String? {
        guard let dict = node as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String {
            return simple.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let runs = dict["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }
}
