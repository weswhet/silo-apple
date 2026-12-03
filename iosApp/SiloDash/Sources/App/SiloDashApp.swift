import SwiftUI

@main
struct SiloDashApp: App {
    @State private var session = DashSession()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            DashRootView()
                .environment(session)
                .onChange(of: scenePhase) { _, phase in
                    // Pick up sign-ins, sign-outs, and token rotations the
                    // Silo app made while Silo Dash was in the background.
                    if phase == .active { session.reloadAccounts() }
                }
        }
    }
}

struct DashRootView: View {
    @Environment(DashSession.self) private var session

    var body: some View {
        if let account = session.selectedAccount, session.client != nil {
            DashTabs()
                // A different account or server starts every screen fresh.
                .id("\(account.serverId)/\(account.localAccountId)")
        } else if session.hasLoaded {
            // No account Silo Dash can use: the Silo app's sign-in, here.
            SignInFlow()
        } else {
            ProgressView()
        }
    }
}

enum DashTab: Hashable {
    case activity, history, recent, settings
}

struct DashTabs: View {
    @State private var selection: DashTab = .activity

    var body: some View {
        TabView(selection: $selection) {
            Tab("Activity", systemImage: "waveform.path.ecg", value: DashTab.activity) {
                ActivityTab()
            }
            Tab("History", systemImage: "clock.arrow.circlepath", value: DashTab.history) {
                HistoryTab()
            }
            Tab("Recently Watched", systemImage: "rectangle.stack", value: DashTab.recent) {
                RecentlyWatchedTab()
            }
            Tab("Settings", systemImage: "gearshape", value: DashTab.settings) {
                NavigationStack { DashSettingsView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}
