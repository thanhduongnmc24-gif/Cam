import AVFoundation
import SwiftUI

@MainActor
final class MultiCamTilePlayer: ObservableObject {
    @Published var currentClip: DriveClip? = nil
    @Published var isLoading: Bool = false
    @Published var statusText: String = "Chờ tải..."
    @Published var usingVLC: Bool = false
    @Published var isMuted: Bool = true {
        didSet {
            avPlayer.isMuted = isMuted
            vlcController.isMuted = isMuted
        }
    }

    let avPlayer = AVPlayer()
    let vlcController = VLCPlaybackController()

    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var hourClips: [DriveClip] = []
    private var currentIndex: Int = 0
    private var loadGeneration: UInt64 = 0
    private var driveService: GoogleDriveService?

    init() {
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        avPlayer.isMuted = true
        vlcController.isMuted = true
        vlcController.onEnded = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.advanceToNext()
            }
        }
    }

    func load(camera: DriveFileItem, dayName: String, hour: Int, service: GoogleDriveService) async {
        driveService = service
        loadGeneration &+= 1
        let gen = loadGeneration
        stopInternal()
        isLoading = true
        statusText = "Đang tìm \(dayName) \(String(format: "%02dh", hour))..."

        do {
            let days = try await service.listDayFolders(cameraFolderId: camera.id)
            guard gen == loadGeneration else { return }
            guard let matchedDay = days.first(where: { $0.name == dayName }) else {
                isLoading = false
                statusText = "Không có ngày \(dayName)"
                return
            }
            let hours = try await service.listChildren(parentId: matchedDay.id, foldersOnly: true)
            guard gen == loadGeneration else { return }
            guard let matchedHour = hours.first(where: { DriveClip.parseHourFolder($0.name) == hour }) else {
                isLoading = false
                statusText = "Không có video giờ \(String(format: "%02dh", hour))"
                return
            }
            let clips = try await service.fetchClipsForHour(
                cameraName: camera.friendlyCameraName,
                dayName: dayName,
                hour: hour,
                hourFolder: matchedHour
            )
            guard gen == loadGeneration else { return }
            guard !clips.isEmpty else {
                isLoading = false
                statusText = "Trống"
                return
            }
            hourClips = clips
            currentIndex = clips.count - 1
            await playIndex(currentIndex, generation: gen)
        } catch {
            guard gen == loadGeneration else { return }
            isLoading = false
            statusText = "Lỗi tải"
        }
    }

    func playIndex(_ idx: Int, generation: UInt64? = nil) async {
        guard let service = driveService, idx >= 0, idx < hourClips.count else { return }
        let gen = generation ?? loadGeneration
        currentIndex = idx
        let clip = hourClips[idx]
        currentClip = clip
        isLoading = true
        statusText = clip.startClockLabel

        do {
            let mode = service.config.playerMode
            if let local = await DriveClipCache.shared.localFileURL(for: clip.id) {
                guard gen == loadGeneration else { return }
                startPlayer(url: local, headers: [:], useVLC: mode == .vlc)
            } else {
                let (remoteURL, headers) = try await service.mediaRequest(for: clip)
                guard gen == loadGeneration else { return }
                if let downloaded = await DriveClipCache.shared.preload(
                    clipId: clip.id,
                    remoteURL: remoteURL,
                    headers: headers,
                    maxCacheMB: service.config.maxCacheMB
                ) {
                    guard gen == loadGeneration else { return }
                    startPlayer(url: downloaded, headers: [:], useVLC: mode == .vlc)
                } else {
                    guard gen == loadGeneration else { return }
                    startPlayer(url: remoteURL, headers: headers, useVLC: mode == .vlc)
                }
            }
        } catch {
            guard gen == loadGeneration else { return }
            isLoading = false
            statusText = "Lỗi phát"
        }
    }

    private func startPlayer(url: URL, headers: [String: String], useVLC: Bool) {
        usingVLC = useVLC
        if useVLC {
            avPlayer.pause()
            avPlayer.replaceCurrentItem(with: nil)
            vlcController.isMuted = isMuted
            vlcController.play(url: url, headers: headers, seekSeconds: 0, rate: 1.0, autoPlay: true)
            isLoading = false
        } else {
            vlcController.stop()
            let asset = headers.isEmpty
                ? AVURLAsset(url: url)
                : AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 10
            observe(item: item)
            avPlayer.replaceCurrentItem(with: item)
            avPlayer.isMuted = isMuted
            avPlayer.play()
        }
    }

    private func observe(item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObservation?.invalidate()

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] pi, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.usingVLC else { return }
                switch pi.status {
                case .readyToPlay:
                    self.isLoading = false
                    if pi.presentationSize.width <= 1 || pi.presentationSize.height <= 1, let clip = self.currentClip, let service = self.driveService {
                        if let (remote, headers) = try? await service.mediaRequest(for: clip) {
                            self.startPlayer(url: remote, headers: headers, useVLC: true)
                        }
                    }
                case .failed:
                    self.isLoading = false
                    if let clip = self.currentClip, let service = self.driveService,
                       let (remote, headers) = try? await service.mediaRequest(for: clip) {
                        self.startPlayer(url: remote, headers: headers, useVLC: true)
                    }
                default:
                    break
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.advanceToNext()
            }
        }
    }

    private func advanceToNext() async {
        if currentIndex + 1 < hourClips.count {
            await playIndex(currentIndex + 1)
        }
    }

    func stop() {
        loadGeneration &+= 1
        stopInternal()
    }

    private func stopInternal() {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObservation?.invalidate()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        vlcController.stop()
        isLoading = false
    }
}

struct MultiCamGridView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    @EnvironmentObject var engine: DrivePlaybackEngine

    let selectedCameras: [DriveFileItem]
    let dayName: String
    let hour: Int
    let onFocusSingleCamera: (DriveFileItem) -> Void
    let onOpenCameraPicker: () -> Void

    @State private var activeAudioCamId: String? = nil

    private var columns: [GridItem] {
        let count = selectedCameras.count <= 1 ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                HStack {
                    Text("Đang xem đồng bộ \(selectedCameras.count) camera • \(dayName) (\(String(format: "%02dh", hour)))")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        onOpenCameraPicker()
                    } label: {
                        Label("Chọn cam", systemImage: "checklist")
                            .font(.caption.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.cyan.opacity(0.22))
                            .foregroundStyle(.cyan)
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 12)

                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(selectedCameras) { cam in
                        MultiCamTileView(
                            camera: cam,
                            dayName: dayName,
                            hour: hour,
                            isAudioActive: activeAudioCamId == cam.id,
                            onToggleAudio: {
                                activeAudioCamId = (activeAudioCamId == cam.id) ? nil : cam.id
                            },
                            onTapExpand: {
                                onFocusSingleCamera(cam)
                            }
                        )
                    }
                }
                .padding(.horizontal, 10)

                if let index = engine.dayIndex, !index.availableHours.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(index.availableHours, id: \.self) { h in
                                let isSel = engine.selectedHour == h
                                Button {
                                    engine.selectedHour = h
                                } label: {
                                    Text(String(format: "%02dh", h))
                                        .font(.caption.bold())
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(isSel ? Color.cyan : Color.white.opacity(0.08))
                                        .foregroundStyle(.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }
}

private struct MultiCamTileView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    let camera: DriveFileItem
    let dayName: String
    let hour: Int
    let isAudioActive: Bool
    let onToggleAudio: () -> Void
    let onTapExpand: () -> Void

    @StateObject private var tilePlayer = MultiCamTilePlayer()

    var body: some View {
        ZStack {
            Color.black

            if tilePlayer.usingVLC {
                VLCVideoSurfaceView(controller: tilePlayer.vlcController)
            } else {
                AVPlayerSurfaceView(player: tilePlayer.avPlayer)
            }

            if tilePlayer.isLoading {
                ProgressView().tint(.white)
            }

            VStack {
                HStack {
                    Text(camera.friendlyCameraName)
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.68))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                    Spacer()
                    if let clip = tilePlayer.currentClip {
                        Text(clip.startClockLabel)
                            .font(.system(size: 9, design: .monospaced).bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.65))
                            .foregroundStyle(.cyan)
                            .clipShape(Capsule())
                    }
                }
                .padding(5)

                Spacer()

                HStack {
                    Button(action: onToggleAudio) {
                        Image(systemName: isAudioActive ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .font(.caption2)
                            .foregroundStyle(isAudioActive ? .cyan : .white.opacity(0.8))
                            .padding(6)
                            .background(Color.black.opacity(0.65))
                            .clipShape(Circle())
                    }
                    Spacer()
                    if tilePlayer.currentClip == nil && !tilePlayer.isLoading {
                        Text(tilePlayer.statusText)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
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
        .onAppear {
            tilePlayer.isMuted = !isAudioActive
            Task { await tilePlayer.load(camera: camera, dayName: dayName, hour: hour, service: driveService) }
        }
        .onDisappear {
            tilePlayer.stop()
        }
        .onChange(of: isAudioActive) { active in
            tilePlayer.isMuted = !active
        }
        .onChange(of: "\(dayName)_\(hour)") { _ in
            Task { await tilePlayer.load(camera: camera, dayName: dayName, hour: hour, service: driveService) }
        }
    }
}
