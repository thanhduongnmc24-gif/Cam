import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    @EnvironmentObject var engine: DrivePlaybackEngine
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            PlaybackView(onOpenSettings: { selectedTab = 1 })
                .tabItem {
                    Label("Xem lại Drive", systemImage: "play.rectangle.fill")
                }
                .tag(0)

            SettingsView()
                .tabItem {
                    Label("Cài đặt", systemImage: "gearshape.fill")
                }
                .tag(1)
        }
        .tint(Color(red: 0.06, green: 0.65, blue: 0.91))
        .onChange(of: scenePhase) { phase in
            if phase != .active && engine.isPlaying {
                engine.togglePlayPause()
            }
        }
    }
}
