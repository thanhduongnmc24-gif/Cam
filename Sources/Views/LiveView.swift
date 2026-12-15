import AVFoundation
import SwiftUI

struct LiveView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    @EnvironmentObject var haService: HALiveService
    let onOpenSettings: () -> Void

    @StateObject private var singlePlayer = HALiveStreamPlayer()
    @State private var selectedCameraId: String = ""
    @State private var isFullscreen: Bool = false
    @State private var showingPicker: Bool = false
    @State private var activeAudioEntityId: String? = nil
    @State private var reconnectNonce: Int = 0
    @State private var singleMuted: Bool = false

    private var baseURL: String {
        driveService.config.haBaseURL
    }

    private var isConfigured: Bool {
        haService.isConfigured(baseURL: baseURL)
    }

    private var selectedCamera: HACameraEntity? {
        if let match = haService.cameras.first(where: { $0.id == selectedCameraId }) {
            return match
        }
        if let saved = haService.cameras.first(where: { $0.id == driveService.config.lastLiveCameraId }) {
            return saved
        }
        return haService.cameras.first
    }

    private var activeMultiCameras: [HACameraEntity] {
        let saved = driveService.config.liveMultiCamIds
        let matched = haService.cameras.filter { saved.contains($0.id) }
        if !matched.isEmpty { return matched }
        return Array(haService.cameras.prefix(4))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !isConfigured {
                    setupNeededView
                } else if haService.isLoadingCameras && haService.cameras.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        ProgressView().tint(.cyan)
                        Text("Đang tải danh sách camera từ Home Assistant...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                } else if haService.cameras.isEmpty {
                    emptyCamerasView
                } else if driveService.config.isLiveMultiCamMode {
                    multiCamLiveView
                } else {
                    singleCamLiveView
                }
            }
            .background(Color(red: 0.04, green: 0.07, blue: 0.11).ignoresSafeArea())
            .navigationTitle("Trực tiếp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if isConfigured && haService.cameras.count > 1 {
                        Button {
                            let next = !driveService.config.isLiveMultiCamMode
                            driveService.config.isLiveMultiCamMode = next
                            if next {
                                singlePlayer.stop()
                            } else {
                                reconnectNonce &+= 1
                            }
                        } label: {
                            Label(
                                driveService.config.isLiveMultiCamMode ? "1 Cam" : "Đa cam",
                                systemImage: driveService.config.isLiveMultiCamMode ? "rectangle.fill" : "square.grid.2x2.fill"
                            )
                            .font(.caption.bold())
                        }
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isConfigured {
                        Button {
                            Task {
                                _ = try? await haService.loadCameras(baseURL: baseURL)
                                reconnectNonce &+= 1
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
            .fullScreenCover(isPresented: $isFullscreen) {
                fullscreenLiveView
            }
            .sheet(isPresented: $showingPicker) {
                LiveCamPickerSheet(
                    allCameras: haService.cameras,
                    selectedIds: Binding(
                        get: {
                            driveService.config.liveMultiCamIds.isEmpty
                                ? Array(haService.cameras.prefix(4).map(\.id))
                                : driveService.config.liveMultiCamIds
                        },
                        set: { driveService.config.liveMultiCamIds = $0 }
                    )
                )
            }
            .task {
                if isConfigured && haService.cameras.isEmpty {
                    if let cams = try? await haService.loadCameras(baseURL: baseURL) {
                        if selectedCameraId.isEmpty {
                            selectedCameraId = cams.first(where: { $0.id == driveService.config.lastLiveCameraId })?.id ?? cams.first?.id ?? ""
                        }
                    }
                } else if selectedCameraId.isEmpty, let first = selectedCamera {
                    selectedCameraId = first.id
                }
            }
            .onDisappear {
                singlePlayer.stop()
            }
        }
    }

    // MARK: - Single-Cam Live Mode

    private var singleCamLiveView: some View {
        ScrollView {
            VStack(spacing: 12) {
                // Camera ComboBox Row
                HStack(spacing: 8) {
                    Menu {
                        ForEach(haService.cameras) { cam in
                            Button {
                                selectedCameraId = cam.id
                                driveService.config.lastLiveCameraId = cam.id
                            } label: {
                                HStack {
                                    Text(cam.friendlyName)
                                    if selectedCamera?.id == cam.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "video.fill")
                                .foregroundStyle(.cyan)
                                .font(.caption)
                            Text(selectedCamera?.friendlyName ?? "Chọn camera")
                                .font(.subheadline.bold())
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.1))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    Button {
                        singleMuted.toggle()
                        singlePlayer.isMuted = singleMuted
                    } label: {
                        Image(systemName: singleMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.subheadline)
                            .foregroundStyle(singleMuted ? .white.opacity(0.8) : .cyan)
                            .padding(10)
                            .background(Color.white.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                // Video Player Card
                ZStack {
                    Color.black

                    if singlePlayer.usingSnapshotFallback, let img = singlePlayer.snapshotImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                    } else {
                        AVPlayerSurfaceView(player: singlePlayer.avPlayer)
                    }

                    if singlePlayer.isLoading {
                        VStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text("Đang kết nối luồng trực tiếp...")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.8))
                        }
                        .padding(14)
                        .background(Color.black.opacity(0.65))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    VStack {
                        HStack {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(singlePlayer.isLive ? Color.red : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(singlePlayer.isLive ? "LIVE" : singlePlayer.statusText)
                                    .font(.caption2.bold())
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.65))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())

                            Spacer()

                            Button {
                                isFullscreen = true
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption.bold())
                                    .padding(8)
                                    .background(Color.black.opacity(0.6))
                                    .foregroundStyle(.white)
                                    .clipShape(Circle())
                            }
                        }
                        .padding(10)
                        Spacer()
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 10)
                .task(id: "\(selectedCamera?.id ?? "")|\(baseURL)|\(reconnectNonce)") {
                    guard let cam = selectedCamera else { return }
                    singlePlayer.isMuted = singleMuted
                    await singlePlayer.start(entityId: cam.id, baseURL: baseURL, service: haService)
                }

                // Quick Camera Switch List
                VStack(alignment: .leading, spacing: 8) {
                    Text("Danh sách camera (\(haService.cameras.count))")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(haService.cameras) { cam in
                            let isSelected = selectedCamera?.id == cam.id
                            Button {
                                selectedCameraId = cam.id
                                driveService.config.lastLiveCameraId = cam.id
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(cam.isUnavailable ? Color.gray : (isSelected ? Color.red : Color.green))
                                        .frame(width: 8, height: 8)
                                    Text(cam.friendlyName)
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                                .background(isSelected ? Color.cyan.opacity(0.22) : Color.white.opacity(0.06))
                                .foregroundStyle(.white)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(isSelected ? Color.cyan : Color.white.opacity(0.08), lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
            .padding(.bottom, 16)
        }
    }

    // MARK: - Multi-Cam Live Mode (Unlimited + "+" tile)

    private var multiCamLiveView: some View {
        ScrollView {
            VStack(spacing: 10) {
                HStack {
                    Text("Đang xem \(activeMultiCameras.count) camera trực tiếp")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        showingPicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                            Text("Thêm cam (\(activeMultiCameras.count))")
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.cyan.opacity(0.24))
                        .foregroundStyle(.cyan)
                        .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(activeMultiCameras) { cam in
                        LiveCamTileView(
                            camera: cam,
                            baseURL: baseURL,
                            reconnectNonce: reconnectNonce,
                            isAudioActive: activeAudioEntityId == cam.id,
                            canRemove: activeMultiCameras.count > 1,
                            onToggleAudio: {
                                activeAudioEntityId = (activeAudioEntityId == cam.id) ? nil : cam.id
                            },
                            onTapExpand: {
                                selectedCameraId = cam.id
                                driveService.config.lastLiveCameraId = cam.id
                                driveService.config.isLiveMultiCamMode = false
                            },
                            onRemove: {
                                var ids = activeMultiCameras.map(\.id)
                                ids.removeAll { $0 == cam.id }
                                if !ids.isEmpty {
                                    driveService.config.liveMultiCamIds = ids
                                }
                            }
                        )
                    }

                    Button {
                        showingPicker = true
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title)
                                .foregroundStyle(.cyan)
                            Text("Thêm camera")
                                .font(.caption.bold())
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .background(Color.white.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                                .foregroundStyle(.cyan.opacity(0.55))
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(.horizontal, 10)
            }
            .padding(.bottom, 16)
        }
    }

    // MARK: - Fullscreen Single Live

    private var fullscreenLiveView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if singlePlayer.usingSnapshotFallback, let img = singlePlayer.snapshotImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .ignoresSafeArea()
            } else {
                AVPlayerSurfaceView(player: singlePlayer.avPlayer)
                    .ignoresSafeArea()
            }

            VStack {
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(Color.red).frame(width: 8, height: 8)
                        Text(selectedCamera?.friendlyName ?? "LIVE")
                            .font(.subheadline.bold())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.65))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())

                    Spacer()

                    Button {
                        singleMuted.toggle()
                        singlePlayer.isMuted = singleMuted
                    } label: {
                        Image(systemName: singleMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .padding(10)
                            .background(Color.black.opacity(0.65))
                            .foregroundStyle(singleMuted ? .white : .cyan)
                            .clipShape(Circle())
                    }

                    Button {
                        isFullscreen = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .padding(10)
                            .background(Color.black.opacity(0.65))
                            .foregroundStyle(.white)
                            .clipShape(Circle())
                    }
                }
                .padding()
                Spacer()
            }
        }
    }

    // MARK: - Setup / Empty States

    private var setupNeededView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 52))
                .foregroundStyle(.cyan)
            Text("Xem trực tiếp qua 4G / Wi-Fi")
                .font(.title3.bold())
                .foregroundStyle(.white)
            Text("Nhập Long-Lived Access Token của Home Assistant (\(driveService.config.haBaseURL)) trong mục Cài đặt để xem trực tiếp tất cả camera có âm thanh qua 4G.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button(action: onOpenSettings) {
                Text("Mở Cài đặt kết nối HA")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(Color.cyan)
                    .foregroundStyle(.black)
                    .clipShape(Capsule())
            }
            Spacer()
        }
    }

    private var emptyCamerasView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "video.slash")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(haService.lastError ?? "Chưa tìm thấy camera nào trên Home Assistant.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button {
                Task { _ = try? await haService.loadCameras(baseURL: baseURL) }
            } label: {
                Text("Thử tải lại")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.cyan.opacity(0.2))
                    .foregroundStyle(.cyan)
                    .clipShape(Capsule())
            }
            Spacer()
        }
    }
}

private struct LiveCamTileView: View {
    @EnvironmentObject var haService: HALiveService
    let camera: HACameraEntity
    let baseURL: String
    let reconnectNonce: Int
    let isAudioActive: Bool
    let canRemove: Bool
    let onToggleAudio: () -> Void
    let onTapExpand: () -> Void
    let onRemove: () -> Void

    @StateObject private var player = HALiveStreamPlayer()

    var body: some View {
        ZStack {
            Color.black

            if player.usingSnapshotFallback, let img = player.snapshotImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                AVPlayerSurfaceView(player: player.avPlayer)
            }

            if player.isLoading {
                ProgressView().tint(.white)
            }

            VStack {
                HStack(spacing: 4) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(player.isLive ? Color.red : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(camera.friendlyName)
                            .font(.caption2.bold())
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.68))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())

                    Spacer()

                    if canRemove {
                        Button(action: onRemove) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(5)
                                .background(Color.black.opacity(0.7))
                                .clipShape(Circle())
                        }
                    }
                }
                .padding(5)

                Spacer()

                HStack {
                    if !player.usingSnapshotFallback {
                        Button(action: onToggleAudio) {
                            Image(systemName: isAudioActive ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                .font(.caption2)
                                .foregroundStyle(isAudioActive ? .cyan : .white.opacity(0.8))
                                .padding(6)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Circle())
                        }
                    }
                    Spacer()
                    Button(action: onTapExpand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(Color.black.opacity(0.65))
                            .clipShape(Circle())
                    }
                }
                .padding(5)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isAudioActive ? Color.cyan : Color.white.opacity(0.14), lineWidth: isAudioActive ? 1.5 : 1)
        )
        .task(id: "\(camera.id)|\(baseURL)|\(reconnectNonce)") {
            player.isMuted = !isAudioActive
            await player.start(entityId: camera.id, baseURL: baseURL, service: haService)
        }
        .onDisappear {
            player.stop()
        }
        .onChange(of: isAudioActive) { active in
            player.isMuted = !active
        }
    }
}

private struct LiveCamPickerSheet: View {
    let allCameras: [HACameraEntity]
    @Binding var selectedIds: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Chọn camera xem trực tiếp (không giới hạn số lượng)") {
                    ForEach(allCameras) { cam in
                        let isSelected = selectedIds.contains(cam.id)
                        Button {
                            if isSelected {
                                if selectedIds.count > 1 {
                                    selectedIds.removeAll { $0 == cam.id }
                                }
                            } else {
                                selectedIds.append(cam.id)
                            }
                        } label: {
                            HStack {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? .cyan : .secondary)
                                Text(cam.friendlyName)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Chọn camera trực tiếp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Chọn tất cả") {
                        selectedIds = allCameras.map(\.id)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") { dismiss() }
                        .bold()
                }
            }
        }
    }
}
