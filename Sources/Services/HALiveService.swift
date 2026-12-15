import AVFoundation
import Foundation
import UIKit

struct HACameraEntity: Identifiable, Hashable {
    let id: String // entity_id, e.g. "camera.imou"
    let friendlyName: String
    let state: String

    var isUnavailable: Bool {
        let s = state.lowercased()
        return s == "unavailable" || s == "unknown"
    }
}

enum HALiveError: LocalizedError {
    case notConfigured(String)
    case invalidURL
    case unauthorized
    case streamUnavailable(String)
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured(let msg): return msg
        case .invalidURL: return "Địa chỉ Home Assistant không hợp lệ."
        case .unauthorized: return "Token Home Assistant không hợp lệ hoặc đã bị thu hồi."
        case .streamUnavailable(let msg): return msg
        case .httpError(let code, let msg): return "Lỗi HA (\(code)): \(msg)"
        }
    }
}

@MainActor
final class HALiveService: ObservableObject {
    private static let tokenKey = "ha_access_token"

    @Published var cameras: [HACameraEntity] = []
    @Published var isLoadingCameras: Bool = false
    @Published var lastError: String? = nil

    var accessToken: String {
        get { KeychainHelper.read(forKey: Self.tokenKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                KeychainHelper.delete(forKey: Self.tokenKey)
            } else {
                KeychainHelper.save(trimmed, forKey: Self.tokenKey)
            }
            objectWillChange.send()
        }
    }

    func normalizedBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.isEmpty && !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        return s
    }

    func isConfigured(baseURL: String) -> Bool {
        !normalizedBaseURL(baseURL).isEmpty && !accessToken.isEmpty
    }

    // MARK: - Discover Camera Entities via HA REST API

    func loadCameras(baseURL: String) async throws -> [HACameraEntity] {
        let base = normalizedBaseURL(baseURL)
        let token = accessToken
        guard !base.isEmpty, !token.isEmpty else {
            throw HALiveError.notConfigured("Chưa nhập địa chỉ Home Assistant hoặc Long-Lived Access Token trong Cài đặt.")
        }
        guard let url = URL(string: "\(base)/api/states") else {
            throw HALiveError.invalidURL
        }

        isLoadingCameras = true
        lastError = nil
        defer { isLoadingCameras = false }

        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 {
            let err = HALiveError.unauthorized
            lastError = err.localizedDescription
            throw err
        }
        guard (200...299).contains(code) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            let err = HALiveError.httpError(code, String(body.prefix(160)))
            lastError = err.localizedDescription
            throw err
        }

        guard let rawArray = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        var found: [HACameraEntity] = []
        for item in rawArray {
            guard let entityId = item["entity_id"] as? String,
                  entityId.hasPrefix("camera.") else {
                continue
            }
            let state = (item["state"] as? String) ?? "idle"
            let attrs = item["attributes"] as? [String: Any]
            let friendly = (attrs?["friendly_name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (friendly?.isEmpty == false)
                ? friendly!
                : entityId.replacingOccurrences(of: "camera.", with: "")
            found.append(HACameraEntity(id: entityId, friendlyName: displayName, state: state))
        }

        // Deduplicate cameras sharing the same friendly name (prefer available/active entities)
        var dedupedByName: [String: HACameraEntity] = [:]
        for cam in found {
            let key = cam.friendlyName.lowercased()
            if let existing = dedupedByName[key] {
                if existing.isUnavailable && !cam.isUnavailable {
                    dedupedByName[key] = cam
                }
            } else {
                dedupedByName[key] = cam
            }
        }
        let cleaned = Array(dedupedByName.values).sorted {
            $0.friendlyName.localizedStandardCompare($1.friendlyName) == .orderedAscending
        }
        cameras = cleaned
        return cleaned
    }

    // MARK: - Request Signed HLS Stream URL via HA WebSocket API

    func requestHLSStreamURL(baseURL: String, entityId: String) async throws -> URL {
        let base = normalizedBaseURL(baseURL)
        let token = accessToken
        guard !base.isEmpty, !token.isEmpty else {
            throw HALiveError.notConfigured("Chưa cấu hình Home Assistant.")
        }

        let wsString: String
        if base.lowercased().hasPrefix("https://") {
            wsString = "wss://" + base.dropFirst(8) + "/api/websocket"
        } else if base.lowercased().hasPrefix("http://") {
            wsString = "ws://" + base.dropFirst(7) + "/api/websocket"
        } else {
            throw HALiveError.invalidURL
        }

        guard let wsURL = URL(string: wsString) else {
            throw HALiveError.invalidURL
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: wsURL)
        task.resume()
        defer {
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        // 1. Wait for auth_required
        _ = try await receiveJSON(from: task)

        // 2. Send auth
        try await sendJSON(["type": "auth", "access_token": token], to: task)

        // 3. Read auth response
        let authResp = try await receiveJSON(from: task)
        let authType = authResp["type"] as? String ?? ""
        if authType == "auth_invalid" {
            throw HALiveError.unauthorized
        }
        guard authType == "auth_ok" else {
            throw HALiveError.streamUnavailable("Phản hồi xác thực HA không hợp lệ (\(authType)).")
        }

        // 4. Request HLS stream for camera
        try await sendJSON([
            "id": 1,
            "type": "camera/stream",
            "entity_id": entityId,
            "format": "hls"
        ], to: task)

        // 5. Read result
        let streamResp = try await receiveJSON(from: task)
        let success = streamResp["success"] as? Bool ?? false
        if !success {
            let errObj = streamResp["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? "Camera không hỗ trợ luồng HLS."
            throw HALiveError.streamUnavailable(msg)
        }
        guard let result = streamResp["result"] as? [String: Any],
              let path = result["url"] as? String,
              !path.isEmpty else {
            throw HALiveError.streamUnavailable("HA không trả về đường dẫn HLS.")
        }

        let fullString = path.hasPrefix("http") ? path : "\(base)\(path.hasPrefix("/") ? "" : "/")\(path)"
        guard let finalURL = URL(string: fullString) else {
            throw HALiveError.invalidURL
        }
        return finalURL
    }

    // MARK: - Snapshot Fallback for MJPEG / Non-HLS Cameras

    func fetchSnapshotImage(baseURL: String, entityId: String) async throws -> UIImage {
        let base = normalizedBaseURL(baseURL)
        let token = accessToken
        guard let url = URL(string: "\(base)/api/camera_proxy/\(entityId)?t=\(Int(Date().timeIntervalSince1970 * 1000))") else {
            throw HALiveError.invalidURL
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code), let img = UIImage(data: data) else {
            throw HALiveError.streamUnavailable("Không tải được ảnh trực tiếp (\(code)).")
        }
        return img
    }

    private func sendJSON(_ dict: [String: Any], to task: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: dict)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await task.send(.string(text))
    }

    private func receiveJSON(from task: URLSessionWebSocketTask) async throws -> [String: Any] {
        let msg = try await task.receive()
        let data: Data
        switch msg {
        case .string(let s):
            data = Data(s.utf8)
        case .data(let d):
            data = d
        @unknown default:
            return [:]
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

@MainActor
final class HALiveStreamPlayer: ObservableObject {
    @Published var isLoading: Bool = false
    @Published var isLive: Bool = false
    @Published var statusText: String = ""
    @Published var snapshotImage: UIImage? = nil
    @Published var usingSnapshotFallback: Bool = false
    @Published var isMuted: Bool = true {
        didSet {
            avPlayer.isMuted = isMuted
        }
    }

    let avPlayer = AVPlayer()

    private var statusObservation: NSKeyValueObservation?
    private var snapshotTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    init() {
        avPlayer.automaticallyWaitsToMinimizeStalling = false
        avPlayer.isMuted = true
    }

    func start(entityId: String, baseURL: String, service: HALiveService) async {
        generation &+= 1
        let gen = generation
        stopInternal()
        isLoading = true
        isLive = false
        usingSnapshotFallback = false
        snapshotImage = nil
        statusText = "Đang kết nối..."

        do {
            let hlsURL = try await service.requestHLSStreamURL(baseURL: baseURL, entityId: entityId)
            guard !Task.isCancelled, gen == generation else { return }
            playHLS(url: hlsURL, entityId: entityId, baseURL: baseURL, service: service, gen: gen)
        } catch {
            guard !Task.isCancelled, gen == generation else { return }
            // Fallback to live snapshot polling so even MJPEG-only cameras work over 4G
            startSnapshotFallback(entityId: entityId, baseURL: baseURL, service: service, gen: gen)
        }
    }

    private func playHLS(url: URL, entityId: String, baseURL: String, service: HALiveService, gen: UInt64) {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 2.0

        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] pi, _ in
            Task { @MainActor [weak self] in
                guard let self, gen == self.generation else { return }
                switch pi.status {
                case .readyToPlay:
                    self.isLoading = false
                    self.isLive = true
                    self.statusText = "LIVE"
                    self.avPlayer.play()
                case .failed:
                    self.startSnapshotFallback(entityId: entityId, baseURL: baseURL, service: service, gen: gen)
                default:
                    break
                }
            }
        }

        avPlayer.replaceCurrentItem(with: item)
        avPlayer.isMuted = isMuted
        avPlayer.play()
    }

    private func startSnapshotFallback(entityId: String, baseURL: String, service: HALiveService, gen: UInt64) {
        statusObservation?.invalidate()
        statusObservation = nil
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        usingSnapshotFallback = true
        statusText = "LIVE (Ảnh)"

        snapshotTask?.cancel()
        snapshotTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, gen == self.generation {
                do {
                    let img = try await service.fetchSnapshotImage(baseURL: baseURL, entityId: entityId)
                    guard !Task.isCancelled, gen == self.generation else { return }
                    self.snapshotImage = img
                    self.isLoading = false
                    self.isLive = true
                } catch {
                    guard !Task.isCancelled, gen == self.generation else { return }
                    self.isLoading = false
                    if self.snapshotImage == nil {
                        self.statusText = "Mất kết nối"
                    }
                }
                try? await Task.sleep(nanoseconds: 900_000_000)
            }
        }
    }

    func stop() {
        generation &+= 1
        stopInternal()
    }

    private func stopInternal() {
        snapshotTask?.cancel()
        snapshotTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        isLoading = false
        isLive = false
    }
}
