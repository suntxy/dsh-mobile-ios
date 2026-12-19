import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            // Changing font size / language bumps `settings.revision`, rebuilding the view tree
            // so every `L10n.t/f` literal and `Font.dshScaled` call picks up the new values.
            content.id(settings.revision)
            toastLayer
        }
        .onChange(of: app.toast) { _, _ in }
    }

    @ViewBuilder
    private var content: some View {
        switch app.phase {
        case .launching:
            LaunchView()
        case .pairing:
            PairingView()
        case .offline:
            OfflineView(reason: app.offlineReason ?? OfflineReason.unreachable(L10n.t("无法连接主机"), host: app.pairHost), cold: true)
        case .main:
            if case .offline(let reason) = app.conn {
                OfflineView(reason: reason, cold: false)
            } else {
                MainView()
            }
        }
    }

    @ViewBuilder
    private var toastLayer: some View {
        if let t = app.toast {
            VStack {
                Spacer()
                ToastBanner(toast: t)
                    .padding(.bottom, app.sessionId == nil ? 28 : 120)
                    .onTapGesture { app.dismissToast() }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: t.id)
            .allowsHitTesting(true)
        }
    }
}

struct LaunchView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Palette.accent.opacity(0.18))
                    .frame(width: 72, height: 72)
                Image(systemName: "terminal.fill")
                    .font(Font.dshScaled(size: 30, weight: .semibold))
                    .foregroundStyle(Palette.accentInk)
            }
            Text("dsh mobile").font(Font.dshScaled(size: 22, weight: .bold)).foregroundStyle(Palette.text)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(Palette.accentInk)
                Text(L10n.f("正在连接 %@…", "\(app.pairHost.isEmpty ? L10n.t("主机") : app.pairHost)"))
                    .font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
            }
            Text(L10n.t("通过 Tailscale 安全隧道连接你 Mac 上的 DeepSeek Harness"))
                .font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint).multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
    }
}

struct MainView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ZStack {
            if app.sessionId != nil {
                TimelineView()
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .trailing).combined(with: .opacity)))
            } else {
                HomeView()
                    .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
            }
            if let route = app.route {
                RouteHost(route: route)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: app.sessionId)
        .animation(.easeInOut(duration: 0.24), value: app.route)
    }
}

/// Full-screen destinations pushed above Home / Timeline.
struct RouteHost: View {
    @EnvironmentObject var app: AppState
    let route: AppRoute

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            switch route {
            case .settings:
                SettingsView()
            case .result(let rid):
                ResultViewer(rid: rid)
            case .file(let path):
                FileViewer(initialTab: .files, initialPath: path)
            case .changes:
                FileViewer(initialTab: .changes)
            case .jobs:
                JobsView()
            }
        }
    }
}
