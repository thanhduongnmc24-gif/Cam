import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    @EnvironmentObject var engine: DrivePlaybackEngine
    @EnvironmentObject var haService: HALiveService

    @State private var apiKeyInput: String = ""
    @State private var accessTokenInput: String = ""
    @State private var clientSecretInput: String = ""
    @State private var haTokenInput: String = ""
    @State private var isTestingHA = false
    @State private var cacheSizeText: String = "0 MB"
    @State private var alertMessage: String? = nil
    @State private var isTesting = false
    @State private var isCleaningOld = false

    private let retentionOptions: [(Int, String)] = [
        (0, "Không xóa (giữ mãi)"),
        (3, "Xóa sau 3 ngày"),
        (7, "Xóa sau 7 ngày"),
        (14, "Xóa sau 14 ngày"),
        (30, "Xóa sau 30 ngày"),
        (60, "Xóa sau 60 ngày"),
        (90, "Xóa sau 90 ngày")
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Xem trực tiếp qua 4G (Bảng Camera NEC)") {
                    TextField("Địa chỉ bảng Camera NEC", text: $driveService.config.necCameraBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Text("Mặc định dùng https://camera.ha-duongnt.io.vn — giống y hệt bảng camera NEC trên điện thoại, xem trực tiếp ngay qua 4G & Wi-Fi.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Home Assistant API (Tùy chọn)") {
                    TextField("Địa chỉ Home Assistant", text: $driveService.config.haBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    SecureField("Long-Lived Access Token của HA", text: $haTokenInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: haTokenInput) { haService.accessToken = $0 }

                    Button {
                        Task { await testHAConnection() }
                    } label: {
                        HStack {
                            Label("Kiểm tra kết nối Home Assistant", systemImage: "dot.radiowaves.left.and.right")
                            Spacer()
                            if isTestingHA { ProgressView() }
                        }
                    }
                    .disabled(isTestingHA)

                    Text("Vào Home Assistant → Hồ sơ (góc dưới trái) → Bảo mật → Mã truy cập dài hạn → Tạo mã, rồi dán vào đây để xem trực tiếp qua 4G và Wi-Fi.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Thư mục gốc Google Drive (Camera-NEC)") {
                    TextField("Dán link thư mục Camera-NEC hoặc Folder ID", text: $driveService.config.rootFolderInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if !driveService.config.resolvedRootFolderId.isEmpty {
                        HStack {
                            Text("Folder ID:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(driveService.config.resolvedRootFolderId)
                                .font(.caption.monospaced())
                                .foregroundStyle(.cyan)
                                .lineLimit(1)
                        }
                    }

                    Text("Tự động nhận diện cấu trúc Home Assistant NEC Camera Hub: camera / YYYY-MM-DD / HH / MM-SS.mp4")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Xác thực Google Drive") {
                    Picker("Chế độ kết nối", selection: $driveService.config.authMode) {
                        ForEach(DriveAuthMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch driveService.config.authMode {
                    case .apiKey:
                        SecureField("Nhập Google Drive API Key (AIzaSy...)", text: $apiKeyInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: apiKeyInput) { driveService.apiKey = $0 }
                        Text("Nhanh nhất: chia sẻ thư mục Camera-NEC ở chế độ \"Bất kỳ ai có đường liên kết → Người xem\" và dán Google Drive API Key.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                    case .oauth:
                        TextField("OAuth Client ID (.apps.googleusercontent.com)", text: $driveService.config.oauthClientId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Client Secret (tùy chọn)", text: $clientSecretInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: clientSecretInput) { driveService.oauthClientSecret = $0 }

                        HStack {
                            Text("Trạng thái")
                            Spacer()
                            Text(driveService.connectedAccountHint)
                                .font(.caption.bold())
                                .foregroundStyle(driveService.isSignedInOAuth ? Color.green : Color.secondary)
                        }

                        Button {
                            Task {
                                do {
                                    try await driveService.signInWithGoogle()
                                    alertMessage = "Đăng nhập Google Drive thành công!"
                                } catch {
                                    alertMessage = error.localizedDescription
                                }
                            }
                        } label: {
                            Label("Đăng nhập Google Drive", systemImage: "person.badge.key.fill")
                        }

                        if driveService.isSignedInOAuth {
                            Button(role: .destructive) {
                                driveService.signOutOAuth()
                            } label: {
                                Label("Đăng xuất Google", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        }

                    case .accessToken:
                        SecureField("Dán Access Token (ya29...)", text: $accessTokenInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: accessTokenInput) { driveService.manualAccessToken = $0 }
                    }

                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Label("Kiểm tra kết nối & Tải danh sách camera", systemImage: "checkmark.icloud")
                            Spacer()
                            if isTesting { ProgressView() }
                        }
                    }
                    .disabled(isTesting)
                }

                Section("Tự động xóa video cũ trên Google Drive") {
                    Picker("Lưu trữ video", selection: $driveService.config.retentionDays) {
                        ForEach(retentionOptions, id: \.0) { days, label in
                            Text(label).tag(days)
                        }
                    }

                    if driveService.config.retentionDays > 0 {
                        Button(role: .destructive) {
                            Task { await runManualCleanup() }
                        } label: {
                            HStack {
                                Label("Dọn video quá \(driveService.config.retentionDays) ngày ngay", systemImage: "trash.circle")
                                Spacer()
                                if isCleaningOld { ProgressView() }
                            }
                        }
                        .disabled(isCleaningOld)
                    }

                    Text("Chuyển thư mục ngày (YYYY-MM-DD) quá hạn vào Thùng rác Google Drive (an toàn, khôi phục được trong 30 ngày). Cần đăng nhập OAuth 2.0 (nếu đăng nhập từ bản cũ, hãy đăng xuất rồi đăng nhập lại 1 lần để cấp quyền xóa).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Tối ưu phát lại mượt mà") {
                    Picker("Trình phát video", selection: $driveService.config.playerMode) {
                        ForEach(DrivePlayerMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Toggle("Tải đệm sẵn 2 clip tiếp theo (0ms)", isOn: $driveService.config.preloadNextClips)

                    Stepper("Giới hạn bộ đệm: \(driveService.config.maxCacheMB) MB", value: $driveService.config.maxCacheMB, in: 100...2000, step: 100)

                    HStack {
                        Text("Dung lượng đang đệm")
                        Spacer()
                        Text(cacheSizeText).foregroundStyle(.secondary)
                    }

                    Button(role: .destructive) {
                        Task {
                            await DriveClipCache.shared.clearAll()
                            driveService.clearIndexCache()
                            await refreshCacheSize()
                            alertMessage = "Đã xóa toàn bộ bộ đệm video."
                        }
                    } label: {
                        Label("Xóa bộ đệm video", systemImage: "trash")
                    }
                }

                Section("Thông tin ứng dụng") {
                    HStack {
                        Text("Phiên bản")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                apiKeyInput = driveService.apiKey
                accessTokenInput = driveService.manualAccessToken
                clientSecretInput = driveService.oauthClientSecret
                haTokenInput = haService.accessToken
                Task { await refreshCacheSize() }
            }
            .alert("DriveCam", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private func runManualCleanup() async {
        isCleaningOld = true
        defer { isCleaningOld = false }
        let days = driveService.config.retentionDays
        guard days > 0 else { return }
        do {
            let count = try await driveService.cleanupOldDayFolders(olderThanDays: days)
            driveService.config.lastRetentionCleanupEpoch = Date().timeIntervalSince1970
            if count > 0 {
                await engine.loadCameras()
                alertMessage = "Đã chuyển \(count) thư mục ngày cũ quá \(days) ngày vào Thùng rác Google Drive."
            } else {
                alertMessage = "Không có thư mục ngày nào cũ hơn \(days) ngày."
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func testHAConnection() async {
        isTestingHA = true
        defer { isTestingHA = false }
        do {
            let cams = try await haService.loadCameras(baseURL: driveService.config.haBaseURL)
            let names = cams.map(\.friendlyName).joined(separator: ", ")
            alertMessage = "Kết nối Home Assistant thành công! Tìm thấy \(cams.count) camera: \(names)"
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func testConnection() async {
        isTesting = true
        defer { isTesting = false }
        do {
            let cams = try await driveService.listCameraFolders()
            await engine.loadCameras()
            let names = cams.map(\.friendlyCameraName).joined(separator: ", ")
            alertMessage = "Kết nối thành công! Tìm thấy \(cams.count) camera: \(names)"
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func refreshCacheSize() async {
        let bytes = await DriveClipCache.shared.totalCacheBytes()
        cacheSizeText = String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}
