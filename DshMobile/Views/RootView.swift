import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            // Changing font size / language bumps `settings.revision`, rebuilding the view tree
            // so every `L10n.t/f` literal and `Font.dshScaled` call picks up the new values.
            content.id(settings.revision)
            toastLayer
            scheduledNoticeLayer
            EdgeSwipeNavigation(onBack: { app.swipeBack() }, onForward: { app.swipeForward() })
                .ignoresSafeArea()
        }
        .onAppear { settings.updateSystemColorScheme(colorScheme) }
        .onChange(of: colorScheme) { _, scheme in settings.updateSystemColorScheme(scheme) }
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
                    .padding(.bottom, toastBottomPadding)
                    .onTapGesture { app.dismissToast() }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: t.id)
            .allowsHitTesting(true)
        }
    }

    /// Top banner for scheduled-task deliveries; non-interactive so it never blocks a row
    /// action or replaces the bottom toast. Notification-center delivery is handled separately.
    @ViewBuilder
    private var scheduledNoticeLayer: some View {
        if let notice = app.scheduledNotice {
            VStack {
                ToastBanner(toast: ToastMessage(text: notice.text, tone: .accent, icon: "bell.badge.fill"))
                    .padding(.top, 6)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.move(edge: .top).combined(with: .opacity))
            .animation(.easeOut(duration: 0.2), value: notice.id)
        }
    }

    /// Keep toasts visible above the bottom banner (and above the timeline composer when chatting).
    private var toastBottomPadding: CGFloat {
        if app.route != nil { return 30 }
        if app.mainTab == .chat && app.sessionId != nil { return 148 }
        return 84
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

    private var chatWithSession: Bool { app.mainTab == .chat && app.sessionId != nil }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                tabContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                // While typing in a chat the banner steps out so the timeline can shrink with
                // the keyboard and keep the composer right above it.
                if !(chatWithSession && app.keyboardVisible) {
                    BottomBanner()
                }
            }
            .background(Palette.bg.ignoresSafeArea())

            if app.showGroups {
                GroupsDrawer()
                    .zIndex(8)
            }
            if let route = app.route {
                RouteHost(route: route)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: app.sessionId)
        .animation(.easeInOut(duration: 0.24), value: app.route)
        .animation(.easeInOut(duration: 0.2), value: app.mainTab)
        .animation(.easeInOut(duration: 0.2), value: app.showGroups)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch app.mainTab {
        case .chat:
            ZStack {
                if app.sessionId != nil {
                    TimelineView()
                        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .trailing).combined(with: .opacity)))
                } else {
                    HomeView()
                        .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
                }
            }
        case .schedules:
            SchedulesView()
        case .settings:
            SettingsView()
        }
    }
}

/// Bottom banner with the three primary destinations: 会话任务 / 定时任务 / 设置.
struct BottomBanner: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        HStack(spacing: 4) {
            ForEach(MainTab.allCases) { tab in
                let selected = app.mainTab == tab
                Button {
                    if app.mainTab != tab {
                        Haptics.light()
                        app.mainTab = tab
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(Font.dshScaled(size: 17, weight: selected ? .semibold : .regular))
                        Text(tab.label)
                            .font(Font.dshScaled(size: 10.5, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    // Neutral selection: darker icon/label + a faint neutral wash instead of
                    // a saturated accent pill, closer to WorkBuddy's quiet bottom bar.
                    .foregroundStyle(selected ? Palette.text : Palette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selected ? Palette.text.opacity(Palette.isDark ? 0.085 : 0.055) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(tab.label)
                .accessibilityIdentifier("tab.\(tab.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 3)
        .background(
            ZStack(alignment: .top) {
                Palette.barFill
                Rectangle().fill(Palette.line).frame(height: 0.7)
            }
            .ignoresSafeArea(edges: .bottom)
        )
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
            case .results:
                FileViewer(initialTab: .results)
            case .jobs:
                JobsView()
            }
        }
    }
}
