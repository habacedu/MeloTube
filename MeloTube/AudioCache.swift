import Foundation

enum AudioCacheError: LocalizedError {
    case hlsNotSupported
    case invalidResponse
    case emptyFile

    var errorDescription: String? {
        switch self {
        case .hlsNotSupported:
            return "Không hỗ trợ tải ngoại tuyến cho luồng phát HLS."
        case .invalidResponse:
            return "Không tải được tệp âm thanh từ YouTube."
        case .emptyFile:
            return "Tệp âm thanh tải về bị trống."
        }
    }
}

actor AudioCache {
    static let shared = AudioCache()

    private let fm = FileManager.default
    private let folderURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.folderURL = docs.appendingPathComponent("OfflineAudio", isDirectory: true)
        prepareFolder()
    }

    private func prepareFolder() {
        if !fm.fileExists(atPath: folderURL.path) {
            try? fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
        }
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = folderURL
        try? mutableURL.setResourceValues(resourceValues)
    }

    private func fileURL(for videoID: String) -> URL {
        folderURL.appendingPathComponent("\(videoID).m4a")
    }

    func localURL(for videoID: String) -> URL? {
        let url = fileURL(for: videoID)
        guard fm.fileExists(atPath: url.path),
              let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              size > 10_240 else {
            return nil
        }
        return url
    }

    func cachedIDs() -> Set<String> {
        prepareFolder()
        guard let items = try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return []
        }
        var ids = Set<String>()
        for url in items where url.pathExtension.lowercased() == "m4a" {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 10_240 {
                ids.insert(url.deletingPathExtension().lastPathComponent)
            }
        }
        return ids
    }

    func download(videoID: String, stream: StreamInfo) async throws -> URL {
        if stream.isHLS {
            throw AudioCacheError.hlsNotSupported
        }
        prepareFolder()

        var request = URLRequest(url: stream.url)
        request.timeoutInterval = 120
        for (key, value) in stream.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (tempURL, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            try? fm.removeItem(at: tempURL)
            throw AudioCacheError.invalidResponse
        }

        let destination = fileURL(for: videoID)
        let data = try Data(contentsOf: tempURL)
        try? fm.removeItem(at: tempURL)

        guard data.count > 10_240 else {
            throw AudioCacheError.emptyFile
        }

        try data.write(to: destination, options: .atomic)
        return destination
    }

    func delete(videoID: String) {
        let url = fileURL(for: videoID)
        try? fm.removeItem(at: url)
    }

    func clearAll() {
        guard let items = try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items {
            try? fm.removeItem(at: url)
        }
    }

    func totalSizeBytes() -> Int64 {
        prepareFolder()
        guard let items = try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for url in items where url.pathExtension.lowercased() == "m4a" {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}
