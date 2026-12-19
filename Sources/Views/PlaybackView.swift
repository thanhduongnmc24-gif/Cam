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
    @State private var multiCamMinute: Int = 0

    private let speeds: [Float] = [0.5, 1.0, 1.5, 2.0, 4.0, 8.0]

    private var activeMultiCameras: [DriveFileItem] {
        let saved = driveService.config.multiCamSelectedIds
        let matched = engine.cameraFolders.filter { saved.contains($0.id) }
        if !matched.isEmpty { return matched }
        return Array(engine.cameraFolders.prefix(4))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !driveService.isConfigured {
                    setupNeededView
                } else {
                    cameraMonthDaySingleRow
                    if driveService.config.isMultiCamMode {
                        MultiCamGridView(
                            selectedCameras: activeMultiCameras,
                            dayName: engine.selectedDay?.name ?? "",
                            selectedHour: $engine.selectedHour,
                            selectedMinute: $multiCamMinute,
                            onFocusSingleCamera: { cam in
                                driveService.config.isMultiCamMode = false
                                Task { await engine.selectCamera(cam) }
                            },
                            onRemoveCamera: { cam in
                                var ids = activeMultiCameras.map(\.id)
                                ids.removeAll { $0 == cam.id }
                                if !ids.isEmpty {
                                    driveService.config.multiCamSelectedIds = ids
                                }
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
                                multiCamMinute = engine.currentClip?.startMinute ?? 0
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

    // MARK: - Single Row: Camera ComboBox + Month ComboBox + Day ComboBox

    private var cameraMonthDaySingleRow: some View {
        HStack(spacing: 6) {
            // 1. Camera ComboBox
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
                HStack(spacing: 4) {
                    Image(systemName: "video.fill")
                        .foregroundStyle(.cyan)
                        .font(.caption2)
                    Text(engine.selectedCamera?.friendlyCameraName ?? "Camera")
                        .font(.caption.bold())
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.1))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }

            // 2. Month ComboBox
            Menu {
                ForEach(engine.availableMonths, id: \.self) { ym in
                    Button {
                        Task {
                            await engine.selectMonth(ym)
                            if driveService.config.isMultiCamMode { engine.stopPlayback() }
                        }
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
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .foregroundStyle(Color(red: 0.06, green: 0.73, blue: 0.51))
                        .font(.caption2)
                    Text(shortMonthTitle(engine.selectedMonth))
                        .font(.caption.monospacedDigit().bold())
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.1))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .disabled(engine.availableMonths.isEmpty)

            // 3. Day ComboBox
            Menu {
                ForEach(engine.daysInSelectedMonth) { day in
                    Button {
                        Task {
                            await engine.selectDay(day)
                            if driveService.config.isMultiCamMode { engine.stopPlayback() }
                        }
                    } label: {
                        HStack {
                            Text(day.name)
                            if engine.selectedDay?.id == day.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(engine.selectedDay?.shortDayLabel ?? "Ngày")
                        .font(.caption.monospacedDigit().bold())
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .background(Color(red: 0.06, green: 0.73, blue: 0.51).opacity(0.28))
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Color(red: 0.06, green: 0.73, blue: 0.51).opacity(0.65), lineWidth: 1)
                )
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .disabled(engine.daysInSelectedMonth.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func shortMonthTitle(_ ym: String) -> String {
        let parts = ym.split(separator: "-")
        if parts.count == 2 { return "T\(parts[1])/\(parts[0].suffix(2))" }
        return ym.isEmpty ? "Tháng" : ym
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

                // Clean overlay: ONLY timestamp & fullscreen button (no lightning icon / "Đệm" / filename)
                VStack {
                    HStack {
                        if let clip = engine.currentClip {
                            Text(clip.startClockLabel)
                                .font(.caption2.monospacedDigit().bold())
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.68))
                                .foregroundStyle(.white)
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

    // MARK: - Timeline & Hour/Minute Selector & Clips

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
                    // Hour + Minute quick jump row
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(index.availableHours, id: \.self) { h in
                                Button {
                                    Task { await engine.selectHour(h, autoPlayFirst: true) }
                                } label: {
                                    HStack {
                                        Text(String(format: "%02d giờ", h))
                                        if engine.selectedHour == h { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "clock.fill").foregroundStyle(.cyan).font(.caption)
                                Text(String(format: "%02d giờ", engine.selectedHour))
                                    .font(.caption.monospacedDigit().bold())
                                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.1))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                        }

                        Menu {
                            ForEach(0..<60, id: \.self) { m in
                                Button {
                                    let targetDayMinute = Double(engine.selectedHour * 60 + m)
                                    engine.scrubToDayMinute(targetDayMinute)
                                } label: {
                                    Text(String(format: "Phút %02d", m))
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(String(format: "Phút %02d", engine.currentClip?.startMinute ?? 0))
                                    .font(.caption.monospacedDigit().bold())
                                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.1))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                        }

                        Spacer()

                        let count = index.clipsByHour[engine.selectedHour]?.count ?? 0
                        Text("\(count) đoạn")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Clean time-only clips grid (no raw filename)
                    let hourClips = index.clipsByHour[engine.selectedHour] ?? []
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(hourClips) { clip in
                            let isActive = engine.currentClip?.id == clip.id
                            Button {
                                Task { await engine.playClip(clip, seekOffsetSeconds: 0, autoPlay: true) }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: isActive ? "play.fill" : "clock")
                                        .font(.caption2)
                                        .foregroundStyle(isActive ? Color.cyan : Color.secondary)
                                    Text(clip.shortBadgeLabel)
                                        .font(.caption.monospacedDigit().bold())
                                        .foregroundStyle(.white)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .padding(.horizontal, 6)
                                .background(isActive ? Color.cyan.opacity(0.24) : Color.white.opacity(0.06))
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
                Section("Chọn các camera muốn xem cùng lúc (không giới hạn số lượng)") {
                    ForEach(allCameras) { cam in
                        let checked = selectedIds.contains(cam.id)
                        Button {
                            if checked {
                                if selectedIds.count > 1 {
                                    selectedIds.removeAll { $0 == cam.id }
                                }
                            } else {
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
            .navigationTitle("Thêm / Chọn Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Chọn tất cả") {
                        selectedIds = allCameras.map(\.id)
                    }
                }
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
    @State private var showOverlay = false
    @State private var hideTask: Task<Void, Never>? = nil
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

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
            .offset(offset)
            .ignoresSafeArea()
            .gesture(
                MagnificationGesture()
                    .onChanged { val in
                        scale = max(1.0, min(4.5, lastScale * val))
                        if scale <= 1.02 { offset = .zero; lastOffset = .zero }
                    }
                    .onEnded { _ in
                        lastScale = scale
                        if scale <= 1.05 {
                            withAnimation(.spring()) {
                                scale = 1.0; lastScale = 1.0
                                offset = .zero; lastOffset = .zero
                            }
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { val in
                        guard scale > 1.05 else { return }
                        offset = CGSize(
                            width: lastOffset.width + val.translation.width,
                            height: lastOffset.height + val.translation.height
                        )
                    }
                    .onEnded { _ in
                        lastOffset = offset
                    }
            )
            .onTapGesture(count: 2) {
                if scale > 1.05 {
                    withAnimation(.spring()) {
                        scale = 1.0; lastScale = 1.0
                        offset = .zero; lastOffset = .zero
                    }
                }
            }
            .onTapGesture {
                revealOverlayTemporarily()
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
                        Button {
                            engine.toggleMute()
                            revealOverlayTemporarily()
                        } label: {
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
                        Button { engine.playPreviousClip(); revealOverlayTemporarily() } label: { Image(systemName: "backward.end.fill") }
                        Button { engine.skip(seconds: -15); revealOverlayTemporarily() } label: { Image(systemName: "gobackward.15") }
                        Button {
                            engine.togglePlayPause()
                            revealOverlayTemporarily()
                        } label: {
                            Image(systemName: engine.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.cyan)
                        }
                        Button { engine.skip(seconds: 15); revealOverlayTemporarily() } label: { Image(systemName: "goforward.15") }
                        Button { engine.playNextClip(); revealOverlayTemporarily() } label: { Image(systemName: "forward.end.fill") }
                    }
                    .font(.title3)
                    .foregroundStyle(.white)
                    .padding()
                    .background(Color.black.opacity(0.65))
                    .clipShape(Capsule())
                    .padding(.bottom, 24)
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showOverlay)
        .onDisappear {
            hideTask?.cancel()
        }
    }

    private func revealOverlayTemporarily() {
        withAnimation(.easeInOut(duration: 0.2)) { showOverlay = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { showOverlay = false }
            }
        }
    }
}
