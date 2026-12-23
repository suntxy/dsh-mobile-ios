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

    /// Only explicit themes force the system interface style; "跟随系统" leaves it nil so
    /// sheets, keyboards and system controls follow the device alongside the palette.
    private var preferredScheme: ColorScheme? {
        switch settings.theme {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(settings)
                .preferredColorScheme(preferredScheme)
                .task {
                    DSHNotifications.shared.prepare()
                    DSHNotifications.shared.bind(
                        approvalHandler: { sid, aid, decision in
                            Task { await app.decideFromNotification(sessionId: sid, aid: aid, decision: decision) }
                        },
                        openSessionHandler: { sid in
                            Task { await app.openSession(sid) }
                        }
                    )
                    await app.boot()
                    if app.phase == .main {
                        await DSHNotifications.shared.requestAuthorizationIfNeeded()
                    }
                }
                .onOpenURL { url in app.handleDeepLink(url) }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task { await app.onForeground() }
                    }
                }
        }
    }
}
