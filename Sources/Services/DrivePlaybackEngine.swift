import AVFoundation
import Combine
import Foundation
import Photos
import SwiftUI

@MainActor
final class DrivePlaybackEngine: ObservableObject {
    @Published var cameraFolders: [DriveFileItem] = []
    @Published var selectedCamera: DriveFileItem? = nil
    @Published var dayFolders: [DriveFileItem] = []
    @Published var availableMonths: [String] = []
    @Published var selectedMonth: String = ""
    @Published var selectedDay: DriveFileItem? = nil
    @Published var dayIndex: DriveDayIndex? = nil
    @Published var selectedHour: Int = 0

    var daysInSelectedMonth: [DriveFileItem] {
        guard !selectedMonth.isEmpty else { return dayFolders }
        return dayFolders.filter { $0.yearMonthKey == selectedMonth }
    }

    @Published var currentClip: DriveClip? = nil
    @Published var currentTimeSeconds: Double = 0
    @Published var durationSeconds: Double = 60
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var isMuted: Bool = false
    @Published var playbackRate: Float = 1.0
    @Published var isPlayingFromCache: Bool = false
    @Published var nextClipReady: Bool = false
    @Published var usingVLC: Bool = false

    @Published var isLoadingFolders: Bool = false
    @Published var isIndexingDay: Bool = false
    @Published var errorMessage: String? = nil
    @Published var toastMessage: String? = nil

    let avPlayer = AVQueuePlayer()
    let vlcController = VLCPlaybackController()

    private var driveService: GoogleDriveService?
    private var timeObserverToken: Any?
    private var currentItemObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var bufferObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var preloadTask: Task<Void, Never>?
    private var backgroundIndexTask: Task<Void, Never>?
    private var queuedNextClip: DriveClip? = nil
    private var queuedNextItem: AVPlayerItem? = nil
    private var vlcCancellables = Set<AnyCancellable>()
    private var playGeneration: UInt64 = 0

    init() {
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        avPlayer.actionAtItemEnd = .advance
        setupAVObservers()
        setupVLCObservers()
    }

    func bind(service: GoogleDriveService) {
        self.driveService = service
    }

    // MARK: - Load Cameras / Days / Hours

    func loadCameras() async {
        guard let service = driveService else { return }
        backgroundIndexTask?.cancel()
        isLoadingFolders = true
        errorMessage = nil
        defer { isLoadingFolders = false }

        do {
            let folders = try await service.listCameraFolders()
            cameraFolders = folders
            // Restore last opened camera from saved config!
            let savedId = service.config.lastSelectedCameraId
            let savedName = service.config.lastSelectedCameraName
            if let cur = selectedCamera, let existing = folders.first(where: { $0.id == cur.id }) {
                await selectCamera(existing)
            } else if !savedId.isEmpty, let matchedById = folders.first(where: { $0.id == savedId }) {
                await selectCamera(matchedById)
            } else if !savedName.isEmpty, let matchedByName = folders.first(where: { $0.name.caseInsensitiveCompare(savedName) == .orderedSame }) {
                await selectCamera(matchedByName)
            } else if let first = folders.first {
                await selectCamera(first)
            }
            // Run background daily retention cleanup if configured
            Task { _ = await self.runRetentionCleanupIfNeeded(force: false) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectCamera(_ folder: DriveFileItem) async {
        guard let service = driveService else { return }
        backgroundIndexTask?.cancel()
        selectedCamera = folder
        service.config.lastSelectedCameraId = folder.id
        service.config.lastSelectedCameraName = folder.name
        dayFolders = []
        availableMonths = []
        selectedMonth = ""
        selectedDay = nil
        dayIndex = nil
        errorMessage = nil
        isLoadingFolders = true
        defer { isLoadingFolders = false }

        do {
            let days = try await service.listDayFolders(cameraFolderId: folder.id)
            dayFolders = days
            var seen = Set<String>()
            var months: [String] = []
            for d in days {
                let ym = d.yearMonthKey
                if !seen.contains(ym) {
                    seen.insert(ym)
                    months.append(ym)
                }
            }
            availableMonths = months
            if let firstMonth = months.first {
                selectedMonth = firstMonth
                if let latestInMonth = days.first(where: { $0.yearMonthKey == firstMonth }) {
                    await selectDay(latestInMonth)
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectMonth(_ month: String) async {
        selectedMonth = month
        if let firstDay = daysInSelectedMonth.first {
            await selectDay(firstDay)
        }
    }

    func runRetentionCleanupIfNeeded(force: Bool = false) async -> Int {
        guard let service = driveService else { return 0 }
        let days = service.config.retentionDays
        guard days > 0 else { return 0 }
        guard service.config.authMode != .apiKey else { return 0 }
        let now = Date().timeIntervalSince1970
        if !force && (now - service.config.lastRetentionCleanupEpoch) < 86400 {
            return 0
        }
        do {
            let count = try await service.cleanupOldDayFolders(olderThanDays: days)
            service.config.lastRetentionCleanupEpoch = now
            if count > 0 {
                showToast("Đã dọn \(count) thư mục ngày quá \(days) ngày vào Thùng rác Drive.")
            }
            return count
        } catch {
            if force {
                showToast("Lỗi dọn video cũ: \(error.localizedDescription)")
            }
            return 0
        }
    }

    func selectDay(_ day: DriveFileItem, forceRefresh: Bool = false) async {
        guard let service = driveService, let cam = selectedCamera else { return }
        backgroundIndexTask?.cancel()
        selectedDay = day
        isIndexingDay = true
        errorMessage = nil

        do {
            let initial = try await service.indexDayInitial(
                cameraId: cam.id,
                cameraName: cam.friendlyCameraName,
                dayFolder: day,
                forceRefresh: forceRefresh
            )
            dayIndex = initial
            isIndexingDay = false

            if let lastHour = initial.availableHours.last {
                selectedHour = lastHour
                if let lastClip = initial.clipsByHour[lastHour]?.last {
                    await playClip(lastClip, seekOffsetSeconds: 0, autoPlay: true)
                }
            } else {
                stopPlayback()
                currentClip = nil
            }

            startBackgroundIndexing(camera: cam, day: day, initial: initial, service: service)
        } catch {
            isIndexingDay = false
            errorMessage = error.localizedDescription
        }
    }

    func selectHour(_ hour: Int, autoPlayFirst: Bool = true) async {
        guard let service = driveService, let cam = selectedCamera, let day = selectedDay, var index = dayIndex else { return }
        selectedHour = hour

        if !index.indexedHours.contains(hour), let folder = index.allHourFolders[hour] {
            isIndexingDay = true
            defer { isIndexingDay = false }
            if let clips = try? await service.fetchClipsForHour(
                cameraName: cam.friendlyCameraName,
                dayName: day.name,
                hour: hour,
                hourFolder: folder
            ) {
                index.merge(hour: hour, clips: clips)
                dayIndex = index
                service.updateCachedDayIndex(cameraId: cam.id, dayFolderId: day.id, index: index)
            }
        }

        if autoPlayFirst, let first = dayIndex?.clipsByHour[hour]?.first {
            await playClip(first, seekOffsetSeconds: 0, autoPlay: true)
        }
    }

    private func startBackgroundIndexing(camera: DriveFileItem, day: DriveFileItem, initial: DriveDayIndex, service: GoogleDriveService) {
        let missing = initial.allHourFolders.keys.sorted(by: >).filter { !initial.indexedHours.contains($0) }
        guard !missing.isEmpty else { return }

        backgroundIndexTask = Task {
            for hour in missing {
                if Task.isCancelled { return }
                guard let folder = initial.allHourFolders[hour] else { continue }
                if let clips = try? await service.fetchClipsForHour(
                    cameraName: camera.friendlyCameraName,
                    dayName: day.name,
                    hour: hour,
                    hourFolder: folder
                ) {
                    if Task.isCancelled { return }
                    if var cur = self.dayIndex, cur.dayFolder.id == day.id {
                        cur.merge(hour: hour, clips: clips)
                        self.dayIndex = cur
                        service.updateCachedDayIndex(cameraId: camera.id, dayFolderId: day.id, index: cur)
                    }
                }
            }
        }
    }

    // MARK: - Smooth Hybrid Playback

    func playClip(_ clip: DriveClip, seekOffsetSeconds: Double = 0, autoPlay: Bool = true) async {
        guard let service = driveService else { return }
        playGeneration &+= 1
        let gen = playGeneration
        preloadTask?.cancel()
        queuedNextClip = nil
        queuedNextItem = nil

        currentClip = clip
        selectedHour = clip.hour
        durationSeconds = max(1, clip.durationSecondsEstimate)
        currentTimeSeconds = max(0, seekOffsetSeconds)
        isBuffering = true
        nextClipReady = false
        errorMessage = nil

        let mode = service.config.playerMode

        do {
            let localURL: URL
            if let cached = await DriveClipCache.shared.localFileURL(for: clip.id) {
                guard gen == playGeneration else { return }
                localURL = cached
                isPlayingFromCache = true
            } else {
                // Download via URLSession first so Google Drive OAuth 302 redirects never fail in AVPlayer/VLC
                let (remoteURL, headers) = try await service.mediaRequest(for: clip)
                guard gen == playGeneration else { return }
                if let downloaded = await DriveClipCache.shared.preload(
                    clipId: clip.id,
                    remoteURL: remoteURL,
                    headers: headers,
                    maxCacheMB: service.config.maxCacheMB
                ) {
                    guard gen == playGeneration else { return }
                    localURL = downloaded
                    isPlayingFromCache = true
                } else {
                    guard gen == playGeneration else { return }
                    isPlayingFromCache = false
                    let useVLC = (mode == .vlc)
                    startPlayer(url: remoteURL, headers: headers, useVLC: useVLC, seekSeconds: seekOffsetSeconds, autoPlay: autoPlay)
                    if service.config.preloadNextClips {
                        startPreloadingUpcoming(after: clip, service: service, generation: gen)
                    }
                    return
                }
            }

            let useVLC = (mode == .vlc) || (mode == .auto && Self.mp4HasHev1WithoutHvc1(at: localURL))
            startPlayer(url: localURL, headers: [:], useVLC: useVLC, seekSeconds: seekOffsetSeconds, autoPlay: autoPlay)

            if service.config.preloadNextClips {
                startPreloadingUpcoming(after: clip, service: service, generation: gen)
            }
        } catch {
            guard gen == playGeneration else { return }
            isBuffering = false
            errorMessage = error.localizedDescription
        }
    }

    private func startPlayer(url: URL, headers: [String: String], useVLC: Bool, seekSeconds: Double, autoPlay: Bool) {
        usingVLC = useVLC
        if useVLC {
            avPlayer.pause()
            avPlayer.removeAllItems()
            vlcController.isMuted = isMuted
            vlcController.play(url: url, headers: headers, seekSeconds: seekSeconds, rate: playbackRate, autoPlay: autoPlay)
            isPlaying = autoPlay
        } else {
            vlcController.stop()
            let item = makeAVItem(url: url, headers: headers)
            avPlayer.removeAllItems()
            avPlayer.insert(item, after: nil)
            observeAVItem(item)
            avPlayer.isMuted = isMuted
            if seekSeconds > 0.5 {
                avPlayer.seek(to: CMTime(seconds: seekSeconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            if autoPlay {
                avPlayer.playImmediately(atRate: playbackRate)
                isPlaying = true
            } else {
                avPlayer.pause()
                isPlaying = false
            }
        }
    }

    private func makeAVItem(url: URL, headers: [String: String]) -> AVPlayerItem {
        let asset = headers.isEmpty
            ? AVURLAsset(url: url)
            : AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 15
        return item
    }

    private func startPreloadingUpcoming(after clip: DriveClip, service: GoogleDriveService, generation: UInt64) {
        let next1 = nextClip(after: clip)
        let next2 = next1.flatMap { nextClip(after: $0) }
        guard next1 != nil || next2 != nil else { return }

        let maxCache = service.config.maxCacheMB
        let mode = service.config.playerMode

        preloadTask = Task {
            if let first = next1 {
                let localURL: URL?
                if let cached = await DriveClipCache.shared.localFileURL(for: first.id) {
                    localURL = cached
                } else if let (remoteURL, headers) = try? await service.mediaRequest(for: first) {
                    if Task.isCancelled { return }
                    localURL = await DriveClipCache.shared.preload(clipId: first.id, remoteURL: remoteURL, headers: headers, maxCacheMB: maxCache)
                } else {
                    localURL = nil
                }

                if Task.isCancelled { return }
                if let localURL {
                    let isHev1 = Self.mp4HasHev1WithoutHvc1(at: localURL)
                    await MainActor.run {
                        guard self.playGeneration == generation else { return }
                        self.nextClipReady = true
                        // Queue directly into AVQueuePlayer for 0ms gapless transition when compatible
                        if !self.usingVLC && mode != .vlc && !isHev1,
                           let currentItem = self.avPlayer.currentItem,
                           self.queuedNextClip?.id != first.id {
                            let nextItem = self.makeAVItem(url: localURL, headers: [:])
                            self.queuedNextClip = first
                            self.queuedNextItem = nextItem
                            if self.avPlayer.canInsert(nextItem, after: currentItem) {
                                self.avPlayer.insert(nextItem, after: currentItem)
                            }
                        }
                    }
                }
            }

            if let second = next2, !Task.isCancelled {
                if !(await DriveClipCache.shared.isCached(second.id)),
                   let (remoteURL, headers) = try? await service.mediaRequest(for: second) {
                    _ = await DriveClipCache.shared.preload(clipId: second.id, remoteURL: remoteURL, headers: headers, maxCacheMB: maxCache)
                }
            }
        }
    }

    // MARK: - Controls

    func stopPlayback() {
        playGeneration &+= 1
        preloadTask?.cancel()
        queuedNextClip = nil
        queuedNextItem = nil
        avPlayer.pause()
        avPlayer.removeAllItems()
        vlcController.stop()
        isPlaying = false
        isBuffering = false
    }

    func togglePlayPause() {
        if usingVLC {
            vlcController.togglePlayPause()
        } else {
            if isPlaying {
                avPlayer.pause()
                isPlaying = false
            } else {
                avPlayer.playImmediately(atRate: playbackRate)
                isPlaying = true
            }
        }
    }

    func toggleMute() {
        isMuted.toggle()
        avPlayer.isMuted = isMuted
        vlcController.isMuted = isMuted
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if usingVLC {
            vlcController.setRate(rate)
        } else if isPlaying {
            avPlayer.rate = rate
        }
    }

    func skip(seconds delta: Double) {
        let target = currentTimeSeconds + delta
        if target < 0, let cur = currentClip, let prev = previousClip(before: cur) {
            Task { await playClip(prev, seekOffsetSeconds: max(0, prev.durationSecondsEstimate + target), autoPlay: true) }
        } else if target > durationSeconds, let cur = currentClip, let next = nextClip(after: cur) {
            Task { await playClip(next, seekOffsetSeconds: max(0, target - durationSeconds), autoPlay: true) }
        } else {
            seekCurrentClip(to: target)
        }
    }

    func seekCurrentClip(to seconds: Double) {
        let clamped = max(0, min(durationSeconds, seconds))
        currentTimeSeconds = clamped
        if usingVLC {
            vlcController.seek(toSeconds: clamped)
        } else {
            avPlayer.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func scrubToDayMinute(_ minuteOfDay: Double) {
        let targetSecond = minuteOfDay * 60.0
        guard let index = dayIndex else { return }

        let targetHour = max(0, min(23, Int(minuteOfDay / 60.0)))
        if !index.indexedHours.contains(targetHour), index.allHourFolders[targetHour] != nil {
            Task {
                await selectHour(targetHour, autoPlayFirst: false)
                self.scrubToDayMinute(minuteOfDay)
            }
            return
        }

        let all = index.allClips
        guard !all.isEmpty else { return }

        if let clip = all.first(where: { targetSecond >= $0.dayStartSecond && targetSecond <= $0.dayEndSecond }) {
            let offset = max(0, targetSecond - clip.dayStartSecond)
            if currentClip?.id == clip.id {
                seekCurrentClip(to: offset)
            } else {
                Task { await playClip(clip, seekOffsetSeconds: offset, autoPlay: true) }
            }
            return
        }

        if let nearest = all.min(by: { abs($0.dayStartSecond - targetSecond) < abs($1.dayStartSecond - targetSecond) }) {
            Task { await playClip(nearest, seekOffsetSeconds: 0, autoPlay: true) }
        }
    }

    func playNextClip() {
        guard let cur = currentClip, let next = nextClip(after: cur) else { return }
        Task { await playClip(next, seekOffsetSeconds: 0, autoPlay: true) }
    }

    func playPreviousClip() {
        guard let cur = currentClip, let prev = previousClip(before: cur) else { return }
        Task { await playClip(prev, seekOffsetSeconds: 0, autoPlay: true) }
    }

    func nextClip(after clip: DriveClip) -> DriveClip? {
        guard let all = dayIndex?.allClips, let idx = all.firstIndex(of: clip), idx + 1 < all.count else { return nil }
        return all[idx + 1]
    }

    func previousClip(before clip: DriveClip) -> DriveClip? {
        guard let all = dayIndex?.allClips, let idx = all.firstIndex(of: clip), idx > 0 else { return nil }
        return all[idx - 1]
    }

    var currentDayMinute: Double {
        guard let clip = currentClip else { return Double(selectedHour * 60) }
        return min(1440.0, (clip.dayStartSecond + currentTimeSeconds) / 60.0)
    }

    // MARK: - Save to Photos

    func saveCurrentClipToPhotos() async {
        guard let clip = currentClip, let service = driveService else { return }
        showToast("Đang tải clip để lưu vào Ảnh...")
        do {
            let localURL: URL
            if let existing = await DriveClipCache.shared.localFileURL(for: clip.id) {
                localURL = existing
            } else {
                let (remoteURL, headers) = try await service.mediaRequest(for: clip)
                guard let downloaded = await DriveClipCache.shared.preload(
                    clipId: clip.id,
                    remoteURL: remoteURL,
                    headers: headers,
                    maxCacheMB: service.config.maxCacheMB
                ) else {
                    showToast("Không thể tải tệp video.")
                    return
                }
                localURL = downloaded
            }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: localURL)
            }
            showToast("Đã lưu \(clip.fileName) vào thư viện Ảnh!")
        } catch {
            showToast("Lỗi lưu Ảnh: \(error.localizedDescription)")
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if self.toastMessage == message { self.toastMessage = nil }
        }
    }

    // MARK: - Observers

    private func setupAVObservers() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.usingVLC else { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite && sec >= 0 { self.currentTimeSeconds = sec }
                if let dur = self.avPlayer.currentItem?.duration {
                    let d = CMTimeGetSeconds(dur)
                    if d.isFinite && d > 0 { self.durationSeconds = d }
                }
            }
        }

        currentItemObservation = avPlayer.observe(\.currentItem, options: [.new]) { [weak self] _, change in
            Task { @MainActor [weak self] in
                guard let self, !self.usingVLC else { return }
                guard let newItem = change.newValue ?? nil else { return }
                if let nextItem = self.queuedNextItem, newItem === nextItem, let nextClip = self.queuedNextClip {
                    self.queuedNextItem = nil
                    self.queuedNextClip = nil
                    self.currentClip = nextClip
                    self.selectedHour = nextClip.hour
                    self.currentTimeSeconds = 0
                    self.durationSeconds = max(1, nextClip.durationSecondsEstimate)
                    self.isPlayingFromCache = true
                    self.nextClipReady = false
                    self.observeAVItem(newItem)
                    if self.isPlaying { self.avPlayer.rate = self.playbackRate }
                    if let service = self.driveService, service.config.preloadNextClips {
                        self.startPreloadingUpcoming(after: nextClip, service: service, generation: self.playGeneration)
                    }
                }
            }
        }
    }

    private func observeAVItem(_ item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObservation?.invalidate()
        bufferObservation?.invalidate()

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.usingVLC else { return }
                switch playerItem.status {
                case .readyToPlay:
                    self.isBuffering = false
                    let dur = CMTimeGetSeconds(playerItem.duration)
                    if dur.isFinite && dur > 0 { self.durationSeconds = dur }
                    // Auto-switch to VLC if iOS AVPlayer cannot render hev1 video (0x0 black screen)
                    let size = playerItem.presentationSize
                    if size.width <= 1 || size.height <= 1, let clip = self.currentClip {
                        self.showToast("Video cũ (hev1) — tự chuyển sang VLC...")
                        await self.fallbackToVLC(clip: clip, seekOffset: self.currentTimeSeconds)
                    }
                case .failed:
                    self.isBuffering = false
                    if let clip = self.currentClip {
                        self.showToast("Tự chuyển sang VLC để phát video này...")
                        await self.fallbackToVLC(clip: clip, seekOffset: self.currentTimeSeconds)
                    }
                default:
                    break
                }
            }
        }

        bufferObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] playerItem, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.usingVLC else { return }
                self.isBuffering = !playerItem.isPlaybackLikelyToKeepUp
            }
        }

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.usingVLC else { return }
                if self.queuedNextItem != nil { return }
                if let cur = self.currentClip, let next = self.nextClip(after: cur) {
                    await self.playClip(next, seekOffsetSeconds: 0, autoPlay: true)
                } else {
                    self.isPlaying = false
                }
            }
        }
    }

    private func fallbackToVLC(clip: DriveClip, seekOffset: Double) async {
        guard let service = driveService else { return }
        if let local = await DriveClipCache.shared.localFileURL(for: clip.id) {
            startPlayer(url: local, headers: [:], useVLC: true, seekSeconds: seekOffset, autoPlay: true)
        } else if let (remote, headers) = try? await service.mediaRequest(for: clip) {
            startPlayer(url: remote, headers: headers, useVLC: true, seekSeconds: seekOffset, autoPlay: true)
        }
    }

    private func setupVLCObservers() {
        vlcController.onEnded = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.usingVLC else { return }
                if let cur = self.currentClip, let next = self.nextClip(after: cur) {
                    await self.playClip(next, seekOffsetSeconds: 0, autoPlay: true)
                } else {
                    self.isPlaying = false
                }
            }
        }
        vlcController.$currentTimeSeconds.receive(on: RunLoop.main).sink { [weak self] sec in
            guard let self, self.usingVLC else { return }
            self.currentTimeSeconds = sec
        }.store(in: &vlcCancellables)

        vlcController.$durationSeconds.receive(on: RunLoop.main).sink { [weak self] dur in
            guard let self, self.usingVLC, dur > 0 else { return }
            self.durationSeconds = dur
        }.store(in: &vlcCancellables)

        vlcController.$isPlaying.receive(on: RunLoop.main).sink { [weak self] playing in
            guard let self, self.usingVLC else { return }
            self.isPlaying = playing
        }.store(in: &vlcCancellables)

        vlcController.$isBuffering.receive(on: RunLoop.main).sink { [weak self] buf in
            guard let self, self.usingVLC else { return }
            self.isBuffering = buf
        }.store(in: &vlcCancellables)
    }

    private static func mp4HasHev1WithoutHvc1(at url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard fileSize > 0 else { return false }
        let hev1 = Data("hev1".utf8)
        let hvc1 = Data("hvc1".utf8)
        let head = (try? fh.read(upToCount: min(65536, fileSize))) ?? Data()
        if head.range(of: hvc1) != nil { return false }
        if head.range(of: hev1) != nil { return true }
        if fileSize > 65536 {
            try? fh.seek(toOffset: UInt64(max(0, fileSize - 262144)))
            let tail = (try? fh.readToEnd()) ?? Data()
            if tail.range(of: hvc1) != nil { return false }
            if tail.range(of: hev1) != nil { return true }
        }
        return false
    }
}
