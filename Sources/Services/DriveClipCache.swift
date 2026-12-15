import Foundation

actor DriveClipCache {
    static let shared = DriveClipCache()

    private let cacheDirectory: URL
    private var activeDownloads: [String: Task<URL, Error>] = [:]
    private let session: URLSession

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheDirectory = base.appendingPathComponent("DriveCamCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.waitsForConnectivity = true
        self.session = URLSession(configuration: config)
    }

    func localFileURL(for clipId: String) -> URL? {
        let dest = fileURL(for: clipId)
        guard FileManager.default.fileExists(atPath: dest.path) else { return nil }
        let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 4096 else {
            try? FileManager.default.removeItem(at: dest)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
        return dest
    }

    func isCached(_ clipId: String) -> Bool {
        localFileURL(for: clipId) != nil
    }

    func preload(
        clipId: String,
        remoteURL: URL,
        headers: [String: String],
        maxCacheMB: Int
    ) async -> URL? {
        if let existing = localFileURL(for: clipId) {
            return existing
        }
        if let ongoing = activeDownloads[clipId] {
            return try? await ongoing.value
        }

        let dest = fileURL(for: clipId)
        let sessionRef = self.session
        let task = Task<URL, Error> {
            var req = URLRequest(url: remoteURL)
            req.timeoutInterval = 90
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            let (tempURL, resp) = try await sessionRef.download(for: req)
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tempURL)
                throw NSError(domain: "DriveClipCache", code: http.statusCode)
            }
            let size = (try? tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 4096 else {
                try? FileManager.default.removeItem(at: tempURL)
                throw NSError(domain: "DriveClipCache", code: -1)
            }
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tempURL, to: dest)
            return dest
        }

        activeDownloads[clipId] = task
        defer { activeDownloads[clipId] = nil }

        let result = try? await task.value
        if result != nil {
            trimCacheIfNeeded(maxCacheMB: maxCacheMB)
        }
        return result
    }

    func totalCacheBytes() -> Int64 {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return urls.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
    }

    func clearAll() {
        for (_, task) in activeDownloads { task.cancel() }
        activeDownloads.removeAll()
        let fm = FileManager.default
        if let urls = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for url in urls { try? fm.removeItem(at: url) }
        }
    }

    private func fileURL(for clipId: String) -> URL {
        let safe = clipId.replacingOccurrences(of: "/", with: "_")
        return cacheDirectory.appendingPathComponent("\(safe).mp4")
    }

    private func trimCacheIfNeeded(maxCacheMB: Int) {
        let limitBytes = Int64(max(100, maxCacheMB)) * 1024 * 1024
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return }

        struct Entry {
            let url: URL
            let size: Int64
            let modified: Date
        }

        var entries: [Entry] = urls.map { url in
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return Entry(url: url, size: Int64(vals?.fileSize ?? 0), modified: vals?.contentModificationDate ?? .distantPast)
        }

        var total = entries.reduce(0) { $0 + $1.size }
        guard total > limitBytes else { return }

        entries.sort { $0.modified < $1.modified }
        for entry in entries {
            if total <= limitBytes { break }
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}
