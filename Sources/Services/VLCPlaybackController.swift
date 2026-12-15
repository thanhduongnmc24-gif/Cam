import Foundation
import MobileVLCKit
import SwiftUI
import UIKit

final class VLCPlaybackController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    @Published var currentTimeSeconds: Double = 0
    @Published var durationSeconds: Double = 0
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var isMuted: Bool = false {
        didSet { applyAudioState() }
    }

    let mediaPlayer = VLCMediaPlayer()

    private var pendingURL: URL?
    private var pendingHeaders: [String: String] = [:]
    private var pendingSeek: Double = 0
    private var pendingRate: Float = 1.0
    private var pendingAutoPlay: Bool = true
    private var isStoppedManually: Bool = false

    var onEnded: (() -> Void)?

    override init() {
        super.init()
        mediaPlayer.delegate = self
    }

    deinit {
        mediaPlayer.delegate = nil
        mediaPlayer.stop()
        mediaPlayer.drawable = nil
    }

    func attach(to view: UIView) {
        if (mediaPlayer.drawable as? UIView) !== view {
            mediaPlayer.drawable = view
        }
        if let url = pendingURL, !isStoppedManually {
            let h = pendingHeaders; let s = pendingSeek; let r = pendingRate; let a = pendingAutoPlay
            pendingURL = nil
            start(url: url, headers: h, seekSeconds: s, rate: r, autoPlay: a)
        }
    }

    func play(url: URL, headers: [String: String] = [:], seekSeconds: Double = 0, rate: Float = 1.0, autoPlay: Bool = true) {
        isStoppedManually = false
        if mediaPlayer.drawable == nil {
            pendingURL = url
            pendingHeaders = headers
            pendingSeek = seekSeconds
            pendingRate = rate
            pendingAutoPlay = autoPlay
            DispatchQueue.main.async { self.isBuffering = true }
            return
        }
        start(url: url, headers: headers, seekSeconds: seekSeconds, rate: rate, autoPlay: autoPlay)
    }

    private func start(url: URL, headers: [String: String], seekSeconds: Double, rate: Float, autoPlay: Bool) {
        if mediaPlayer.isPlaying || mediaPlayer.state == .opening || mediaPlayer.state == .buffering {
            mediaPlayer.stop()
        }

        let media = VLCMedia(url: url)
        media.addOption(":avcodec-hw=any")
        media.addOption(":videotoolbox")
        media.addOption(":file-caching=400")
        media.addOption(":network-caching=1000")
        media.addOption(":drop-late-frames")
        if let auth = headers["Authorization"], !auth.isEmpty {
            media.addOption(":http-header=Authorization: \(auth)")
        }

        mediaPlayer.media = media
        applyAudioState()
        DispatchQueue.main.async { self.isBuffering = true }

        if autoPlay {
            mediaPlayer.play()
            mediaPlayer.rate = rate
            if seekSeconds > 0.5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.seek(toSeconds: seekSeconds)
                }
            }
        }
    }

    func stop() {
        isStoppedManually = true
        pendingURL = nil
        if mediaPlayer.isPlaying || mediaPlayer.state == .opening || mediaPlayer.state == .buffering {
            mediaPlayer.stop()
        }
        DispatchQueue.main.async {
            self.isPlaying = false
            self.isBuffering = false
        }
    }

    func togglePlayPause() {
        if mediaPlayer.isPlaying {
            mediaPlayer.pause()
            DispatchQueue.main.async { self.isPlaying = false }
        } else {
            mediaPlayer.play()
            DispatchQueue.main.async { self.isPlaying = true }
        }
    }

    func seek(toSeconds seconds: Double) {
        mediaPlayer.time = VLCTime(int: Int32(max(0, seconds) * 1000))
    }

    func setRate(_ rate: Float) {
        mediaPlayer.rate = rate
    }

    private func applyAudioState() {
        if let audio = mediaPlayer.audio {
            audio.isMuted = isMuted
            audio.volume = isMuted ? 0 : 100
        }
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        let st = mediaPlayer.state
        switch st {
        case .playing:
            DispatchQueue.main.async {
                self.isPlaying = true
                self.isBuffering = false
                self.applyAudioState()
                if let len = self.mediaPlayer.media?.length.intValue, len > 0 {
                    self.durationSeconds = Double(len) / 1000.0
                }
            }
        case .buffering:
            if mediaPlayer.hasVideoOut || mediaPlayer.time.intValue > 0 {
                DispatchQueue.main.async {
                    self.isPlaying = true
                    self.isBuffering = false
                }
            }
        case .paused:
            DispatchQueue.main.async { self.isPlaying = false }
        case .ended:
            DispatchQueue.main.async {
                self.isPlaying = false
                self.isBuffering = false
                if !self.isStoppedManually {
                    self.onEnded?()
                }
            }
        case .error:
            DispatchQueue.main.async {
                self.isPlaying = false
                self.isBuffering = false
            }
        default:
            break
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        let ms = mediaPlayer.time.intValue
        let len = mediaPlayer.media?.length.intValue ?? 0
        DispatchQueue.main.async {
            self.currentTimeSeconds = Double(max(0, ms)) / 1000.0
            if len > 0 { self.durationSeconds = Double(len) / 1000.0 }
            if ms > 0 {
                self.isPlaying = true
                self.isBuffering = false
            }
        }
    }
}

struct VLCVideoSurfaceView: UIViewRepresentable {
    let controller: VLCPlaybackController

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        controller.attach(to: uiView)
    }
}
