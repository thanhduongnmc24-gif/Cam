import SwiftUI
import WebKit

struct NECCameraPanelItem: Identifiable, Hashable {
    let id: String
    let name: String
    let path: String

    func url(baseURL: String, mobile: Bool = true) -> URL? {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if !base.lowercased().hasPrefix("http://") && !base.lowercased().hasPrefix("https://") {
            base = "https://" + base
        }
        let sep = path.contains("?") ? "&" : "?"
        let full = "\(base)\(path)\(sep)mobile=\(mobile ? "1" : "0")&v=6.11.25"
        return URL(string: full)
    }

    static let defaultList: [NECCameraPanelItem] = [
        NECCameraPanelItem(id: "imou", name: "Cam Imou", path: "/panel/imou"),
        NECCameraPanelItem(id: "imou-san", name: "Imou Sân", path: "/panel/imou-san"),
        NECCameraPanelItem(id: "chuong-bo", name: "Chuồng Bò", path: "/panel/chuong-bo"),
        NECCameraPanelItem(id: "nec-truoc", name: "Nec Trước", path: "/panel/nec-truoc"),
        NECCameraPanelItem(id: "san-1", name: "Sân Sau 1 (Trên)", path: "/panel/san-sau?crop=top"),
        NECCameraPanelItem(id: "san-2", name: "Sân Sau 2 (Giữa)", path: "/panel/san-sau?crop=middle"),
        NECCameraPanelItem(id: "san-3", name: "Sân Sau 3 (Dưới)", path: "/panel/san-sau?crop=bottom"),
        NECCameraPanelItem(id: "dahua-bep", name: "Dahua Bếp", path: "/panel/dahua-bep"),
        NECCameraPanelItem(id: "dahua-he", name: "Dahua Hè", path: "/panel/dahua-he")
    ]
}

struct LiveView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    @EnvironmentObject var haService: HALiveService
    @Environment(\.scenePhase) private var scenePhase

    var isTabActive: Bool = true
    let onOpenSettings: () -> Void

    @State private var ecoMode: Bool = true
    @State private var swapMode: Bool = false
    @State private var firstSwapIndex: Int? = nil
    @State private var fullscreenCam: NECCameraPanelItem? = nil
    @State private var reloadNonce: Int = 0
    @State private var isViewActive: Bool = true
    @State private var wasInBackground: Bool = false

    @State private var activeGridCamId: String? = nil
    @State private var activeControlsCamId: String? = nil
    @State private var hideControlsTask: Task<Void, Never>? = nil

    private let controlsAutoHideNanoseconds: UInt64 = 2_000_000_000

    /// Chỉ cho phép WebView lưới chạy khi đang ở tab Trực tiếp, app đang active và KHÔNG mở toàn màn hình.
    private var shouldStreamGrid: Bool {
        isTabActive && isViewActive && scenePhase == .active && fullscreenCam == nil
    }

    private var necBaseURL: String {
        let raw = driveService.config.necCameraBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "https://camera.ha-duongnt.io.vn" : raw
    }

    /// Returns the 9 NEC mobile camera slots in the user's saved swap order.
    private var orderedCameras: [NECCameraPanelItem] {
        let defaults = NECCameraPanelItem.defaultList
        let saved = driveService.config.necCamOrder
        guard !saved.isEmpty else { return defaults }
        let map = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0) })
        var result: [NECCameraPanelItem] = saved.compactMap { map[$0] }
        for item in defaults where !result.contains(where: { $0.id == item.id }) {
            result.append(item)
        }
        return result
    }

    private var activeLiveCount: Int {
        guard shouldStreamGrid else { return 0 }
        if !ecoMode { return orderedCameras.count }
        let featuredCount = min(2, orderedCameras.count)
        let extra = (activeGridCamId != nil) ? 1 : 0
        return featuredCount + extra
    }

    var body: some View {
        NavigationStack {
            ZStack {
                // Exact NEC Mobile neon dark-blue-purple background
                necBackground.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 8) {
                        // Top NEC action bar (Status + 2+1 / Tất cả 9 toggle + Reset)
                        necTopBar

                        if swapMode {
                            Text(
                                firstSwapIndex == nil
                                    ? "Chạm vào camera thứ 1 cần đổi vị trí"
                                    : "Đang chọn: \(orderedCameras[firstSwapIndex!].name) — chạm camera thứ 2 để hoán đổi"
                            )
                            .font(.caption.bold())
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity)
                            .background(Color.cyan.opacity(0.14))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.cyan.opacity(0.45), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .padding(.horizontal, 6)
                        }

                        // Slot 0 & Slot 1: 2 Large Full-Width Top Cameras (exact NEC Mobile cam_slot_mobile_top)
                        ForEach(Array(orderedCameras.prefix(2).enumerated()), id: \.element.id) { idx, cam in
                            necCameraCard(cam: cam, index: idx, isFeatured: true)
                        }

                        // Slot 2..8: 2-Column Grid (exact NEC Mobile cam_slot_mobile_grid)
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 4),
                                GridItem(.flexible(), spacing: 4)
                            ],
                            spacing: 4
                        ) {
                            ForEach(Array(orderedCameras.dropFirst(2).enumerated()), id: \.element.id) { offset, cam in
                                necCameraCard(cam: cam, index: offset + 2, isFeatured: false)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
            }
            .navigationTitle("Camera NEC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            swapMode.toggle()
                            firstSwapIndex = nil
                        }
                        if swapMode {
                            hideControlsNow()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left.arrow.right")
                            Text(swapMode ? "Xong" : "Đổi vị trí")
                        }
                        .font(.caption.bold())
                        .foregroundStyle(swapMode ? Color.yellow : Color.cyan)
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        hideControlsNow()
                        reloadNonce &+= 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.cyan)
                    }
                }
            }
            .fullScreenCover(item: $fullscreenCam) { cam in
                NECFullscreenCameraView(
                    cam: cam,
                    baseURL: necBaseURL,
                    reloadNonce: reloadNonce,
                    autoHideNanoseconds: controlsAutoHideNanoseconds,
                    onDismiss: {
                        fullscreenCam = nil
                    }
                )
            }
            .onAppear {
                isViewActive = true
            }
            .onDisappear {
                isViewActive = false
                hideControlsNow()
            }
            .onChange(of: isTabActive) { active in
                if !active {
                    hideControlsNow()
                }
            }
            .onChange(of: scenePhase) { phase in
                isViewActive = (phase == .active)
                switch phase {
                case .background:
                    wasInBackground = true
                    hideControlsNow()
                case .active:
                    hideControlsNow()
                    if wasInBackground {
                        wasInBackground = false
                        reloadNonce &+= 1
                    }
                default:
                    hideControlsNow()
                }
            }
        }
    }

    // MARK: - Auto-Hide Controls Helpers

    private func showControls(for camId: String) {
        hideControlsTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            activeControlsCamId = camId
        }
        scheduleHideControls(for: camId)
    }

    private func scheduleHideControls(for camId: String) {
        hideControlsTask?.cancel()
        let delay = controlsAutoHideNanoseconds
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if activeControlsCamId == camId {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        activeControlsCamId = nil
                    }
                }
            }
        }
    }

    private func hideControlsNow() {
        hideControlsTask?.cancel()
        hideControlsTask = nil
        if activeControlsCamId != nil {
            withAnimation(.easeInOut(duration: 0.18)) {
                activeControlsCamId = nil
            }
        }
    }

    // MARK: - NEC Neon Gradient Background

    private var necBackground: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.012, green: 0.067, blue: 0.176), // #03112d
                    Color(red: 0.067, green: 0.075, blue: 0.247), // #11133f
                    Color(red: 0.259, green: 0.075, blue: 0.267)  // #421344
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color.blue.opacity(0.28), Color.clear],
                center: UnitPoint(x: 0.15, y: 0.22),
                startRadius: 10,
                endRadius: 240
            )
            RadialGradient(
                colors: [Color.pink.opacity(0.22), Color.clear],
                center: UnitPoint(x: 0.86, y: 0.20),
                startRadius: 10,
                endRadius: 240
            )
            RadialGradient(
                colors: [Color.purple.opacity(0.24), Color.clear],
                center: UnitPoint(x: 0.57, y: 0.78),
                startRadius: 10,
                endRadius: 260
            )
        }
    }

    // MARK: - Top NEC Pill Bar

    private var necTopBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
                Text(ecoMode ? "Trực tiếp (\(activeLiveCount)/\(orderedCameras.count) cam)" : "Trực tiếp (\(orderedCameras.count) cam)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.0, green: 0.45, blue: 0.71).opacity(0.85),
                        Color(red: 0.11, green: 0.25, blue: 0.57).opacity(0.85)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                Capsule().stroke(Color.cyan.opacity(0.45), lineWidth: 1)
            )
            .clipShape(Capsule())

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    ecoMode.toggle()
                    if !ecoMode {
                        activeGridCamId = nil
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: ecoMode ? "snowflake" : "square.grid.3x3.fill")
                    Text(ecoMode ? "Mát máy" : "Tất cả 9")
                }
                .font(.caption2.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(ecoMode ? Color.cyan.opacity(0.22) : Color.orange.opacity(0.22))
                .foregroundStyle(ecoMode ? Color.cyan : Color.orange)
                .overlay(
                    Capsule().stroke(ecoMode ? Color.cyan.opacity(0.55) : Color.orange.opacity(0.55), lineWidth: 1)
                )
                .clipShape(Capsule())
            }

            if !driveService.config.necCamOrder.isEmpty {
                Button {
                    driveService.config.necCamOrder = []
                } label: {
                    Text("Mặc định")
                        .font(.caption2.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.1))
                        .foregroundStyle(.white.opacity(0.85))
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 6)
    }

    // MARK: - Single NEC Camera Slot Card

    private func isCameraStreamEnabled(cam: NECCameraPanelItem, isFeatured: Bool) -> Bool {
        guard shouldStreamGrid else { return false }
        if !ecoMode { return true }
        return isFeatured || activeGridCamId == cam.id
    }

    @ViewBuilder
    private func necCameraCard(cam: NECCameraPanelItem, index: Int, isFeatured: Bool) -> some View {
        let isSwapSelected = (firstSwapIndex == index)
        let isControlsVisible = (!swapMode && activeControlsCamId == cam.id)
        let streamEnabled = isCameraStreamEnabled(cam: cam, isFeatured: isFeatured)

        ZStack(alignment: .topTrailing) {
            if streamEnabled, let url = cam.url(baseURL: necBaseURL, mobile: true) {
                NECPanelWebView(
                    url: url,
                    reloadNonce: reloadNonce,
                    controlsVisible: isControlsVisible,
                    isGridTile: true,
                    onControlInteraction: {
                        if activeControlsCamId == cam.id {
                            scheduleHideControls(for: cam.id)
                        }
                    }
                )
                .allowsHitTesting(!swapMode && isControlsVisible)
            } else {
                // Standby card when Mát máy mode is active (zero WebView CPU/GPU/thermal load on launch)
                ZStack {
                    Color(red: 0.04, green: 0.08, blue: 0.16)

                    VStack(spacing: 6) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.cyan.opacity(0.88))
                        Text("Chạm để xem")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                    }

                    VStack {
                        HStack {
                            Text(cam.name)
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Capsule())
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(6)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if shouldStreamGrid && !swapMode {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            activeGridCamId = cam.id
                        }
                    }
                }
            }

            // Transparent tap catcher when controls are hidden on active stream:
            // tapping reveals all controls (speaker, expand, close) for 2 seconds without blocking ScrollView scrolling.
            if streamEnabled && !swapMode && !isControlsVisible {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showControls(for: cam.id)
                    }
            }

            // Top-right action button on standby card (jump directly to fullscreen)
            if !streamEnabled && shouldStreamGrid && !swapMode {
                Button {
                    fullscreenCam = cam
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Circle())
                }
                .padding(6)
            }

            // Expand to fullscreen (and standby toggle for grid tiles in Eco Mode)
            if streamEnabled && isControlsVisible {
                HStack(spacing: 6) {
                    if ecoMode && !isFeatured {
                        Button {
                            hideControlsNow()
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if activeGridCamId == cam.id {
                                    activeGridCamId = nil
                                }
                            }
                        } label: {
                            Image(systemName: "snowflake")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.cyan)
                                .padding(5)
                                .background(Color.black.opacity(0.62))
                                .clipShape(Circle())
                        }
                    }

                    Button {
                        hideControlsNow()
                        fullscreenCam = cam
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: isFeatured ? 11 : 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(isFeatured ? 7 : 5)
                            .background(Color.black.opacity(0.55))
                            .clipShape(Circle())
                    }
                }
                .padding(.top, 6)
                .padding(.trailing, 38)
                .transition(.opacity)
            }

            // Swap overlay when "Đổi vị trí" is active
            if swapMode {
                Button {
                    handleSwapTap(index: index)
                } label: {
                    ZStack {
                        Color.black.opacity(isSwapSelected ? 0.52 : 0.32)
                        VStack(spacing: 4) {
                            Image(systemName: isSwapSelected ? "checkmark.circle.fill" : "arrow.left.arrow.right.circle.fill")
                                .font(isFeatured ? .title : .title3)
                                .foregroundStyle(isSwapSelected ? Color.yellow : Color.cyan)
                            Text("#\(index + 1) \(cam.name)")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: isFeatured ? 14 : 11))
        .overlay(
            RoundedRectangle(cornerRadius: isFeatured ? 14 : 11)
                .stroke(
                    isSwapSelected
                        ? Color.yellow
                        : Color(red: 0.40, green: 0.92, blue: 1.0).opacity(isFeatured ? 0.45 : 0.30),
                    lineWidth: isSwapSelected ? 2.5 : 1
                )
        )
    }

    private func handleSwapTap(index: Int) {
        if let first = firstSwapIndex {
            if first != index {
                var order = orderedCameras.map(\.id)
                order.swapAt(first, index)
                driveService.config.necCamOrder = order
            }
            firstSwapIndex = nil
        } else {
            firstSwapIndex = index
        }
    }
}

// MARK: - Fullscreen Camera Modal (tap to show controls, auto-hide after 2s)

private struct NECFullscreenCameraView: View {
    let cam: NECCameraPanelItem
    let baseURL: String
    let reloadNonce: Int
    let autoHideNanoseconds: UInt64
    let onDismiss: () -> Void

    @State private var controlsVisible: Bool = false
    @State private var hideTask: Task<Void, Never>? = nil

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            if let url = cam.url(baseURL: baseURL, mobile: true) {
                NECPanelWebView(
                    url: url,
                    reloadNonce: reloadNonce,
                    controlsVisible: controlsVisible,
                    isGridTile: false,
                    onControlInteraction: {
                        if controlsVisible {
                            scheduleHide()
                        }
                    }
                )
                .allowsHitTesting(controlsVisible)
                .ignoresSafeArea()
            }

            if !controlsVisible {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture {
                        showControls()
                    }
            }

            if controlsVisible {
                Button {
                    hideTask?.cancel()
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.headline.bold())
                        .foregroundStyle(.white)
                        .padding(11)
                        .background(Color.black.opacity(0.72))
                        .clipShape(Circle())
                }
                .padding()
                .transition(.opacity)
            }
        }
        .onAppear {
            showControls()
        }
        .onDisappear {
            hideTask?.cancel()
            hideTask = nil
        }
    }

    private func showControls() {
        hideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            controlsVisible = true
        }
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        let delay = autoHideNanoseconds
        hideTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) {
                    controlsVisible = false
                }
            }
        }
    }
}

// MARK: - Weak WKScriptMessageHandler Proxy (avoids retain cycles)

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - Inline WKWebView matching NEC Dashboard iframe (muted by default, GPU-optimized without scroll-pausing or load delay)

private struct NECPanelWebView: UIViewRepresentable {
    private static let sharedProcessPool = WKProcessPool()
    private static let controlTouchHandlerName = "necControlTouch"

    /// Injects initial mute enforcement, control-only hiding (preserving camera name labels),
    /// and GPU/CPU thermal optimizations (disabling CSS blur/glow/animations in grid mode).
    private static func panelScriptSource(initialVisible: Bool, isGridTile: Bool) -> String {
        let initialVisibleJS = initialVisible ? "true" : "false"
        let isGridTileJS = isGridTile ? "true" : "false"
        return """
        (function() {
          const STYLE_ID = 'nec-app-controls-style';
          const HIDDEN_CLASS = 'nec-app-controls-hidden';
          const IS_GRID_TILE = \(isGridTileJS);
          const SKIP_TAGS = new Set(['HTML', 'BODY', 'HEAD', 'SCRIPT', 'STYLE', 'LINK', 'META', 'VIDEO', 'AUDIO', 'CANVAS', 'IFRAME', 'SOURCE', 'TRACK']);
          const CTRL_KEYWORD_RE = /(btn|button|mute|unmute|audio|sound|speaker|volume|close|stop|power|ctrl|control|toggle|action|fullscreen|expand|reload)/i;
          const LABEL_KEYWORD_RE = /(name|title|label|badge|caption|status|live|clock|time|header|cam-name|cam_name|cam-title)/i;

          window.__necControlsVisible = \(initialVisibleJS);

          function ensureStyle() {
            const root = document.documentElement;
            if (!root) return;
            if (!document.getElementById(STYLE_ID)) {
              const st = document.createElement('style');
              st.id = STYLE_ID;
              let css =
                'html.' + HIDDEN_CLASS + ' button,' +
                'html.' + HIDDEN_CLASS + ' [role="button"],' +
                'html.' + HIDDEN_CLASS + ' [data-nec-ctrl="1"] {' +
                '  opacity: 0 !important;' +
                '  visibility: hidden !important;' +
                '  pointer-events: none !important;' +
                '}' +
                'html:not(.' + HIDDEN_CLASS + ') button,' +
                'html:not(.' + HIDDEN_CLASS + ') [role="button"],' +
                'html:not(.' + HIDDEN_CLASS + ') [data-nec-ctrl="1"] {' +
                '  transition: opacity 0.18s ease !important;' +
                '}';
              if (IS_GRID_TILE) {
                css +=
                  '*, *::before, *::after {' +
                  '  backdrop-filter: none !important;' +
                  '  -webkit-backdrop-filter: none !important;' +
                  '  animation-duration: 0.001s !important;' +
                  '  animation-iteration-count: 1 !important;' +
                  '}' +
                  'video { transform: translateZ(0); }';
              }
              st.textContent = css;
              (document.head || root).appendChild(st);
            }
            root.classList.toggle(HIDDEN_CLASS, !window.__necControlsVisible);
          }

          function applyVisibility(visible) {
            window.__necControlsVisible = !!visible;
            ensureStyle();
            if (document.documentElement) {
              document.documentElement.classList.toggle(HIDDEN_CLASS, !window.__necControlsVisible);
            }
            document.querySelectorAll('iframe').forEach(function(frame) {
              try {
                if (frame.contentWindow) {
                  frame.contentWindow.postMessage({ type: 'necAppControlsVisible', visible: !!visible }, '*');
                }
              } catch (_) {}
            });
          }

          window.__necSetControlsVisible = applyVisibility;

          window.addEventListener('message', function(ev) {
            if (ev && ev.data && ev.data.type === 'necAppControlsVisible') {
              applyVisibility(!!ev.data.visible);
            }
          });

          function enforceInitialMute(el) {
            if (!el || el.dataset.necMuteWired) return;
            el.dataset.necMuteWired = '1';
            el.playsInline = true;
            el.setAttribute('playsinline', '');
            el.setAttribute('webkit-playsinline', '');
            el.disablePictureInPicture = true;
            el.disableRemotePlayback = true;
            el.defaultMuted = true;
            el.muted = true;
            el.addEventListener('loadedmetadata', function() {
              if (!el.dataset.necInitDone) {
                el.dataset.necInitDone = '1';
                el.muted = true;
              }
            }, { once: true });
          }

          function tagControlElement(el) {
            if (!el || el.nodeType !== 1 || el.dataset.necCtrl === '1') return;
            if (SKIP_TAGS.has(el.tagName)) return;
            if (el.querySelector && el.querySelector('video, canvas, iframe')) return;

            const tag = el.tagName;
            const role = (el.getAttribute && el.getAttribute('role')) || '';
            const idAndClass = ((el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '')).trim();
            const isExplicitButton = (tag === 'BUTTON' || role === 'button');
            const hasCtrlKeyword = CTRL_KEYWORD_RE.test(idAndClass);
            const hasLabelKeyword = LABEL_KEYWORD_RE.test(idAndClass);

            if (hasLabelKeyword && !isExplicitButton && !hasCtrlKeyword) {
              return;
            }

            if (isExplicitButton || hasCtrlKeyword) {
              el.dataset.necCtrl = '1';
              return;
            }

            const hasClickHandler = (tag === 'A' || typeof el.onclick === 'function' || el.hasAttribute('onclick'));
            if (hasClickHandler) {
              el.dataset.necCtrl = '1';
            }
          }

          function fullScan() {
            ensureStyle();
            document.querySelectorAll('video, audio').forEach(enforceInitialMute);
            document.querySelectorAll('button, [role="button"], [onclick], a').forEach(tagControlElement);
          }

          document.addEventListener('pointerdown', function() {
            if (window.__necControlsVisible) {
              try {
                window.webkit.messageHandlers.\(controlTouchHandlerName).postMessage('touch');
              } catch (_) {}
            }
          }, true);

          ensureStyle();

          let scanTimer = null;
          const mo = new MutationObserver(function(mutations) {
            for (let i = 0; i < mutations.length; i++) {
              const added = mutations[i].addedNodes;
              for (let j = 0; j < added.length; j++) {
                const n = added[j];
                if (n.nodeType === 1) {
                  if (n.tagName === 'VIDEO' || n.tagName === 'AUDIO') {
                    enforceInitialMute(n);
                  } else if (n.querySelector && n.querySelector('video, audio')) {
                    n.querySelectorAll('video, audio').forEach(enforceInitialMute);
                  }
                }
              }
            }
            if (!scanTimer) {
              scanTimer = setTimeout(function() {
                scanTimer = null;
                fullScan();
              }, 400);
            }
          });

          if (document.documentElement) {
            mo.observe(document.documentElement, { childList: true, subtree: true });
          }

          document.addEventListener('DOMContentLoaded', fullScan);
          window.addEventListener('load', function() {
            fullScan();
            applyVisibility(window.__necControlsVisible);
            setTimeout(function() {
              try { mo.disconnect(); } catch (_) {}
            }, 4000);
          });
          setTimeout(fullScan, 350);
          fullScan();
        })();
        """
    }

    private static func applyControlsVisibility(_ visible: Bool, to webView: WKWebView) {
        let js = "if (window.__necSetControlsVisible) { window.__necSetControlsVisible(\(visible ? "true" : "false")); }"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    let url: URL
    let reloadNonce: Int
    let controlsVisible: Bool
    let isGridTile: Bool
    let onControlInteraction: () -> Void

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var lastURL: URL?
        var lastNonce: Int = -1
        var lastControlsVisible: Bool? = nil
        var onControlInteraction: (() -> Void)?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == NECPanelWebView.controlTouchHandlerName else { return }
            DispatchQueue.main.async { [weak self] in
                self?.onControlInteraction?()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            NECPanelWebView.applyControlsVisibility(lastControlsVisible ?? false, to: webView)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.onControlInteraction = onControlInteraction
        context.coordinator.lastControlsVisible = controlsVisible

        let contentController = WKUserContentController()
        let script = WKUserScript(
            source: Self.panelScriptSource(initialVisible: controlsVisible, isGridTile: isGridTile),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(script)
        contentController.add(
            WeakScriptMessageHandler(delegate: context.coordinator),
            name: Self.controlTouchHandlerName
        )

        let config = WKWebViewConfiguration()
        config.processPool = Self.sharedProcessPool
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        // Allow muted video autoplay without user gesture, while keeping audio muted until user taps 🔇
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.allowsPictureInPictureMediaPlayback = !isGridTile
        config.allowsAirPlayForMediaPlayback = !isGridTile

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = true
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onControlInteraction = onControlInteraction

        if context.coordinator.lastURL != url || context.coordinator.lastNonce != reloadNonce {
            context.coordinator.lastURL = url
            context.coordinator.lastNonce = reloadNonce
            context.coordinator.lastControlsVisible = controlsVisible
            let req = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy)
            webView.load(req)
            return
        }

        if context.coordinator.lastControlsVisible != controlsVisible {
            context.coordinator.lastControlsVisible = controlsVisible
            Self.applyControlsVisibility(controlsVisible, to: webView)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: controlTouchHandlerName)
        webView.evaluateJavaScript(
            "document.querySelectorAll('video,audio').forEach(function(m){try{m.pause();m.srcObject=null;m.removeAttribute('src');m.load();}catch(e){}});",
            completionHandler: nil
        )
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }
}
