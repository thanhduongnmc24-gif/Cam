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
    private var loadedKey: String = ""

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

    /// Loads the clip matching `(dayName, hour, targetMinute)` — supports ANY hour & minute, not just the latest!
    func load(camera: DriveFileItem, dayName: String, hour: Int, targetMinute: Int, service: GoogleDriveService) async {
        driveService = service
        guard !dayName.isEmpty else {
            statusText = "Chưa chọn ngày"
            return
        }

        let hourKey = "\(camera.id)|\(dayName)|\(hour)"
        // If we already loaded this hour's clip list, just jump directly to targetMinute!
        if hourKey == loadedKey, !hourClips.isEmpty {
            await playForMinute(targetMinute)
            return
        }

        loadGeneration &+= 1
        let gen = loadGeneration
        stopInternal()
        isLoading = true
        statusText = String(format: "Đang nạp %02d:%02d...", hour, targetMinute)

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
                statusText = String(format: "Không có giờ %02dh", hour)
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
            loadedKey = hourKey
            await playForMinute(targetMinute, generation: gen)
        } catch {
            guard gen == loadGeneration else { return }
            isLoading = false
            statusText = "Lỗi tải"
        }
    }

    private func playForMinute(_ targetMinute: Int, generation: UInt64? = nil) async {
        guard !hourClips.isEmpty else { return }
        let targetSecInHour = Double(targetMinute * 60)
        // Find clip that contains targetMinute, or closest clip in this hour
        var chosenIdx = hourClips.count - 1
        var seekOffset: Double = 0

        if let exactIdx = hourClips.firstIndex(where: { clip in
            let s = Double(clip.startMinute * 60 + clip.startSecond)
            let e = s + max(10.0, clip.durationSecondsEstimate)
            return targetSecInHour >= s && targetSecInHour <= e
        }) {
            chosenIdx = exactIdx
            let s = Double(hourClips[exactIdx].startMinute * 60 + hourClips[exactIdx].startSecond)
            seekOffset = max(0, targetSecInHour - s)
        } else if let nearestIdx = hourClips.indices.min(by: { a, b in
            let ta = Double(hourClips[a].startMinute * 60 + hourClips[a].startSecond)
            let tb = Double(hourClips[b].startMinute * 60 + hourClips[b].startSecond)
            return abs(ta - targetSecInHour) < abs(tb - targetSecInHour)
        }) {
            chosenIdx = nearestIdx
            seekOffset = 0
        }

        await playIndex(chosenIdx, seekOffset: seekOffset, generation: generation)
    }

    func playIndex(_ idx: Int, seekOffset: Double = 0, generation: UInt64? = nil) async {
        guard let service = driveService, idx >= 0, idx < hourClips.count else { return }
        let gen = generation ?? loadGeneration
        currentIndex = idx
        let clip = hourClips[idx]
        currentClip = clip
        isLoading = true
        statusText = clip.startClockLabel

        do {
            let mode = service.config.playerMode
            let localURL: URL
            if let cached = await DriveClipCache.shared.localFileURL(for: clip.id) {
                guard gen == loadGeneration else { return }
                localURL = cached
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
                    localURL = downloaded
                } else {
                    guard gen == loadGeneration else { return }
                    startPlayer(url: remoteURL, headers: headers, useVLC: mode == .vlc, seekOffset: seekOffset)
                    return
                }
            }
            startPlayer(url: localURL, headers: [:], useVLC: mode == .vlc, seekOffset: seekOffset)
        } catch {
            guard gen == loadGeneration else { return }
            isLoading = false
            statusText = "Lỗi phát"
        }
    }

    private func startPlayer(url: URL, headers: [String: String], useVLC: Bool, seekOffset: Double) {
        usingVLC = useVLC
        if useVLC {
            avPlayer.pause()
            avPlayer.replaceCurrentItem(with: nil)
            vlcController.isMuted = isMuted
            vlcController.play(url: url, headers: headers, seekSeconds: seekOffset, rate: 1.0, autoPlay: true)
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
            if seekOffset > 0.5 {
                avPlayer.seek(to: CMTime(seconds: seekOffset, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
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
                        if let local = await DriveClipCache.shared.localFileURL(for: clip.id) {
                            self.startPlayer(url: local, headers: [:], useVLC: true, seekOffset: 0)
                        } else if let (remote, headers) = try? await service.mediaRequest(for: clip) {
                            self.startPlayer(url: remote, headers: headers, useVLC: true, seekOffset: 0)
                        }
                    }
                case .failed:
                    self.isLoading = false
                    if let clip = self.currentClip, let service = self.driveService {
                        if let local = await DriveClipCache.shared.localFileURL(for: clip.id) {
                            self.startPlayer(url: local, headers: [:], useVLC: true, seekOffset: 0)
                        } else if let (remote, headers) = try? await service.mediaRequest(for: clip) {
                            self.startPlayer(url: remote, headers: headers, useVLC: true, seekOffset: 0)
                        }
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
    @Binding var selectedHour: Int
    @Binding var selectedMinute: Int
    let onFocusSingleCamera: (DriveFileItem) -> Void
    let onRemoveCamera: (DriveFileItem) -> Void
    let onOpenCameraPicker: () -> Void

    @State private var activeAudioCamId: String? = nil

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
    }

    private var hoursToShow: [Int] {
        if let avail = engine.dayIndex?.availableHours, !avail.isEmpty {
            return avail
        }
        return Array(0...23)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                // Hour + Minute ComboBoxes for Multi-Cam synced playback
                HStack(spacing: 8) {
                    // Hour ComboBox
                    Menu {
                        ForEach(hoursToShow, id: \.self) { h in
                            Button {
                                selectedHour = h
                            } label: {
                                HStack {
                                    Text(String(format: "%02d giờ", h))
                                    if selectedHour == h { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "clock.fill")
                                .foregroundStyle(.cyan)
                                .font(.caption)
                            Text(String(format: "%02d giờ", selectedHour))
                                .font(.caption.monospacedDigit().bold())
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.1))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    }

                    // Minute ComboBox (00...59)
                    Menu {
                        ForEach(0..<60, id: \.self) { m in
                            Button {
                                selectedMinute = m
                            } label: {
                                HStack {
                                    Text(String(format: "Phút %02d", m))
                                    if selectedMinute == m { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(String(format: "Phút %02d", selectedMinute))
                                .font(.caption.monospacedDigit().bold())
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.1))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    }

                    Spacer()

                    Button {
                        onOpenCameraPicker()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                            Text("Thêm cam (\(selectedCameras.count))")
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

                // Unlimited Multi-Cam Grid + "+" Add tile at the end
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(selectedCameras) { cam in
                        MultiCamTileView(
                            camera: cam,
                            dayName: dayName,
                            hour: selectedHour,
                            minute: selectedMinute,
                            isAudioActive: activeAudioCamId == cam.id,
                            canRemove: selectedCameras.count > 1,
                            onToggleAudio: {
                                activeAudioCamId = (activeAudioCamId == cam.id) ? nil : cam.id
                            },
                            onTapExpand: {
                                onFocusSingleCamera(cam)
                            },
                            onRemove: {
                                onRemoveCamera(cam)
                            }
                        )
                    }

                    // "+" Add camera tile
                    Button(action: onOpenCameraPicker) {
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
            .padding(.vertical, 8)
        }
    }
}

private struct MultiCamTileView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    let camera: DriveFileItem
    let dayName: String
    let hour: Int
    let minute: Int
    let isAudioActive: Bool
    let canRemove: Bool
    let onToggleAudio: () -> Void
    let onTapExpand: () -> Void
    let onRemove: () -> Void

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
                HStack(spacing: 4) {
                    Text(camera.friendlyCameraName)
                        .font(.caption2.bold())
                        .lineLimit(1)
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
            Task { await tilePlayer.load(camera: camera, dayName: dayName, hour: hour, targetMinute: minute, service: driveService) }
        }
        .onDisappear {
            tilePlayer.stop()
        }
        .onChange(of: isAudioActive) { active in
            tilePlayer.isMuted = !active
        }
        .onChange(of: "\(dayName)_\(hour)_\(minute)") { _ in
            Task { await tilePlayer.load(camera: camera, dayName: dayName, hour: hour, targetMinute: minute, service: driveService) }
        }
    }
}
