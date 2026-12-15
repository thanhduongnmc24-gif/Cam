import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

enum DriveServiceError: LocalizedError {
    case notConfigured(String)
    case invalidURL
    case unauthorized
    case apiError(String)
    case oauthCancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured(let msg): return msg
        case .invalidURL: return "URL Google Drive không hợp lệ."
        case .unauthorized: return "Token Google Drive đã hết hạn hoặc không có quyền truy cập. Vui lòng đăng nhập lại trong Cài đặt."
        case .apiError(let msg): return msg
        case .oauthCancelled: return "Đã hủy đăng nhập Google."
        }
    }
}

@MainActor
final class GoogleDriveService: ObservableObject {
    @Published var config: DriveConfig {
        didSet { saveConfig() }
    }
    @Published var isSignedInOAuth: Bool = false
    @Published var connectedAccountHint: String = ""

    private let configKey = "drivecam_config_v1"
    private let apiKeyChainKey = "drive_api_key"
    private let accessTokenChainKey = "drive_access_token"
    private let refreshTokenChainKey = "drive_refresh_token"
    private let tokenExpiryChainKey = "drive_token_expiry"
    private let clientSecretChainKey = "drive_oauth_client_secret"

    private var authSession: ASWebAuthenticationSession?
    private let presentationProvider = WebAuthPresentationProvider()
    private var dayIndexCache: [String: DriveDayIndex] = [:]

    var isConfigured: Bool {
        !config.resolvedRootFolderId.isEmpty
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: configKey),
           let decoded = try? JSONDecoder().decode(DriveConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = DriveConfig()
        }
        refreshAuthStatus()
    }

    private func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: configKey)
        }
    }

    func refreshAuthStatus() {
        let hasAccess = !(KeychainHelper.read(forKey: accessTokenChainKey) ?? "").isEmpty
        let hasRefresh = !(KeychainHelper.read(forKey: refreshTokenChainKey) ?? "").isEmpty
        isSignedInOAuth = hasAccess || hasRefresh
        connectedAccountHint = hasRefresh ? "Đã kết nối (tự gia hạn)" : (hasAccess ? "Đã có Access Token" : "Chưa đăng nhập")
    }

    var apiKey: String {
        get { KeychainHelper.read(forKey: apiKeyChainKey) ?? "" }
        set { KeychainHelper.save(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: apiKeyChainKey) }
    }

    var manualAccessToken: String {
        get { KeychainHelper.read(forKey: accessTokenChainKey) ?? "" }
        set {
            KeychainHelper.save(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: accessTokenChainKey)
            refreshAuthStatus()
        }
    }

    var oauthClientSecret: String {
        get { KeychainHelper.read(forKey: clientSecretChainKey) ?? "" }
        set { KeychainHelper.save(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: clientSecretChainKey) }
    }

    func signOutOAuth() {
        KeychainHelper.delete(forKey: accessTokenChainKey)
        KeychainHelper.delete(forKey: refreshTokenChainKey)
        KeychainHelper.delete(forKey: tokenExpiryChainKey)
        dayIndexCache.removeAll()
        refreshAuthStatus()
    }

    func clearIndexCache() {
        dayIndexCache.removeAll()
    }

    // MARK: - OAuth 2.0 PKCE

    func signInWithGoogle() async throws {
        let clientId = config.oauthClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else {
            throw DriveServiceError.notConfigured("Vui lòng nhập Google OAuth Client ID trong Cài đặt trước.")
        }

        let redirectScheme: String
        if clientId.hasSuffix(".apps.googleusercontent.com") {
            redirectScheme = clientId.split(separator: ".").reversed().joined(separator: ".")
        } else {
            redirectScheme = "drivecam-oauth"
        }
        let redirectURI = "\(redirectScheme):/oauth2redirect"

        let codeVerifier = Self.generateCodeVerifier()
        let codeChallenge = Self.generateCodeChallenge(from: codeVerifier)

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]

        guard let authURL = comps.url else { throw DriveServiceError.invalidURL }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: redirectScheme) { url, error in
                if let error = error {
                    if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        continuation.resume(throwing: DriveServiceError.oauthCancelled)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                guard let url else {
                    continuation.resume(throwing: DriveServiceError.oauthCancelled)
                    return
                }
                continuation.resume(returning: url)
            }
            session.presentationContextProvider = self.presentationProvider
            session.prefersEphemeralWebBrowserSession = false
            self.authSession = session
            session.start()
        }

        guard let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              let code = cbComps.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw DriveServiceError.apiError("Không nhận được mã xác thực từ Google.")
        }

        try await exchangeCodeForTokens(code: code, clientId: clientId, redirectURI: redirectURI, codeVerifier: codeVerifier)
        config.authMode = .oauth
        refreshAuthStatus()
    }

    private func exchangeCodeForTokens(code: String, clientId: String, redirectURI: String, codeVerifier: String) async throws {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var params = [
            "client_id": clientId,
            "code": code,
            "code_verifier": codeVerifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        if !oauthClientSecret.isEmpty { params["client_secret"] = oauthClientSecret }
        req.httpBody = Self.formURLEncoded(params)
        let (data, resp) = try await URLSession.shared.data(for: req)
        try validateHTTP(resp, data: data)

        let tokenResp = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        KeychainHelper.save(tokenResp.access_token, forKey: accessTokenChainKey)
        if let refresh = tokenResp.refresh_token, !refresh.isEmpty {
            KeychainHelper.save(refresh, forKey: refreshTokenChainKey)
        }
        let expiry = Date().addingTimeInterval(TimeInterval(max(60, (tokenResp.expires_in ?? 3600) - 120)))
        KeychainHelper.save(String(expiry.timeIntervalSince1970), forKey: tokenExpiryChainKey)
    }

    func validAccessToken() async throws -> String {
        switch config.authMode {
        case .apiKey:
            return ""
        case .accessToken:
            let token = KeychainHelper.read(forKey: accessTokenChainKey) ?? ""
            guard !token.isEmpty else { throw DriveServiceError.notConfigured("Chưa nhập Access Token trong Cài đặt.") }
            return token
        case .oauth:
            let current = KeychainHelper.read(forKey: accessTokenChainKey) ?? ""
            let expiryEpoch = Double(KeychainHelper.read(forKey: tokenExpiryChainKey) ?? "0") ?? 0
            if !current.isEmpty && Date().timeIntervalSince1970 < expiryEpoch { return current }
            guard let refreshToken = KeychainHelper.read(forKey: refreshTokenChainKey), !refreshToken.isEmpty else {
                if !current.isEmpty { return current }
                throw DriveServiceError.unauthorized
            }
            let clientId = config.oauthClientId.trimmingCharacters(in: .whitespacesAndNewlines)
            var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var params = ["client_id": clientId, "refresh_token": refreshToken, "grant_type": "refresh_token"]
            if !oauthClientSecret.isEmpty { params["client_secret"] = oauthClientSecret }
            req.httpBody = Self.formURLEncoded(params)
            let (data, resp) = try await URLSession.shared.data(for: req)
            try validateHTTP(resp, data: data)

            let tokenResp = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
            KeychainHelper.save(tokenResp.access_token, forKey: accessTokenChainKey)
            let expiry = Date().addingTimeInterval(TimeInterval(max(60, (tokenResp.expires_in ?? 3600) - 120)))
            KeychainHelper.save(String(expiry.timeIntervalSince1970), forKey: tokenExpiryChainKey)
            return tokenResp.access_token
        }
    }

    // MARK: - Folder & File Queries

    func listCameraFolders() async throws -> [DriveFileItem] {
        let rootId = config.resolvedRootFolderId
        guard !rootId.isEmpty else {
            throw DriveServiceError.notConfigured("Chưa nhập Link hoặc ID thư mục Camera-NEC trên Google Drive trong Cài đặt.")
        }
        let folders = try await listChildren(parentId: rootId, foldersOnly: true)
        return folders.sorted { $0.friendlyCameraName.localizedStandardCompare($1.friendlyCameraName) == .orderedAscending }
    }

    func listDayFolders(cameraFolderId: String) async throws -> [DriveFileItem] {
        let folders = try await listChildren(parentId: cameraFolderId, foldersOnly: true)
        return folders.sorted { Self.sortableDateKey($0.name) > Self.sortableDateKey($1.name) }
    }

    /// Loads hour folders + indexes ONLY the latest hour first (< 1s startup).
    func indexDayInitial(cameraId: String, cameraName: String, dayFolder: DriveFileItem, forceRefresh: Bool = false) async throws -> DriveDayIndex {
        let cacheKey = "\(cameraId)|\(dayFolder.id)"
        if !forceRefresh, let cached = dayIndexCache[cacheKey], Date().timeIntervalSince(cached.indexedAt) < 120 {
            return cached
        }

        let hourFolders = try await listChildren(parentId: dayFolder.id, foldersOnly: true)
        var hourMap: [Int: DriveFileItem] = [:]
        for folder in hourFolders {
            if let hInt = DriveClip.parseHourFolder(folder.name) {
                hourMap[hInt] = folder
            }
        }

        var index = DriveDayIndex(
            cameraName: cameraName,
            dayFolder: dayFolder,
            clipsByHour: [:],
            allClips: [],
            indexedHours: [],
            allHourFolders: hourMap,
            indexedAt: Date()
        )

        if let latestHour = hourMap.keys.sorted().last, let folder = hourMap[latestHour] {
            let clips = try await fetchClipsForHour(cameraName: cameraName, dayName: dayFolder.name, hour: latestHour, hourFolder: folder)
            index.merge(hour: latestHour, clips: clips)
        }

        dayIndexCache[cacheKey] = index
        return index
    }

    func fetchClipsForHour(cameraName: String, dayName: String, hour: Int, hourFolder: DriveFileItem) async throws -> [DriveClip] {
        let files = try await listVideoFiles(parentId: hourFolder.id)
        return DriveClip.parseHourClips(items: files, cameraName: cameraName, dayName: dayName, hour: hour)
    }

    func updateCachedDayIndex(cameraId: String, dayFolderId: String, index: DriveDayIndex) {
        dayIndexCache["\(cameraId)|\(dayFolderId)"] = index
    }

    func listChildren(parentId: String, foldersOnly: Bool) async throws -> [DriveFileItem] {
        var query = "'\(parentId)' in parents and trashed = false"
        if foldersOnly { query += " and mimeType = 'application/vnd.google-apps.folder'" }
        return try await executeFilesQuery(query: query)
    }

    func listVideoFiles(parentId: String) async throws -> [DriveFileItem] {
        let query = "'\(parentId)' in parents and trashed = false and (mimeType contains 'video/' or name contains '.mp4' or name contains '.MP4')"
        return try await executeFilesQuery(query: query)
    }

    private func executeFilesQuery(query: String) async throws -> [DriveFileItem] {
        var allItems: [DriveFileItem] = []
        var pageToken: String? = nil

        repeat {
            var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var items: [URLQueryItem] = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime)"),
                URLQueryItem(name: "pageSize", value: "1000"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
            ]
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            if config.authMode == .apiKey {
                let key = apiKey
                guard !key.isEmpty else { throw DriveServiceError.notConfigured("Chưa nhập Google API Key trong Cài đặt.") }
                items.append(URLQueryItem(name: "key", value: key))
            }
            comps.queryItems = items

            guard let url = comps.url else { throw DriveServiceError.invalidURL }
            var req = URLRequest(url: url)
            req.timeoutInterval = 25
            if config.authMode != .apiKey {
                let token = try await validAccessToken()
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }

            let (data, resp) = try await URLSession.shared.data(for: req)
            try validateHTTP(resp, data: data)
            let decoded = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
            allItems.append(contentsOf: decoded.files)
            pageToken = decoded.nextPageToken
        } while pageToken != nil

        return allItems
    }

    func mediaRequest(for clip: DriveClip) async throws -> (URL, [String: String]) {
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(clip.id)")!
        var queryItems = [
            URLQueryItem(name: "alt", value: "media"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        var headers: [String: String] = [:]

        if config.authMode == .apiKey {
            let key = apiKey
            guard !key.isEmpty else { throw DriveServiceError.notConfigured("Chưa nhập Google API Key.") }
            queryItems.append(URLQueryItem(name: "key", value: key))
        } else {
            let token = try await validAccessToken()
            headers["Authorization"] = "Bearer \(token)"
        }
        comps.queryItems = queryItems
        guard let url = comps.url else { throw DriveServiceError.invalidURL }
        return (url, headers)
    }

    // MARK: - Retention Cleanup (Move old YYYY-MM-DD folders to Drive Trash)

    func trashItem(fileId: String) async throws {
        guard config.authMode != .apiKey else {
            throw DriveServiceError.notConfigured("Chế độ API Key chỉ có quyền đọc. Vui lòng dùng OAuth 2.0 để xóa video cũ trên Google Drive.")
        }
        let token = try await validAccessToken()
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?supportsAllDrives=true") else {
            throw DriveServiceError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.timeoutInterval = 25
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"trashed\":true}".utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        try validateHTTP(resp, data: data)
    }

    /// Moves all day folders (`YYYY-MM-DD`) strictly older than `olderThanDays` to Google Drive Trash.
    func cleanupOldDayFolders(olderThanDays: Int) async throws -> Int {
        guard olderThanDays > 0 else { return 0 }
        guard config.authMode != .apiKey else {
            throw DriveServiceError.notConfigured("Chế độ API Key không có quyền xóa. Chuyển sang OAuth 2.0 để tự động xóa video cũ.")
        }
        let cutoff = Calendar.current.date(byAdding: .day, value: -olderThanDays, to: Date()) ?? Date()
        let cameras = try await listCameraFolders()
        var trashedCount = 0

        for cam in cameras {
            let days = try await listDayFolders(cameraFolderId: cam.id)
            for day in days {
                if let date = day.parsedDate, date < cutoff {
                    try await trashItem(fileId: day.id)
                    trashedCount += 1
                }
            }
        }
        if trashedCount > 0 {
            clearIndexCache()
        }
        return trashedCount
    }

    // MARK: - Helpers

    private func validateHTTP(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if (200...299).contains(http.statusCode) { return }
        if http.statusCode == 401 { throw DriveServiceError.unauthorized }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any],
           let msg = err["message"] as? String {
            throw DriveServiceError.apiError("Google Drive (\(http.statusCode)): \(msg)")
        }
        throw DriveServiceError.apiError("Lỗi Google Drive HTTP \(http.statusCode)")
    }

    private static func sortableDateKey(_ name: String) -> String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.components(separatedBy: CharacterSet(charactersIn: "-_/. ")).filter { !$0.isEmpty }
        if parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]) {
            if a > 1900 { return String(format: "%04d-%02d-%02d", a, b, c) }
            if c > 1900 { return String(format: "%04d-%02d-%02d", c, b, a) }
        }
        return cleaned
    }

    private static func formURLEncoded(_ params: [String: String]) -> Data? {
        params.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v)"
        }.joined(separator: "&").data(using: .utf8)
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func generateCodeChallenge(from verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private struct OAuthTokenResponse: Codable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Int?
}

private final class WebAuthPresentationProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first ?? ASPresentationAnchor()
    }
}
