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
        let full = "\(base)\(path)\(sep)mobile=\(mobile ? "1" : "0")&v=6.11.27"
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
    let onOpenSettings: () -> Void

    @AppStorage("nec_all_large_mode") private var allLargeMode: Bool = false
    @State private var swapMode: Bool = false
    @State private var firstSwapIndex: Int? = nil
    @State private var fullscreenCam: NECCameraPanelItem? = nil
    @State private var reloadNonce: Int = 0
    @State private var isViewActive: Bool = true
    @State private var revealedCardIds: Set<String> = []
    @State private var cardHideTasks: [String: Task<Void, Never>] = [:]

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

    var body: some View {
        NavigationStack {
            ZStack {
                // Exact NEC Mobile neon dark-blue-purple background
                necBackground.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 8) {
                        // Top NEC action bar (Swap order + Reset + Reload)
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

                        if allLargeMode {
                            // All cameras full-width (same size as top 2 featured cameras)
                            ForEach(Array(orderedCameras.enumerated()), id: \.element.id) { idx, cam in
                                necCameraCard(cam: cam, index: idx, isFeatured: true)
                            }
                        } else {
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
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left.arrow.right")
                            Text(swapMode ? "Xong" : "Đổi vị trí")
                        }
                        .font(.caption.bold())
                        .foregroundStyle(swapMode ? Color.yellow : Color.cyan)
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            allLargeMode.toggle()
                        }
                    } label: {
                        Image(systemName: allLargeMode ? "square.grid.2x2" : "rectangle.stack")
                            .foregroundStyle(allLargeMode ? Color.yellow : Color.cyan)
                    }

                    Button {
                        reloadNonce &+= 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.cyan)
                    }
                }
            }
            .fullScreenCover(item: $fullscreenCam) { cam in
                necFullscreenModal(cam: cam)
            }
            .onAppear {
                isViewActive = true
            }
            .onDisappear {
                isViewActive = false
            }
            .onChange(of: scenePhase) { phase in
                isViewActive = (phase == .active)
                if phase == .active {
                    reloadNonce &+= 1
                }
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
                Text("Trực tiếp 4G / Wi-Fi (\(orderedCameras.count) cam)")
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

    @ViewBuilder
    private func necCameraCard(cam: NECCameraPanelItem, index: Int, isFeatured: Bool) -> some View {
        let isSwapSelected = (firstSwapIndex == index)
        let isControlsVisible = revealedCardIds.contains(cam.id)
        ZStack(alignment: .topTrailing) {
            if isViewActive, let url = cam.url(baseURL: necBaseURL, mobile: true) {
                NECPanelWebView(url: url, reloadNonce: reloadNonce)
                    .allowsHitTesting(!swapMode)
            } else {
                Color.black
            }

            // Expand to fullscreen button (hidden by default; revealed on tap for 3s)
            if !swapMode {
                Button {
                    revealCardControls(camId: cam.id)
                    fullscreenCam = cam
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: isFeatured ? 11 : 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(isFeatured ? 7 : 5)
                        .background(Color.black.opacity(0.60))
                        .clipShape(Circle())
                }
                .padding(.top, 6)
                .padding(.trailing, 38)
                .opacity(isControlsVisible ? 1 : 0)
                .allowsHitTesting(isControlsVisible)
                .animation(.easeInOut(duration: 0.2), value: isControlsVisible)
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
        .simultaneousGesture(
            TapGesture().onEnded {
                if !swapMode {
                    revealCardControls(camId: cam.id)
                }
            }
        )
    }

    private func revealCardControls(camId: String) {
        revealedCardIds.insert(camId)
        cardHideTasks[camId]?.cancel()
        cardHideTasks[camId] = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                revealedCardIds.remove(camId)
                cardHideTasks[camId] = nil
            }
        }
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

    // MARK: - Fullscreen Modal

    private func necFullscreenModal(cam: NECCameraPanelItem) -> some View {
        NECFullscreenModalView(
            url: cam.url(baseURL: necBaseURL, mobile: true),
            reloadNonce: reloadNonce,
            onClose: { fullscreenCam = nil }
        )
    }
}

private struct NECFullscreenModalView: View {
    let url: URL?
    let reloadNonce: Int
    let onClose: () -> Void

    @State private var showControls: Bool = false
    @State private var hideTask: Task<Void, Never>? = nil
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let url {
                NECPanelWebView(url: url, reloadNonce: reloadNonce)
                    .scaleEffect(scale)
                    .offset(offset)
                    .ignoresSafeArea()
                    .simultaneousGesture(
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
            }
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline.bold())
                    .foregroundStyle(.white)
                    .padding(11)
                    .background(Color.black.opacity(0.72))
                    .clipShape(Circle())
            }
            .padding()
            .opacity(showControls ? 1 : 0)
            .allowsHitTesting(showControls)
            .animation(.easeInOut(duration: 0.2), value: showControls)
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                revealTemporarily()
            }
        )
        .onDisappear {
            hideTask?.cancel()
        }
    }

    private func revealTemporarily() {
        showControls = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                showControls = false
            }
        }
    }
}

// MARK: - Inline WKWebView matching NEC Dashboard iframe (muted by default, multi-stream safe)

private struct NECPanelWebView: UIViewRepresentable {
    private static let sharedProcessPool = WKProcessPool()

    /// Forces all <video>/<audio> inside the panel and its nested go2rtc iframe to start muted & inline,
    /// so iOS never pauses other playing cameras when a new camera opens.
    private static let defaultMuteScriptSource = """
    (function() {
      function updatePlayingState() {
        if (!document.body) return;
        const vids = Array.from(document.querySelectorAll('video'));
        if (vids.length > 0) {
          const isPlaying = vids.some(function(v) { return !v.paused && v.readyState >= 2; });
          document.body.classList.toggle('nec-playing', isPlaying);
          try {
            if (window.parent && window.parent !== window) {
              window.parent.postMessage({ type: 'nec-playing-state', playing: isPlaying }, '*');
            }
          } catch (e) {}
          try {
            if (window.top && window.top !== window && window.top !== window.parent) {
              window.top.postMessage({ type: 'nec-playing-state', playing: isPlaying }, '*');
            }
          } catch (e) {}
        }
      }

      function enforceInitialMute(el) {
        if (!el || el.dataset.necMuteWired) return;
        el.dataset.necMuteWired = '1';
        el.playsInline = true;
        el.setAttribute('playsinline', '');
        el.setAttribute('webkit-playsinline', '');
        el.defaultMuted = true;
        el.muted = true;
        el.addEventListener('loadedmetadata', function() {
          if (!el.dataset.necInitDone) {
            el.dataset.necInitDone = '1';
            el.muted = true;
          }
        }, { once: true });
        ['playing', 'play', 'pause', 'ended', 'emptied'].forEach(function(ev) {
          el.addEventListener(ev, updatePlayingState);
        });
      }

      function scan() {
        document.querySelectorAll('video, audio').forEach(enforceInitialMute);
        updatePlayingState();
      }

      // Only hide speaker/close/control buttons AFTER video is playing so 1st tap ALWAYS opens camera immediately!
      const style = document.createElement('style');
      style.textContent = `
        body.nec-playing:not(.nec-controls-visible) button,
        body.nec-playing:not(.nec-controls-visible) [role="button"],
        body.nec-playing:not(.nec-controls-visible) a,
        body.nec-playing:not(.nec-controls-visible) .btn,
        body.nec-playing:not(.nec-controls-visible) .mute-btn,
        body.nec-playing:not(.nec-controls-visible) .audio-btn,
        body.nec-playing:not(.nec-controls-visible) .controls,
        body.nec-playing:not(.nec-controls-visible) [class*="btn"],
        body.nec-playing:not(.nec-controls-visible) [class*="icon"],
        body.nec-playing:not(.nec-controls-visible) [class*="ctrl"],
        body.nec-playing:not(.nec-controls-visible) [class*="control"],
        body.nec-playing:not(.nec-controls-visible) [class*="mute"],
        body.nec-playing:not(.nec-controls-visible) [class*="audio"],
        body.nec-playing:not(.nec-controls-visible) [class*="sound"],
        body.nec-playing:not(.nec-controls-visible) [class*="close"],
        body.nec-playing:not(.nec-controls-visible) [class*="stop"] {
          opacity: 0 !important;
          pointer-events: none !important;
          transition: opacity 0.22s ease !important;
        }
        body.nec-playing.nec-controls-visible button,
        body.nec-playing.nec-controls-visible [role="button"],
        body.nec-playing.nec-controls-visible a,
        body.nec-playing.nec-controls-visible .btn,
        body.nec-playing.nec-controls-visible .mute-btn,
        body.nec-playing.nec-controls-visible .audio-btn,
        body.nec-playing.nec-controls-visible .controls,
        body.nec-playing.nec-controls-visible [class*="btn"],
        body.nec-playing.nec-controls-visible [class*="icon"],
        body.nec-playing.nec-controls-visible [class*="ctrl"],
        body.nec-playing.nec-controls-visible [class*="control"],
        body.nec-playing.nec-controls-visible [class*="mute"],
        body.nec-playing.nec-controls-visible [class*="audio"],
        body.nec-playing.nec-controls-visible [class*="sound"],
        body.nec-playing.nec-controls-visible [class*="close"],
        body.nec-playing.nec-controls-visible [class*="stop"] {
          opacity: 1 !important;
          pointer-events: auto !important;
          transition: opacity 0.22s ease !important;
        }
      `;
      (document.head || document.documentElement).appendChild(style);

      let hideTimer = null;
      function hidePanelControls() {
        if (hideTimer) { clearTimeout(hideTimer); hideTimer = null; }
        if (document.body) document.body.classList.remove('nec-controls-visible');
      }
      function revealPanelControls(fromMessage) {
        if (!document.body) return;
        document.body.classList.add('nec-controls-visible');
        if (hideTimer) clearTimeout(hideTimer);
        hideTimer = setTimeout(hidePanelControls, 3000);
        if (!fromMessage) {
          try {
            if (window.parent && window.parent !== window) {
              window.parent.postMessage({ type: 'nec-reveal-controls' }, '*');
            }
          } catch (e) {}
          try {
            if (window.top && window.top !== window && window.top !== window.parent) {
              window.top.postMessage({ type: 'nec-reveal-controls' }, '*');
            }
          } catch (e) {}
        }
      }
      ['pointerdown', 'touchstart', 'click'].forEach(function(evt) {
        document.addEventListener(evt, function(e) {
          if (e && e.target && e.target.closest && e.target.closest('#open')) return;
          revealPanelControls(false);
        }, { capture: true, passive: true });
      });
      window.addEventListener('message', function(ev) {
        if (!ev || !ev.data || !document.body) return;
        if (ev.data.type === 'nec-playing-state') {
          const playing = Boolean(ev.data.playing);
          document.body.classList.toggle('nec-playing', playing);
          if (!playing) hidePanelControls();
          try {
            if (window.parent && window.parent !== window) {
              window.parent.postMessage({ type: 'nec-playing-state', playing: playing }, '*');
            }
          } catch (e) {}
        } else if (ev.data.type === 'nec-reveal-controls' || ev.data.type === 'nec-ui-show') {
          revealPanelControls(true);
          try {
            if (window.parent && window.parent !== window) {
              window.parent.postMessage({ type: 'nec-reveal-controls' }, '*');
            }
          } catch (e) {}
        } else if (ev.data.type === 'nec-ui-hide') {
          hidePanelControls();
        }
      });

      // Notify parent/nested frames so speaker/close buttons in top panel also hide/reveal together
      setInterval(updatePlayingState, 1000);

      const mo = new MutationObserver(scan);
      if (document.documentElement) {
        mo.observe(document.documentElement, { childList: true, subtree: true });
      }
      document.addEventListener('DOMContentLoaded', scan);
      scan();
    })();
    """

    let url: URL
    let reloadNonce: Int

    final class Coordinator {
        var lastURL: URL?
        var lastNonce: Int = -1
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        let script = WKUserScript(
            source: Self.defaultMuteScriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(script)

        let config = WKWebViewConfiguration()
        config.processPool = Self.sharedProcessPool
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        // Allow muted video autoplay without user gesture, while keeping audio muted until user taps 🔇
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.allowsPictureInPictureMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastURL != url || context.coordinator.lastNonce != reloadNonce {
            context.coordinator.lastURL = url
            context.coordinator.lastNonce = reloadNonce
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            webView.load(req)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }
}
