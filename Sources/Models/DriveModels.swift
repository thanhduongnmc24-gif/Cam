import Foundation

enum DriveAuthMode: String, Codable, CaseIterable, Identifiable {
    case apiKey = "apiKey"
    case oauth = "oauth"
    case accessToken = "accessToken"

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .apiKey: return "API Key"
        case .oauth: return "OAuth 2.0"
        case .accessToken: return "Token"
        }
    }
}

enum DrivePlayerMode: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case avPlayer = "avPlayer"
    case vlc = "vlc"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Tự động (AVPlayer + VLC dự phòng)"
        case .avPlayer: return "AVPlayer (Mượt 0ms, video hvc1)"
        case .vlc: return "VLC (Phát mọi video cũ hev1 & mới)"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "Tự động"
        case .avPlayer: return "AVPlayer"
        case .vlc: return "VLC"
        }
    }
}

struct DriveConfig: Codable, Equatable {
    var authMode: DriveAuthMode = .oauth
    var rootFolderInput: String = ""
    var oauthClientId: String = "1000462455850-e6evsovtcoq909e4mnl66dopj2jpcnhu.apps.googleusercontent.com"
    var playerMode: DrivePlayerMode = .auto
    var preloadNextClips: Bool = true
    var maxCacheMB: Int = 600

    // Remember last opened camera & multi-cam selection
    var lastSelectedCameraId: String = ""
    var lastSelectedCameraName: String = ""
    var isMultiCamMode: Bool = false
    var multiCamSelectedIds: [String] = []

    // Auto-delete old recordings on Google Drive (0 = never delete)
    var retentionDays: Int = 0
    var lastRetentionCleanupEpoch: Double = 0

    // Home Assistant Live View (4G via https://ha-duongnt.io.vn & NEC panel https://camera.ha-duongnt.io.vn)
    var haBaseURL: String = "https://ha-duongnt.io.vn"
    var necCameraBaseURL: String = "https://camera.ha-duongnt.io.vn"
    var necCamOrder: [String] = []
    var lastLiveCameraId: String = ""
    var isLiveMultiCamMode: Bool = false
    var liveMultiCamIds: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        authMode = (try? c.decodeIfPresent(DriveAuthMode.self, forKey: .authMode)) ?? .oauth
        rootFolderInput = (try? c.decodeIfPresent(String.self, forKey: .rootFolderInput)) ?? ""
        oauthClientId = (try? c.decodeIfPresent(String.self, forKey: .oauthClientId)) ?? "1000462455850-e6evsovtcoq909e4mnl66dopj2jpcnhu.apps.googleusercontent.com"
        playerMode = (try? c.decodeIfPresent(DrivePlayerMode.self, forKey: .playerMode)) ?? .auto
        preloadNextClips = (try? c.decodeIfPresent(Bool.self, forKey: .preloadNextClips)) ?? true
        maxCacheMB = (try? c.decodeIfPresent(Int.self, forKey: .maxCacheMB)) ?? 600
        lastSelectedCameraId = (try? c.decodeIfPresent(String.self, forKey: .lastSelectedCameraId)) ?? ""
        lastSelectedCameraName = (try? c.decodeIfPresent(String.self, forKey: .lastSelectedCameraName)) ?? ""
        isMultiCamMode = (try? c.decodeIfPresent(Bool.self, forKey: .isMultiCamMode)) ?? false
        multiCamSelectedIds = (try? c.decodeIfPresent([String].self, forKey: .multiCamSelectedIds)) ?? []
        retentionDays = (try? c.decodeIfPresent(Int.self, forKey: .retentionDays)) ?? 0
        lastRetentionCleanupEpoch = (try? c.decodeIfPresent(Double.self, forKey: .lastRetentionCleanupEpoch)) ?? 0
        haBaseURL = (try? c.decodeIfPresent(String.self, forKey: .haBaseURL)) ?? "https://ha-duongnt.io.vn"
        necCameraBaseURL = (try? c.decodeIfPresent(String.self, forKey: .necCameraBaseURL)) ?? "https://camera.ha-duongnt.io.vn"
        necCamOrder = (try? c.decodeIfPresent([String].self, forKey: .necCamOrder)) ?? []
        lastLiveCameraId = (try? c.decodeIfPresent(String.self, forKey: .lastLiveCameraId)) ?? ""
        isLiveMultiCamMode = (try? c.decodeIfPresent(Bool.self, forKey: .isLiveMultiCamMode)) ?? false
        liveMultiCamIds = (try? c.decodeIfPresent([String].self, forKey: .liveMultiCamIds)) ?? []
    }

    var resolvedRootFolderId: String {
        Self.extractFolderId(from: rootFolderInput)
    }

    static func extractFolderId(from input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if let range = trimmed.range(of: "/folders/") {
            let after = trimmed[range.upperBound...]
            if let idPart = after.split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" }).first,
               !idPart.isEmpty {
                return String(idPart)
            }
        }
        if let components = URLComponents(string: trimmed),
           let idQuery = components.queryItems?.first(where: { $0.name == "id" })?.value,
           !idQuery.isEmpty {
            return idQuery
        }
        return trimmed
    }
}

struct DriveFileItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let mimeType: String
    let size: String?
    let modifiedTime: String?

    var isFolder: Bool {
        mimeType == "application/vnd.google-apps.folder"
    }

    var sizeBytes: Int64 {
        Int64(size ?? "0") ?? 0
    }

    /// Friendly Vietnamese display name for NEC Camera Hub folder names on Google Drive.
    var friendlyCameraName: String {
        switch name.lowercased() {
        case "imou": return "Imou"
        case "imou_san": return "Imou Sân"
        case "dahua_bep": return "Dahua Bếp"
        case "dahua_he": return "Dahua Hè"
        case "san_sau": return "Sân Sau"
        case "chuong_bo": return "Chuồng Bò"
        case "san": return "Sân Sau (cũ)"
        case "nec_truoc": return "NEC Trước"
        case "nec_sau": return "NEC Sau"
        default: return name
        }
    }

    /// Extracts (year, month, day) from folder names like `2026-12-15` or `15-12-2026`.
    var parsedYMD: (year: Int, month: Int, day: Int)? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.components(separatedBy: CharacterSet(charactersIn: "-_/. ")).filter { !$0.isEmpty }
        guard parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]) else {
            return nil
        }
        if a > 1900 && (1...12).contains(b) && (1...31).contains(c) {
            return (a, b, c)
        }
        if c > 1900 && (1...12).contains(b) && (1...31).contains(a) {
            return (c, b, a)
        }
        return nil
    }

    /// Grouping key `"YYYY-MM"` (e.g. `"2026-12"`).
    var yearMonthKey: String {
        guard let ymd = parsedYMD else { return "Khác" }
        return String(format: "%04d-%02d", ymd.year, ymd.month)
    }

    /// Short day label inside a month pill (e.g. `"15"` or `"15/12"`).
    var shortDayLabel: String {
        guard let ymd = parsedYMD else { return name }
        return String(format: "%02d/%02d", ymd.day, ymd.month)
    }

    var parsedDate: Date? {
        guard let ymd = parsedYMD else { return nil }
        var comps = DateComponents()
        comps.year = ymd.year
        comps.month = ymd.month
        comps.day = ymd.day
        comps.hour = 12
        return Calendar.current.date(from: comps)
    }

    static func displayMonthTitle(for key: String) -> String {
        let parts = key.split(separator: "-")
        if parts.count == 2, let y = Int(parts[0]), let m = Int(parts[1]) {
            return String(format: "Tháng %02d/%04d", m, y)
        }
        return key
    }
}

struct DriveFileListResponse: Codable {
    let files: [DriveFileItem]
    let nextPageToken: String?
}

struct DriveClip: Identifiable, Hashable {
    let id: String
    let fileName: String
    let cameraName: String
    let dayName: String
    let hour: Int
    let startMinute: Int
    let startSecond: Int
    let durationSecondsEstimate: Double
    let sizeBytes: Int64

    var dayStartSecond: Double {
        Double(hour * 3600 + startMinute * 60 + startSecond)
    }

    var dayEndSecond: Double {
        min(86400.0, dayStartSecond + max(10.0, durationSecondsEstimate))
    }

    var dayStartMinute: Double { dayStartSecond / 60.0 }
    var dayEndMinute: Double { dayEndSecond / 60.0 }

    var startClockLabel: String {
        String(format: "%02d:%02d:%02d", hour, startMinute, startSecond)
    }

    var shortBadgeLabel: String {
        String(format: "%02d:%02d:%02d", hour, startMinute, startSecond)
    }

    var formattedSize: String {
        guard sizeBytes > 0 else { return "" }
        let mb = Double(sizeBytes) / (1024.0 * 1024.0)
        return mb >= 1.0 ? String(format: "%.1f MB", mb) : String(format: "%.0f KB", Double(sizeBytes) / 1024.0)
    }

    static func parseHourClips(
        items: [DriveFileItem],
        cameraName: String,
        dayName: String,
        hour: Int
    ) -> [DriveClip] {
        struct RawEntry {
            let item: DriveFileItem
            let minute: Int
            let second: Int
        }

        let pattern = #"(\d{1,2})\s*[-–_]\s*(\d{1,2})"#
        let regex = try? NSRegularExpression(pattern: pattern)
        var entries: [RawEntry] = []

        for item in items {
            let base = (item.name as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            if let regex,
               let match = regex.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
               let r1 = Range(match.range(at: 1), in: base),
               let r2 = Range(match.range(at: 2), in: base),
               let m = Int(base[r1]),
               let s = Int(base[r2]) {
                entries.append(RawEntry(item: item, minute: max(0, min(59, m)), second: max(0, min(59, s))))
            } else {
                let digits = base.filter(\.isNumber)
                let m = min(59, Int(digits.prefix(2)) ?? 0)
                entries.append(RawEntry(item: item, minute: m, second: 0))
            }
        }

        entries.sort {
            if $0.minute != $1.minute { return $0.minute < $1.minute }
            if $0.second != $1.second { return $0.second < $1.second }
            return $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending
        }

        var gaps: [Double] = []
        if entries.count >= 2 {
            for i in 0..<(entries.count - 1) {
                let t1 = Double(entries[i].minute * 60 + entries[i].second)
                let t2 = Double(entries[i + 1].minute * 60 + entries[i + 1].second)
                let d = t2 - t1
                if d >= 20 && d <= 360 { gaps.append(d) }
            }
        }
        let defaultDuration: Double = {
            guard !gaps.isEmpty else { return 60.0 }
            let sorted = gaps.sorted()
            return sorted[sorted.count / 2]
        }()

        var result: [DriveClip] = []
        for (idx, e) in entries.enumerated() {
            var est = defaultDuration
            if idx + 1 < entries.count {
                let t1 = Double(e.minute * 60 + e.second)
                let t2 = Double(entries[idx + 1].minute * 60 + entries[idx + 1].second)
                let gap = t2 - t1
                if gap >= 15 && gap <= 360 { est = gap }
            }
            result.append(DriveClip(
                id: e.item.id,
                fileName: e.item.name,
                cameraName: cameraName,
                dayName: dayName,
                hour: hour,
                startMinute: e.minute,
                startSecond: e.second,
                durationSecondsEstimate: est,
                sizeBytes: e.item.sizeBytes
            ))
        }
        return result
    }

    static func parseHourFolder(_ name: String) -> Int? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = Int(trimmed), (0...23).contains(exact) { return exact }
        let pattern = #"(\d{1,2})"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let range = Range(match.range(at: 1), in: trimmed),
           let val = Int(trimmed[range]),
           (0...23).contains(val) {
            return val
        }
        return nil
    }
}

struct DriveDayIndex {
    let cameraName: String
    let dayFolder: DriveFileItem
    var clipsByHour: [Int: [DriveClip]]
    var allClips: [DriveClip]
    var indexedHours: Set<Int>
    let allHourFolders: [Int: DriveFileItem]
    let indexedAt: Date

    var availableHours: [Int] { allHourFolders.keys.sorted() }
    var isFullyIndexed: Bool { indexedHours.count >= allHourFolders.count }

    mutating func merge(hour: Int, clips: [DriveClip]) {
        clipsByHour[hour] = clips
        indexedHours.insert(hour)
        var flat: [DriveClip] = []
        for h in clipsByHour.keys.sorted() {
            flat.append(contentsOf: clipsByHour[h] ?? [])
        }
        allClips = flat
    }
}
