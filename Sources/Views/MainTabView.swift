import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var driveService: GoogleDriveService
    @EnvironmentObject var engine: DrivePlaybackEngine
    @EnvironmentObject var haService: HALiveService
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            LiveView(
                isTabActive: selectedTab == 0,
                onOpenSettings: { selectedTab = 2 }
            )
            .tabItem {
                Label("Trực tiếp", systemImage: "dot.radiowaves.left.and.right")
            }
            .tag(0)

            PlaybackView(onOpenSettings: { selectedTab = 2 })
                .tabItem {
                    Label("Xem lại", systemImage: "play.rectangle.fill")
                }
                .tag(1)

            SettingsView()
                .tabItem {
                    Label("Cài đặt", systemImage: "gearshape.fill")
                }
                .tag(2)
        }
        .tint(Color(red: 0.06, green: 0.65, blue: 0.91))
        .onChange(of: selectedTab) { tab in
            if tab != 1 && engine.isPlaying {
                engine.togglePlayPause()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active && engine.isPlaying {
                engine.togglePlayPause()
            }
        }
    }
}
