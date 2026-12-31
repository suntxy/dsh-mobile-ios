import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @State private var dismissedQuestionId: String?

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            // Changing font size / language bumps `settings.revision`, rebuilding the view tree
            // so every `L10n.t/f` literal and `Font.dshScaled` call picks up the new values.
            content.id(settings.revision)
            toastLayer
            scheduledNoticeLayer
            // Phone-only navigation idiom: on iPad the persistent sidebar (and a left-edge
            // drag that belongs to it) replaces edge swipes entirely.
            if !PadLayout.isPad {
                EdgeSwipeNavigation(onBack: { app.swipeBack() }, onForward: { app.swipeForward() })
                    .ignoresSafeArea()
            }
            questionAlertLayer
            NotificationCaptureProbe()
        }
        .onAppear { settings.updateSystemColorScheme(colorScheme) }
        .onChange(of: colorScheme) { _, scheme in settings.updateSystemColorScheme(scheme) }
        .onChange(of: app.toast) { _, _ in }
        .environment(\.openMarkdownFile, MarkdownFileOpenAction { link in app.openMarkdownFile(link) })
        .environment(\.markdownFileAliases, app.markdownFileAliases)
        .fullScreenCover(item: $app.photoPreview) { request in
            PhotoPreviewViewer(request: request)
                .environmentObject(app)
        }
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
                    .frame(maxWidth: PadLayout.toastMaxWidth)
                    .padding(.bottom, toastBottomPadding)
                    .onTapGesture { app.dismissToast() }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: t.id)
            .allowsHitTesting(true)
        }
    }

    /// The first pending `ask_user_question` / plan-review that the user cannot see as a
    /// composer card right now (Home, another tab, another session, or a pushed route).
    /// Keeps runs from looking stuck when the Agent is actually waiting for an answer.
    private var unattendedQuestion: PendingQuestion? {
        guard case .main = app.phase else { return nil }
        let pending = app.pendingQuestions.filter { $0.qid != dismissedQuestionId }
        guard let q = pending.first else { return nil }
        let inTimelineCard = app.phase == .main
            && app.route == nil
            && app.mainTab == .chat
            && app.sessionId == q.sessionId
        return inTimelineCard ? nil : q
    }

    @ViewBuilder
    private var questionAlertLayer: some View {
        if let q = unattendedQuestion {
            let title = app.sessions.first(where: { $0.sessionId == q.sessionId })?.title
                ?? app.session?.title
                ?? L10n.t("会话")
            VStack {
                HStack(alignment: .center, spacing: 10) {
                    Button {
                        app.route = nil
                        app.mainTab = .chat
                        let sid = q.sessionId
                        Task { await app.openSession(sid) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "questionmark.bubble.fill")
                                .font(Font.dshScaled(size: 14, weight: .semibold))
                                .foregroundStyle(Palette.amber)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(Palette.amber.opacity(0.14)))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("Agent 需要你回答"))
                                    .font(Font.dshScaled(size: 13.5, weight: .semibold))
                                    .foregroundStyle(Palette.text)
                                    .lineLimit(1)
                                Text("\(title.isEmpty ? L10n.t("会话") : title) · \(q.firstPrompt)")
                                    .font(Font.dshScaled(size: 11.5))
                                    .foregroundStyle(Palette.muted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(Font.dshScaled(size: 10.5, weight: .semibold))
                                .foregroundStyle(Palette.faint)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(L10n.f("Agent 需要你回答 · %@ · %@", title, q.firstPrompt))
                    .accessibilityIdentifier("question.alert.open")

                    Button {
                        dismissedQuestionId = q.qid
                    } label: {
                        Image(systemName: "xmark")
                            .font(Font.dshScaled(size: 10.5, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 26, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(L10n.t("暂时收起"))
                    .accessibilityIdentifier("question.alert.dismiss")
                }
                .padding(.leading, 10)
                .padding(.trailing, 6)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.floating))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Palette.amber.opacity(0.38), lineWidth: 0.9))
                .shadow(color: Palette.shadow, radius: 16, y: 5)
                .padding(.horizontal, 12)
                .frame(maxWidth: PadLayout.alertMaxWidth)
                .padding(.top, 6)
                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .animation(.easeOut(duration: 0.2), value: q.qid)
            .zIndex(30)
        }
    }

    /// Top banner for scheduled-task deliveries; non-interactive so it never blocks a row
    /// action or replaces the bottom toast. Notification-center delivery is handled separately.
    @ViewBuilder
    private var scheduledNoticeLayer: some View {
        if let notice = app.scheduledNotice {
            VStack {
                ToastBanner(toast: ToastMessage(text: notice.text, tone: .accent, icon: "bell.badge.fill"))
                    .frame(maxWidth: PadLayout.toastMaxWidth)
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
        if PadLayout.isPad { return 28 }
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
        .frame(maxWidth: PadLayout.launchMaxWidth)
    }
}

struct MainView: View {
    @EnvironmentObject var app: AppState
    @AppStorage(PadLayout.sidebarCollapsedKey) private var sidebarCollapsed = false
    @AppStorage(PadLayout.sidebarWidthKey) private var sidebarWidth: Double = Double(PadLayout.sidebarDefaultWidth)

    private var chatWithSession: Bool { app.mainTab == .chat && app.sessionId != nil }

    @ViewBuilder
    var body: some View {
        if PadLayout.isPad {
            padLayout
        } else {
            phoneLayout
        }
    }

    /// iPhone: unchanged full-width pages + bottom tab bar + modal groups drawer.
    private var phoneLayout: some View {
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

    /// iPad: persistent resizable left sidebar (DSH desktop layout) + content pane. Routes
    /// and toasts stay inside the content pane's hierarchy; the sidebar never disappears
    /// when a session is opened, and a session tap only changes the right-hand page.
    private var padLayout: some View {
        GeometryReader { geo in
            let maxSidebarWidth = max(
                PadLayout.sidebarMinWidth,
                min(PadLayout.sidebarMaxWidth, geo.size.width - PadLayout.sidebarMinMainWidth)
            )
            let clampedWidth = min(
                max(CGFloat(sidebarWidth), PadLayout.sidebarMinWidth),
                maxSidebarWidth
            )
            let renderedSidebarWidth = sidebarCollapsed ? PadLayout.sidebarRailWidth : clampedWidth

            HStack(spacing: 0) {
                PadSidebarView(collapsed: $sidebarCollapsed)
                    .frame(width: renderedSidebarWidth)
                    .overlay(alignment: .trailing) {
                        if !sidebarCollapsed {
                            PadSidebarResizeHandle(
                                width: $sidebarWidth,
                                currentWidth: renderedSidebarWidth,
                                minWidth: PadLayout.sidebarMinWidth,
                                maxWidth: maxSidebarWidth
                            )
                        }
                    }

                padContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Palette.bg.ignoresSafeArea())
        }
        .animation(.easeInOut(duration: 0.2), value: sidebarCollapsed)
        .animation(.easeInOut(duration: 0.22), value: app.sessionId)
        .animation(.easeInOut(duration: 0.24), value: app.route)
        .animation(.easeInOut(duration: 0.2), value: app.mainTab)
    }

    @ViewBuilder
    private var padContent: some View {
        ZStack {
            tabContent
            if let route = app.route {
                RouteHost(route: route)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .background(Palette.bg.ignoresSafeArea())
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

/// iPhone bottom banner with the three primary destinations: 会话任务 / 定时任务 / 设置.
/// iPad has no bottom bar any more: those destinations live in `PadSidebarView`.
struct BottomBanner: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        tabItems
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

    private var tabItems: some View {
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


/// UI-test-only accessibility probe exposing what DSHNotifications would have posted when
/// launched with `-uitest-notify-capture`. Production builds render nothing.
private struct NotificationCaptureProbe: View {
    @ObservedObject var notifications = DSHNotifications.shared

    var body: some View {
        if notifications.isCaptureMode {
            Text(notifications.capturedForUITests.joined(separator: " || "))
                .font(.system(size: 1))
                .foregroundStyle(.clear)
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(notifications.capturedForUITests.joined(separator: " || "))
                .accessibilityIdentifier("uitest.notification.capture")
                .opacity(0.02)
        }
    }
}
