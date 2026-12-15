import AVFoundation
import SwiftUI

@main
struct DriveCamApp: App {
    @StateObject private var driveService = GoogleDriveService()
    @StateObject private var engine = DrivePlaybackEngine()
    @StateObject private var haService = HALiveService()

    init() {
        configureAudioSession()
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(driveService)
                .environmentObject(engine)
                .environmentObject(haService)
                .preferredColorScheme(.dark)
                .onAppear {
                    engine.bind(service: driveService)
                }
        }
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers, .allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            print("AVAudioSession error: \(error.localizedDescription)")
        }
    }
}
