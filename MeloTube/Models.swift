import SwiftUI

struct Song: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var artist: String
    var durationText: String?
    var durationSeconds: Double?

    init(
        id: String,
        title: String,
        artist: String = "YouTube",
        durationText: String? = nil,
        durationSeconds: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.durationText = durationText
        self.durationSeconds = durationSeconds
    }

    var thumbURL: URL? {
        URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg")
    }

    var artworkURL: URL? {
        URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
    }

    var watchURL: URL? {
        URL(string: "https://www.youtube.com/watch?v=\(id)")
    }

    static func parseVideoID(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        if isValidVideoID(value) {
            return value
        }

        guard let parts = URLComponents(string: value),
              let host = parts.host?.lowercased() else {
            return nil
        }

        let path = parts.path.split(separator: "/").map(String.init)
        var code = ""

        if host == "youtu.be" {
            code = path.first ?? ""
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            if path.count >= 2, ["shorts", "embed", "live", "v"].contains(path[0]) {
                code = path[1]
            } else {
                code = parts.queryItems?.first(where: { $0.name == "v" })?.value ?? ""
            }
        } else {
            return nil
        }

        return isValidVideoID(code) ? code : nil
    }

    static func parsePlaylistID(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: value),
              let host = parts.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be",
              let list = parts.queryItems?.first(where: { $0.name == "list" })?.value,
              list.count >= 12,
              list.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
            return nil
        }
        return list
    }

    static func isValidVideoID(_ value: String) -> Bool {
        value.count == 11 && value.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil
    }

    static func parseDurationText(_ text: String?) -> Double? {
        guard let text else { return nil }
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

struct StreamInfo: Sendable {
    let url: URL
    let mimeType: String
    let bitrate: Int
    let isHLS: Bool
    let expiresAt: Date
    let headers: [String: String]
    let title: String?
    let author: String?
    let durationSeconds: Double?
}

enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    var systemImage: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var label: String {
        switch self {
        case .off: return "Không lặp"
        case .all: return "Lặp danh sách"
        case .one: return "Lặp 1 bài"
        }
    }
}

struct MoodPreset: Identifiable, Sendable {
    let id: String
    let title: String
    let query: String
    let symbol: String
    let colors: [Color]

    static let defaults: [MoodPreset] = [
        MoodPreset(
            id: "sleep",
            title: "Nhạc ngủ ngon",
            query: "nhạc ngủ ngon thư giãn nhẹ nhàng",
            symbol: "moon.stars.fill",
            colors: [Color(red: 0.22, green: 0.16, blue: 0.44), Color(red: 0.10, green: 0.09, blue: 0.24)]
        ),
        MoodPreset(
            id: "lofi",
            title: "Lofi Việt Nam",
            query: "lofi Việt Nam nhẹ nhàng chill",
            symbol: "headphones",
            colors: [Color(red: 0.34, green: 0.19, blue: 0.48), Color(red: 0.16, green: 0.11, blue: 0.30)]
        ),
        MoodPreset(
            id: "bolero",
            title: "Bolero",
            query: "nhạc bolero trữ tình chọn lọc",
            symbol: "music.mic",
            colors: [Color(red: 0.45, green: 0.20, blue: 0.26), Color(red: 0.20, green: 0.10, blue: 0.18)]
        ),
        MoodPreset(
            id: "piano",
            title: "Piano nhẹ nhàng",
            query: "piano không lời thư giãn",
            symbol: "pianokeys",
            colors: [Color(red: 0.15, green: 0.28, blue: 0.42), Color(red: 0.09, green: 0.14, blue: 0.26)]
        ),
        MoodPreset(
            id: "acoustic",
            title: "Acoustic chill",
            query: "acoustic Việt Nam nhẹ nhàng",
            symbol: "guitars.fill",
            colors: [Color(red: 0.38, green: 0.24, blue: 0.16), Color(red: 0.19, green: 0.12, blue: 0.13)]
        ),
        MoodPreset(
            id: "trinh",
            title: "Nhạc Trịnh",
            query: "nhạc Trịnh Công Sơn hay nhất",
            symbol: "music.note.list",
            colors: [Color(red: 0.20, green: 0.31, blue: 0.28), Color(red: 0.10, green: 0.15, blue: 0.17)]
        ),
        MoodPreset(
            id: "rain",
            title: "Tiếng mưa rơi",
            query: "tiếng mưa rơi ngủ ngon không quảng cáo",
            symbol: "cloud.rain.fill",
            colors: [Color(red: 0.16, green: 0.26, blue: 0.36), Color(red: 0.08, green: 0.13, blue: 0.20)]
        ),
        MoodPreset(
            id: "instrumental",
            title: "Nhạc không lời",
            query: "nhạc không lời êm dịu làm việc học tập",
            symbol: "waveform",
            colors: [Color(red: 0.28, green: 0.21, blue: 0.46), Color(red: 0.14, green: 0.12, blue: 0.27)]
        )
    ]
}
