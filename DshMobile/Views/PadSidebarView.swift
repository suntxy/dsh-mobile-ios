import SwiftUI

/// Persistent left navigation for iPad, modeled on DSH desktop:
/// brand row → New Session → 会话任务 / 定时任务 → workspace/session list → 设置.
/// Tapping a session only changes the content pane; the sidebar stays open. Its trailing
/// edge is a drag handle (`PadSidebarResizeHandle`, 264–420pt, default 280) and the
/// sidebar-left control collapses it to the same 56pt icon rail DSH uses.
struct PadSidebarView: View {
    @EnvironmentObject var app: AppState
    @Binding var collapsed: Bool

    @State private var searchText = ""
    @State private var collapsedGroups: Set<String> = []

    // MARK: - grouping / filtering

    private var groups: [WorkspaceSessionGroup] {
        WorkspaceGrouping.groups(workspaces: app.workspaces,
                                 sessions: app.sessions,
                                 currentSessionId: app.sessionId)
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleGroups: [WorkspaceSessionGroup] {
        let q = trimmedSearch
        guard !q.isEmpty else { return groups }
        return groups.compactMap { g in
            if g.title.localizedCaseInsensitiveContains(q)
                || (g.path?.localizedCaseInsensitiveContains(q) ?? false) {
                return g
            }
            let hits = g.sessions.filter {
                $0.title.localizedCaseInsensitiveContains(q)
                    || ($0.cwd?.localizedCaseInsensitiveContains(q) ?? false)
            }
            guard !hits.isEmpty else { return nil }
            var copy = g
            copy.sessions = hits
            return copy
        }
    }

    private var totalSessions: Int {
        groups.reduce(0) { $0 + $1.sessions.count }
    }

    // MARK: - body

    var body: some View {
        Group {
            if collapsed { rail } else { expanded }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.sidebar.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.line2).frame(width: 1).ignoresSafeArea(edges: .vertical)
        }
        .task {
            await app.refreshMeta()
            await app.refreshSessions()
        }
    }

    // MARK: - expanded column

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandBar
            newSessionButton
            navList
            Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, 12).padding(.bottom, 8)
            sessionBrowser
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var brandBar: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.accent.opacity(0.18))
                    .frame(width: 30, height: 30)
                Image(systemName: "terminal.fill")
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.accentInk)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("dsh mobile")
                    .font(Font.dshScaled(size: 17, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Text(app.hostInfo?.displayName ?? "dsh host")
                    .font(Font.dshScaled(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { collapsed = true }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(Font.dshScaled(size: 15, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.t("收起侧边栏"))
            .accessibilityIdentifier("pad.sidebar.collapse")
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var newSessionButton: some View {
        Button { startNewSession() } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus.bubble")
                    .font(Font.dshScaled(size: 15, weight: .medium))
                Text(L10n.t("新建会话"))
                    .font(Font.dshScaled(size: 14, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.floating))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Palette.line2, lineWidth: 0.7))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .accessibilityIdentifier("pad.sidebar.newSession")
    }

    private var navList: some View {
        VStack(spacing: 2) {
            navRow(.chat)
            navRow(.schedules)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    private func navRow(_ tab: MainTab) -> some View {
        let selected = app.mainTab == tab
        return Button { selectTab(tab) } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.sidebarSymbol)
                    .font(Font.dshScaled(size: 15, weight: selected ? .semibold : .regular))
                    .frame(width: 22)
                Text(tab.label)
                    .font(Font.dshScaled(size: 14, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? Palette.text : Palette.text.opacity(0.78))
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Palette.text.opacity(Palette.isDark ? 0.09 : 0.06) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(tab.label)
        .accessibilityIdentifier("pad.sidebar.tab.\(tab.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - session browser

    private var sessionBrowser: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(L10n.t("会话"))
                    .font(Font.dshScaled(size: 12, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Palette.muted)
                Text("\(totalSessions)")
                    .font(Font.dshScaled(size: 10.5, weight: .semibold))
                    .foregroundStyle(Palette.faint)
                Spacer(minLength: 0)
                if app.loadingSessions {
                    ProgressView().controlSize(.mini).tint(Palette.muted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)

            searchField
                .padding(.horizontal, 12)
                .padding(.bottom, 6)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if groups.isEmpty {
                        sidebarEmptyState
                    } else if visibleGroups.isEmpty {
                        Text(L10n.t("没有匹配的会话"))
                            .font(Font.dshScaled(size: 12.5))
                            .foregroundStyle(Palette.faint)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 26)
                    } else {
                        ForEach(visibleGroups) { g in groupSection(g) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 14)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await app.refreshMeta()
                await app.refreshSessions()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(Font.dshScaled(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.faint)
            TextField("", text: $searchText, prompt: Text(L10n.t("搜索会话…")).foregroundStyle(Palette.faint))
                .font(Font.dshScaled(size: 12.5))
                .foregroundStyle(Palette.text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .accessibilityIdentifier("pad.sidebar.search")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Font.dshScaled(size: 13))
                        .foregroundStyle(Palette.faint)
                        .frame(width: 22, height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("清除搜索"))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.surface.opacity(Palette.isDark ? 0.55 : 0.86)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Palette.line, lineWidth: 0.6))
    }

    private var sidebarEmptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(Font.dshScaled(size: 21, weight: .regular))
                .foregroundStyle(Palette.faint)
            Text(app.loadingSessions ? L10n.t("正在加载会话…") : L10n.t("还没有会话"))
                .font(Font.dshScaled(size: 12.5, weight: .medium))
                .foregroundStyle(Palette.muted)
            if !app.loadingSessions {
                Text(L10n.t("点击上方「新建会话」开始"))
                    .font(Font.dshScaled(size: 11))
                    .foregroundStyle(Palette.faint)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
        .padding(.bottom, 10)
    }

    private func groupSection(_ g: WorkspaceSessionGroup) -> some View {
        let isCollapsed = collapsedGroups.contains(g.id) && trimmedSearch.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                guard trimmedSearch.isEmpty else { return }
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isCollapsed { collapsedGroups.remove(g.id) } else { collapsedGroups.insert(g.id) }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(Font.dshScaled(size: 8.5, weight: .bold))
                        .foregroundStyle(Palette.faint)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        .frame(width: 10)
                    Image(systemName: g.isUngrouped ? "tray" : (isCollapsed ? "folder" : "folder.fill"))
                        .font(Font.dshScaled(size: 12, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 16)
                    Text(g.title)
                        .font(Font.dshScaled(size: 12.5, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                    Text("\(g.sessions.count)")
                        .font(Font.dshScaled(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(g.title)
            .accessibilityValue(isCollapsed ? "collapsed" : "expanded")
            .accessibilityIdentifier("pad.sidebar.group.\(g.id)")

            if !isCollapsed {
                ForEach(g.sessions) { s in sessionRow(s) }
            }
        }
    }

    private func sessionRow(_ s: Session) -> some View {
        let selected = app.mainTab == .chat && s.sessionId == app.sessionId
        let title = s.title.isEmpty ? L10n.t("未命名会话") : s.title
        return Button { selectSession(s) } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(s.pendingCount > 0
                          ? Palette.amber
                          : (s.isRunning ? Palette.accent : Palette.faint.opacity(0.55)))
                    .frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(Font.dshScaled(size: 13.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(Fmt.relative(s.updatedAt))
                            .font(Font.dshScaled(size: 10.5))
                            .foregroundStyle(Palette.faint)
                        if s.pendingCount > 0 {
                            Text(s.pendingQuestionOnly
                                 ? L10n.f("· 等待回答 %@", "\(s.pendingCount)")
                                 : L10n.f("· 待确认 %@", "\(s.pendingCount)"))
                                .font(Font.dshScaled(size: 10.5, weight: .semibold))
                                .foregroundStyle(Palette.amber)
                        } else if s.isRunning {
                            Text(L10n.t("· 运行中"))
                                .font(Font.dshScaled(size: 10.5, weight: .semibold))
                                .foregroundStyle(Palette.accentInk)
                        }
                    }
                }
                Spacer(minLength: 2)
                if s.isPinned {
                    Image(systemName: "pin.fill")
                        .font(Font.dshScaled(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.amber)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Palette.surface : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(selected ? Palette.line : Color.clear, lineWidth: 0.6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier("pad.sidebar.session.\(title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, 12)
            navRow(.settings)
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .padding(.bottom, 8)
        }
    }

    // MARK: - collapsed rail (56pt)

    private var rail: some View {
        VStack(spacing: 4) {
            railButton(symbol: "sidebar.left",
                       label: L10n.t("展开侧边栏"),
                       identifier: "pad.sidebar.expand",
                       selected: false) {
                withAnimation(.easeInOut(duration: 0.2)) { collapsed = false }
            }
            .padding(.top, 8)
            railButton(symbol: "plus.bubble",
                       label: L10n.t("新建会话"),
                       identifier: "pad.sidebar.newSession",
                       selected: false) { startNewSession() }
            railTabButton(.chat)
            railTabButton(.schedules)
            Spacer(minLength: 8)
            railTabButton(.settings)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func railTabButton(_ tab: MainTab) -> some View {
        let selected = app.mainTab == tab
        return railButton(symbol: tab.sidebarSymbol,
                          label: tab.label,
                          identifier: "pad.sidebar.tab.\(tab.rawValue)",
                          selected: selected) { selectTab(tab) }
    }

    private func railButton(symbol: String, label: String, identifier: String,
                            selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Font.dshScaled(size: 17, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Palette.text : Palette.muted)
                .frame(width: 36, height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Palette.text.opacity(Palette.isDark ? 0.09 : 0.06) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - navigation

    private func selectTab(_ tab: MainTab) {
        if app.route != nil {
            app.route = nil
            app.routeStack.removeAll()
        }
        app.showGroups = false
        app.settingsSubpage = nil
        app.mainTab = tab
    }

    private func startNewSession() {
        app.route = nil
        app.routeStack.removeAll()
        app.showGroups = false
        app.settingsSubpage = nil
        app.mainTab = .chat
        app.closeSession()
    }

    private func selectSession(_ s: Session) {
        if app.route != nil {
            app.route = nil
            app.routeStack.removeAll()
        }
        app.showGroups = false
        app.mainTab = .chat
        Task { await app.openSession(s.sessionId) }
    }
}

private extension MainTab {
    /// DSH desktop glyphs: new-chat bubble, clock-outline for automation, settings gear-outline.
    /// (The phone tab bar keeps its own filled icons; these are used only in the iPad sidebar.)
    var sidebarSymbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .schedules: return "clock"
        case .settings: return "gearshape"
        }
    }
}

/// Drag handle straddling the sidebar's trailing hairline. Invisible until hovered/dragged,
/// like DSH's column resizer, but with a generous hit target for both touch and pointer.
/// VoiceOver users can adjust the same width with increment / decrement.
struct PadSidebarResizeHandle: View {
    @Binding var width: Double
    let currentWidth: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat

    @State private var startWidth: CGFloat?
    @State private var hovering = false
    @State private var dragging = false

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, minWidth), maxWidth)
    }

    private var isActive: Bool { hovering || dragging }

    var body: some View {
        ZStack(alignment: .trailing) {
            Rectangle()
                .fill(isActive ? Palette.accent.opacity(0.7) : Palette.line2)
                .frame(width: isActive ? 2 : 1)
                .frame(maxHeight: .infinity, alignment: .trailing)
            Color.clear
        }
        .frame(width: 12)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if startWidth == nil {
                        startWidth = currentWidth
                        dragging = true
                    }
                    let next = clamped((startWidth ?? currentWidth) + value.translation.width)
                    if abs(CGFloat(width) - next) > 0.4 { width = Double(next) }
                }
                .onEnded { _ in
                    dragging = false
                    startWidth = nil
                    Haptics.soft()
                }
        )
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("调整侧边栏宽度"))
        .accessibilityValue("\(Int(width.rounded())) pt")
        .accessibilityIdentifier("pad.sidebar.resizer")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: width = Double(clamped(CGFloat(width) + 24))
            case .decrement: width = Double(clamped(CGFloat(width) - 24))
            @unknown default: break
            }
        }
    }
}
