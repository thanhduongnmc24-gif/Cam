import AVFoundation
import SwiftUI

struct PlaybackView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    @EnvironmentObject var engine: DrivePlaybackEngine
    let onOpenSettings: () -> Void

    @State private var isFullscreen = false
    @State private var isScrubbing = false
    @State private var scrubSeconds: Double = 0
    @State private var showingMultiCamPicker = false

    private let speeds: [Float] = [0.5, 1.0, 1.5, 2.0, 4.0, 8.0]

    private var activeMultiCameras: [DriveFileItem] {
        let saved = driveService.config.multiCamSelectedIds
        let matched = engine.cameraFolders.filter { saved.contains($0.id) }
        if !matched.isEmpty { return Array(matched.prefix(4)) }
        return Array(engine.cameraFolders.prefix(4))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !driveService.isConfigured {
                    setupNeededView
                } else {
                    cameraMonthDayControls
                    if driveService.config.isMultiCamMode {
                        MultiCamGridView(
                            selectedCameras: activeMultiCameras,
                            dayName: engine.selectedDay?.name ?? "",
                            hour: engine.selectedHour,
                            onFocusSingleCamera: { cam in
                                driveService.config.isMultiCamMode = false
                                Task { await engine.selectCamera(cam) }
                            },
                            onOpenCameraPicker: { showingMultiCamPicker = true }
                        )
                    } else {
                        playerCard
                        timelineAndClipsList
                    }
                }
            }
            .background(Color(red: 0.04, green: 0.07, blue: 0.11).ignoresSafeArea())
            .navigationTitle("DriveCam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if driveService.isConfigured && engine.cameraFolders.count > 1 {
                        Button {
                            let nextMode = !driveService.config.isMultiCamMode
                            driveService.config.isMultiCamMode = nextMode
                            if nextMode {
                                engine.stopPlayback()
                            } else if let clip = engine.currentClip {
                                Task { await engine.playClip(clip, seekOffsetSeconds: engine.currentTimeSeconds, autoPlay: true) }
                            }
                        } label: {
                            Label(
                                driveService.config.isMultiCamMode ? "1 Cam" : "Đa cam",
                                systemImage: driveService.config.isMultiCamMode ? "rectangle.fill" : "square.grid.2x2.fill"
                            )
                            .font(.caption.bold())
                        }
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        ForEach(DrivePlayerMode.allCases) { mode in
                            Button {
                                driveService.config.playerMode = mode
                                if !driveService.config.isMultiCamMode, let clip = engine.currentClip {
                                    let offset = engine.currentTimeSeconds
                                    Task { await engine.playClip(clip, seekOffsetSeconds: offset, autoPlay: engine.isPlaying) }
                                }
                            } label: {
                                HStack {
                                    Text(mode.title)
                                    if driveService.config.playerMode == mode {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(engine.usingVLC ? "VLC" : "AVPlayer")
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Capsule())
                    }

                    Button {
                        Task {
                            driveService.clearIndexCache()
                            if let day = engine.selectedDay {
                                await engine.selectDay(day, forceRefresh: true)
                            } else {
                                await engine.loadCameras()
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = engine.toastMessage {
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.85))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                        .padding(.bottom, 16)
                        .transition(.opacity)
                }
            }
            .fullScreenCover(isPresented: $isFullscreen) {
                FullscreenPlaybackView(engine: engine)
            }
            .sheet(isPresented: $showingMultiCamPicker) {
                MultiCamPickerSheet(
                    allCameras: engine.cameraFolders,
                    selectedIds: Binding(
                        get: {
                            driveService.config.multiCamSelectedIds.isEmpty
                                ? Array(engine.cameraFolders.prefix(4).map(\.id))
                                : driveService.config.multiCamSelectedIds
                        },
                        set: { driveService.config.multiCamSelectedIds = $0 }
                    )
                )
            }
            .task {
                engine.bind(service: driveService)
                if engine.cameraFolders.isEmpty && driveService.isConfigured {
                    await engine.loadCameras()
                }
            }
        }
    }

    // MARK: - ComboBox Camera + ComboBox Month + Days in Month

    private var cameraMonthDayControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                // Camera ComboBox
                Menu {
                    ForEach(engine.cameraFolders) { cam in
                        Button {
                            Task { await engine.selectCamera(cam) }
                        } label: {
                            HStack {
                                Text(cam.friendlyCameraName)
                                if engine.selectedCamera?.id == cam.id {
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
                        Text(engine.selectedCamera?.friendlyCameraName ?? "Chọn camera")
                            .font(.subheadline.bold())
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.1))
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                // Month ComboBox
                if !engine.availableMonths.isEmpty {
                    Menu {
                        ForEach(engine.availableMonths, id: \.self) { ym in
                            Button {
                                Task { await engine.selectMonth(ym) }
                            } label: {
                                HStack {
                                    Text(DriveFileItem.displayMonthTitle(for: ym))
                                    if engine.selectedMonth == ym {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar")
                                .foregroundStyle(Color(red: 0.06, green: 0.73, blue: 0.51))
                                .font(.caption)
                            Text(DriveFileItem.displayMonthTitle(for: engine.selectedMonth))
                                .font(.caption.bold())
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.1))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(.horizontal, 12)

            // Days inside selected Month
            if !engine.daysInSelectedMonth.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(engine.daysInSelectedMonth) { day in
                            let selected = engine.selectedDay?.id == day.id
                            Button {
                                Task { await engine.selectDay(day) }
                            } label: {
                                Text(day.shortDayLabel)
                                    .font(.caption.monospacedDigit().weight(selected ? .bold : .medium))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(selected ? Color(red: 0.06, green: 0.73, blue: 0.51) : Color.white.opacity(0.08))
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .padding(.top, 8)
    }

    // MARK: - Video Player

    private var playerCard: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black

                if engine.usingVLC {
                    VLCVideoSurfaceView(controller: engine.vlcController)
                } else {
                    AVPlayerSurfaceView(player: engine.avPlayer)
                }

                if engine.isBuffering || engine.isIndexingDay {
                    ProgressView()
                        .scaleEffect(1.2)
                        .tint(.white)
                        .padding(14)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Circle())
                }

                if engine.currentClip == nil && !engine.isIndexingDay && !engine.isLoadingFolders {
                    VStack(spacing: 6) {
                        Image(systemName: "film.stack")
                            .font(.title)
                            .foregroundStyle(.secondary)
                        Text(engine.errorMessage ?? "Chưa có video trong ngày đã chọn")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }

                VStack {
                    HStack {
                        if let clip = engine.currentClip {
                            HStack(spacing: 6) {
                                Text(clip.startClockLabel)
                                    .font(.caption2.monospacedDigit().bold())
                                Text(engine.isPlayingFromCache ? "⚡ Đệm" : "☁️ Drive")
                                    .font(.caption2.bold())
                                    .foregroundStyle(engine.isPlayingFromCache ? .green : .cyan)
                                if engine.nextClipReady {
                                    Text("• Kế tiếp 0ms")
                                        .font(.caption2)
                                        .foregroundStyle(.green.opacity(0.9))
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.68))
                            .clipShape(Capsule())
                        }
                        Spacer()
                        Button { isFullscreen = true } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption.bold())
                                .padding(7)
                                .background(Color.black.opacity(0.68))
                                .foregroundStyle(.white)
                                .clipShape(Circle())
                        }
                    }
                    .padding(8)
                    Spacer()
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 12)
            .padding(.top, 8)

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text(formatClock(isScrubbing ? scrubSeconds : engine.currentTimeSeconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { isScrubbing ? scrubSeconds : engine.currentTimeSeconds },
                            set: { scrubSeconds = $0 }
                        ),
                        in: 0...max(1, engine.durationSeconds),
                        onEditingChanged: { editing in
                            if editing {
                                isScrubbing = true
                                scrubSeconds = engine.currentTimeSeconds
                            } else {
                                isScrubbing = false
                                engine.seekCurrentClip(to: scrubSeconds)
                            }
                        }
                    )
                    .tint(.cyan)

                    Text(formatClock(engine.durationSeconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }

                HStack(spacing: 14) {
                    Button { engine.toggleMute() } label: {
                        Image(systemName: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .foregroundStyle(engine.isMuted ? Color.secondary : Color.cyan)
                    }

                    Spacer()

                    Button { engine.playPreviousClip() } label: { Image(systemName: "backward.end.fill") }
                    Button { engine.skip(seconds: -15) } label: { Image(systemName: "gobackward.15") }
                    Button { engine.togglePlayPause() } label: {
                        Image(systemName: engine.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(.cyan)
                    }
                    Button { engine.skip(seconds: 15) } label: { Image(systemName: "goforward.15") }
                    Button { engine.playNextClip() } label: { Image(systemName: "forward.end.fill") }

                    Spacer()

                    Menu {
                        ForEach(speeds, id: \.self) { sp in
                            Button { engine.setPlaybackRate(sp) } label: { Text(speedLabel(sp)) }
                        }
                    } label: {
                        Text(speedLabel(engine.playbackRate))
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Capsule())
                    }

                    Button {
                        Task { await engine.saveCurrentClipToPhotos() }
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .disabled(engine.currentClip == nil)
                }
                .font(.subheadline)
                .foregroundStyle(.white)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Timeline & Clips

    private var timelineAndClipsList: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let err = engine.errorMessage {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(err).font(.caption).foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                DriveTimelineView(
                    clips: engine.dayIndex?.allClips ?? [],
                    currentDayMinute: engine.currentDayMinute,
                    isIndexingBackground: !(engine.dayIndex?.isFullyIndexed ?? true),
                    onScrubToMinute: { engine.scrubToDayMinute($0) }
                )

                if let index = engine.dayIndex, !index.availableHours.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(index.availableHours, id: \.self) { hour in
                                let clips = index.clipsByHour[hour]
                                let isSel = engine.selectedHour == hour
                                Button {
                                    Task { await engine.selectHour(hour, autoPlayFirst: true) }
                                } label: {
                                    VStack(spacing: 2) {
                                        Text(String(format: "%02dh", hour)).font(.caption.bold())
                                        Text(clips != nil ? "\(clips!.count) clip" : "...")
                                            .font(.system(size: 9))
                                            .opacity(0.75)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isSel ? Color.cyan : Color.white.opacity(0.08))
                                    .foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                    }

                    let hourClips = index.clipsByHour[engine.selectedHour] ?? []
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(hourClips) { clip in
                            let isActive = engine.currentClip?.id == clip.id
                            Button {
                                Task { await engine.playClip(clip, seekOffsetSeconds: 0, autoPlay: true) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Image(systemName: isActive ? "play.fill" : "film")
                                            .font(.caption2)
                                            .foregroundStyle(isActive ? Color.cyan : Color.secondary)
                                        Text(clip.shortBadgeLabel)
                                            .font(.caption.monospacedDigit().bold())
                                            .foregroundStyle(.white)
                                    }
                                    Text(clip.formattedSize.isEmpty ? clip.fileName : clip.formattedSize)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(isActive ? Color.cyan.opacity(0.22) : Color.white.opacity(0.06))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9)
                                        .stroke(isActive ? Color.cyan : Color.clear, lineWidth: 1.2)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
        }
    }

    private var setupNeededView: some View {
        VStack(spacing: 16) {
            Image(systemName: "externaldrive.badge.icloud")
                .font(.system(size: 56))
                .foregroundStyle(.cyan)
            Text("Kết nối Google Drive")
                .font(.title3.bold())
            Text("Dán Link thư mục Camera-NEC trên Google Drive và đăng nhập OAuth 2.0 (hoặc API Key) để xem lại toàn bộ camera mượt mà.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button {
                onOpenSettings()
            } label: {
                Label("Mở Cài đặt Google Drive", systemImage: "gearshape.fill")
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color.cyan)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let s = Int(seconds)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func speedLabel(_ speed: Float) -> String {
        speed == floor(speed) ? "\(Int(speed))×" : String(format: "%.1f×", speed)
    }
}

private struct MultiCamPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let allCameras: [DriveFileItem]
    @Binding var selectedIds: [String]

    var body: some View {
        NavigationStack {
            List {
                Section("Chọn tối đa 4 camera xem cùng lúc") {
                    ForEach(allCameras) { cam in
                        let checked = selectedIds.contains(cam.id)
                        Button {
                            if checked {
                                if selectedIds.count > 1 {
                                    selectedIds.removeAll { $0 == cam.id }
                                }
                            } else if selectedIds.count < 4 {
                                selectedIds.append(cam.id)
                            }
                        } label: {
                            HStack {
                                Label(cam.friendlyCameraName, systemImage: "video.fill")
                                    .foregroundStyle(.white)
                                Spacer()
                                if checked {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.cyan)
                                } else {
                                    Image(systemName: "circle")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Chọn camera (Đa cam)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

struct AVPlayerSurfaceView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> AVPlayerContainerUIView {
        let view = AVPlayerContainerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: AVPlayerContainerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

final class AVPlayerContainerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct FullscreenPlaybackView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var engine: DrivePlaybackEngine
    @State private var showOverlay = true
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            Group {
                if engine.usingVLC {
                    VLCVideoSurfaceView(controller: engine.vlcController)
                } else {
                    AVPlayerSurfaceView(player: engine.avPlayer)
                }
            }
            .scaleEffect(scale)
            .ignoresSafeArea()
            .gesture(
                MagnificationGesture()
                    .onChanged { val in scale = max(1.0, min(4.0, lastScale * val)) }
                    .onEnded { _ in
                        lastScale = scale
                        if scale <= 1.05 {
                            withAnimation(.spring()) { scale = 1.0; lastScale = 1.0 }
                        }
                    }
            )
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) { showOverlay.toggle() }
            }

            if showOverlay {
                VStack {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.headline)
                                .padding(10)
                                .background(Color.black.opacity(0.65))
                                .foregroundStyle(.white)
                                .clipShape(Circle())
                        }
                        if let clip = engine.currentClip {
                            VStack(alignment: .leading) {
                                Text("\(clip.cameraName) • \(clip.dayName)")
                                    .font(.subheadline.bold())
                                Text(clip.startClockLabel)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.cyan)
                            }
                            .foregroundStyle(.white)
                        }
                        Spacer()
                        Button { engine.toggleMute() } label: {
                            Image(systemName: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.headline)
                                .padding(10)
                                .background(Color.black.opacity(0.65))
                                .foregroundStyle(engine.isMuted ? .white.opacity(0.7) : .cyan)
                                .clipShape(Circle())
                        }
                    }
                    .padding()

                    Spacer()

                    HStack(spacing: 24) {
                        Button { engine.playPreviousClip() } label: { Image(systemName: "backward.end.fill") }
                        Button { engine.skip(seconds: -15) } label: { Image(systemName: "gobackward.15") }
                        Button { engine.togglePlayPause() } label: {
                            Image(systemName: engine.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.cyan)
                        }
                        Button { engine.skip(seconds: 15) } label: { Image(systemName: "goforward.15") }
                        Button { engine.playNextClip() } label: { Image(systemName: "forward.end.fill") }
                    }
                    .font(.title3)
                    .foregroundStyle(.white)
                    .padding()
                    .background(Color.black.opacity(0.65))
                    .clipShape(Capsule())
                    .padding(.bottom, 24)
                }
            }
        }
        .statusBarHidden(!showOverlay)
    }
}
