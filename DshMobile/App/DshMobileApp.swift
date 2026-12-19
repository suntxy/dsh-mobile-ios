import SwiftUI

@main
struct DshMobileApp: App {
    @StateObject private var app = AppState()
    @StateObject private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // UI-test hook: launch with `-uitest-reset` to start from a clean, unpaired state.
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") {
            KeychainStore.shared.clear()
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(settings)
                .preferredColorScheme(.dark)
                .task { await app.boot() }
                .onOpenURL { url in app.handleDeepLink(url) }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task { await app.onForeground() }
                    }
                }
        }
    }
}
