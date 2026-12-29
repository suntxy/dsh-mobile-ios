import SwiftUI

/// 02 · 主页：一句输入直启新会话 + 进行中卡片 + 最近会话（搜索 / 重命名 / 归档）。
struct HomeView: View {
    @EnvironmentObject var app: AppState
    @State private var draft = ""
    @State private var creating = false
    @State private var searchText = ""
    @State private var showArchived = false
    @State private var renameTarget: Session?
    @FocusState private var composerFocused: Bool

    // MARK: - derived

    private var canInput: Bool {
        guard let m = app.me else { return true }
        return !m.isReadOnly && (m.permissions?.allowInput ?? true)
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmit: Bool { !trimmedDraft.isEmpty && !creating && canInput }

    private var workspaceId: String? {
        let saved = app.store.lastWorkspaceId
        if !saved.isEmpty, app.workspaces.contains(where: { $0.workspaceId == saved }) { return saved }
        return app.workspaces.first?.workspaceId
    }

    private var workspaceTitle: String {
        guard let id = workspaceId, let w = app.workspaces.first(where: { $0.workspaceId == id }) else { return L10n.t("默认工作区") }
        return w.displayTitle
    }

    private var selectedModel: SessionModel? {
        let key = app.store.lastModelKey
        if !key.isEmpty {
            for g in app.models?.groups ?? [] {
                for m in g.models ?? [] where "\(g.id)/\(m.id)" == key {
                    return SessionModel(provider: g.id, model: m.id, reasoningEffort: nil)
                }
            }
        }
        if let d = app.models?.default { return d }
        if let g = app.models?.groups?.first, let m = g.models?.first {
            return SessionModel(provider: g.id, model: m.id, reasoningEffort: nil)
        }
        return nil
    }

    private var activeSessions: [Session] {
        app.sessions.filter { $0.isRunning || $0.pendingCount > 0 }
    }

    private var recentSessions: [Session] {
        app.sessions.filter { !($0.isRunning || $0.pendingCount > 0) }
    }

    private var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: - body

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    composerCard
                    if !PadLayout.isPad { searchBar }
                    if let err = app.listError {
                        ErrorBanner(text: err) { Task { await app.refreshSessions() } }
                    }
                    if !activeSessions.isEmpty { activeSection }
                    if PadLayout.isPad {
                        if activeSessions.isEmpty { padWelcome }
                    } else {
                        recentSection
                    }
                    if !PadLayout.isPad || !app.archivedSessions.isEmpty { archivedSection }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await app.refreshSessions() }
        }
        .frame(maxWidth: PadLayout.pageMaxWidth)
        .background(Palette.bg.ignoresSafeArea())
        .task {
            if app.workspaces.isEmpty || app.models == nil { await app.refreshMeta() }
        }
        .task(id: searchText) {
            if searchText.isEmpty && app.searchQuery.isEmpty { return }
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return }
            await app.search(searchText)
        }
        .onChange(of: app.searchQuery) { _, q in
            if q.isEmpty && !searchText.isEmpty { searchText = "" }
        }
        .sheet(item: $renameTarget) { s in
            RenameSheet(session: s).environmentObject(app)
        }
    }

    // MARK: - top bar

    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            if !PadLayout.isPad {
                Button {
                    app.showGroups = true
                } label: {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(Font.dshScaled(size: 13.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Palette.floating))
                        .overlay(Circle().stroke(Palette.line, lineWidth: 0.6))
                        .shadow(color: Palette.shadow.opacity(0.9), radius: 9, y: 2)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(L10n.t("分组与会话"))
                .accessibilityIdentifier("home.groups")
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(L10n.t("会话")).font(Font.dshScaled(size: 26, weight: .bold)).foregroundStyle(Palette.text)
                    if app.hostInfo?.isMock ?? false { Pill(text: "MOCK", tone: .neutral) }
                }
                HStack(spacing: 5) {
                    Text(app.hostInfo?.displayName ?? "dsh host")
                        .font(Font.dshScaled(size: 12, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                    if let v = app.hostInfo?.dshVersion, !v.isEmpty {
                        Text("· dsh \(v)").font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)
            ConnCapsule()
            if !PadLayout.isPad {
                Button {
                    app.mainTab = .settings
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(Font.dshScaled(size: 13.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Palette.floating))
                        .overlay(Circle().stroke(Palette.line, lineWidth: 0.6))
                        .shadow(color: Palette.shadow.opacity(0.9), radius: 9, y: 2)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(L10n.t("设置"))
                .accessibilityIdentifier("home.settings")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    /// iPad: sessions live in the persistent left sidebar, so the Home surface becomes a
    /// quiet new-session page (composer + guidance) like DSH's blank-session panel.
    private var padWelcome: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(Font.dshScaled(size: 24, weight: .regular))
                .foregroundStyle(Palette.faint)
            Text(L10n.t("从左侧选择会话，或直接输入开始新会话"))
                .font(Font.dshScaled(size: 13, weight: .medium))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 46)
        .padding(.horizontal, 20)
    }

    // MARK: - composer

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("", text: $draft, prompt: Text(L10n.t("交给 dsh 做点什么…")).foregroundStyle(Palette.muted), axis: .vertical)
                .lineLimit(1...5)
                .font(Font.dshScaled(size: 16))
                .foregroundStyle(Palette.text)
                .focused($composerFocused)
                .submitLabel(.send)
                .onSubmit { submit() }
                .disabled(!canInput)
                .padding(.top, 2)
                .accessibilityIdentifier("home.input")
            HStack(spacing: 8) {
                Menu { workspaceMenu } label: { contextChip(icon: "folder", text: workspaceTitle) }
                    .disabled(app.workspaces.isEmpty)
                Menu { modelMenu } label: { contextChip(icon: "cpu", text: selectedModel.map { app.modelDisplayName(provider: $0.provider, model: $0.model) } ?? L10n.t("默认模型")) }
                    .accessibilityIdentifier("home.model")
                Spacer(minLength: 4)
                Button {
                    submit()
                } label: {
                    ZStack {
                        Circle().fill(canSubmit ? Palette.accent : Palette.surface3)
                        if creating {
                            ProgressView().controlSize(.mini).tint(Palette.onAccent)
                        } else {
                            Image(systemName: canInput ? "arrow.up" : "lock.fill")
                                .font(Font.dshScaled(size: 14, weight: .bold))
                                .foregroundStyle(canSubmit ? Palette.onAccent : Palette.faint)
                        }
                    }
                    .frame(width: 34, height: 34)
                }
                .buttonStyle(PressableStyle())
                .disabled(!canSubmit)
                .accessibilityLabel(L10n.t("新建会话并发送"))
                .accessibilityIdentifier("home.send")
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Palette.floating))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(composerFocused ? Palette.accent.opacity(0.32) : Palette.line, lineWidth: composerFocused ? 1 : 0.6)
        )
        .shadow(color: Palette.shadow, radius: 16, y: 5)
    }

    private func contextChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(Font.dshScaled(size: 10, weight: .semibold))
            Text(text).font(Font.dshScaled(size: 12, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(Font.dshScaled(size: 8, weight: .bold)).opacity(0.55)
        }
        .foregroundStyle(Palette.muted)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Capsule().fill(Palette.surface2))
    }

    @ViewBuilder
    private var workspaceMenu: some View {
        if app.workspaces.isEmpty {
            Text(L10n.t("暂无可用工作区"))
        }
        ForEach(app.workspaces) { w in
            Button {
                app.store.lastWorkspaceId = w.workspaceId
            } label: {
                if w.workspaceId == workspaceId {
                    Label(w.displayTitle, systemImage: "checkmark.circle.fill")
                } else {
                    Label(w.displayTitle, systemImage: "folder")
                }
            }
        }
    }

    @ViewBuilder
    private var modelMenu: some View {
        if let d = app.models?.default {
            Button {
                // Follow the host default dynamically; an explicit pick below pins lastModelKey.
                app.store.lastModelKey = ""
            } label: {
                Label(L10n.f("默认 · %@", app.modelDisplayName(provider: d.provider, model: d.model)), systemImage: "sparkles")
            }
        }
        ForEach(app.models?.groups ?? []) { g in
            Section(g.name ?? g.id) {
                ForEach(g.models ?? []) { m in
                    Button {
                        app.store.lastModelKey = "\(g.id)/\(m.id)"
                    } label: {
                        if selectedModel?.provider == g.id && selectedModel?.model == m.id {
                            Label(m.displayName, systemImage: "checkmark.circle.fill")
                        } else {
                            Label(m.displayName, systemImage: "cpu")
                        }
                    }
                }
            }
        }
    }

    private func submit() {
        let text = trimmedDraft
        guard !text.isEmpty, !creating else { return }
        guard canInput else {
            app.toast(app.isReadOnly ? L10n.t("只读模式 · 仅可查看") : L10n.t("设备权限不足，不能发送指令"), tone: .amber)
            return
        }
        creating = true
        let ws = workspaceId
        let model = selectedModel
        Task {
            let ok = await app.createSessionAndOpen(text: text, workspaceId: ws, model: model)
            creating = false
            if ok {
                draft = ""
                composerFocused = false
            }
        }
    }

    // MARK: - search

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.faint)
            TextField("", text: $searchText, prompt: Text(L10n.t("搜索会话标题与内容")).foregroundStyle(Palette.faint))
                .font(Font.dshScaled(size: 13))
                .foregroundStyle(Palette.text)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityIdentifier("home.search")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").font(Font.dshScaled(size: 14)).foregroundStyle(Palette.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("清除搜索"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface2))
    }

    // MARK: - sections

    @ViewBuilder
    private var activeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("进行中"), trailing: "\(activeSessions.count)")
            ForEach(activeSessions) { s in
                ActiveSessionCard(session: s)
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: isSearching ? L10n.t("搜索结果") : L10n.t("最近"), trailing: "\(recentSessions.count)")
            if app.loadingSessions && app.sessions.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(Palette.accentInk)
                    Text(L10n.t("正在加载会话…")).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else if recentSessions.isEmpty {
                if isSearching {
                    EmptyHint(icon: "magnifyingglass", title: L10n.t("没有匹配的会话"), detail: L10n.t("换个关键词，或清除搜索查看全部"))
                } else if activeSessions.isEmpty {
                    EmptyHint(icon: "bubble.left.and.bubble.right", title: L10n.t("还没有会话"), detail: L10n.t("在上方输入一句话，立即开始第一轮对话"))
                }
            } else {
                ForEach(recentSessions) { s in
                    SessionRow(session: s, onRename: { renameTarget = s }, onArchive: {
                        Task { await app.archiveSession(s.sessionId, archived: true) }
                    }, onPin: {
                        Task { await app.setSessionPinned(s.sessionId, pinned: !s.isPinned) }
                    })
                }
            }
        }
    }

    @ViewBuilder
    private var archivedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showArchived.toggle() }
                if showArchived { Task { await app.loadArchived() } }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "archivebox").font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.faint)
                    Text(L10n.t("已归档")).font(Font.dshScaled(size: 12, weight: .semibold)).tracking(0.6).foregroundStyle(Palette.faint)
                    Text("\(app.archivedSessions.count)").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.muted)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Palette.surface2))
                    Spacer()
                    Image(systemName: showArchived ? "chevron.up" : "chevron.down").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.faint)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())

            if showArchived {
                if app.archivedSessions.isEmpty {
                    EmptyHint(icon: "archivebox", title: L10n.t("没有已归档的会话"))
                } else {
                    ForEach(app.archivedSessions) { s in
                        ArchivedRow(session: s)
                    }
                }
            }
        }
        .padding(.top, 6)
    }
}

// MARK: - Active session card

struct ActiveSessionCard: View {
    @EnvironmentObject var app: AppState
    let session: Session

    private var workspaceLabel: String? {
        if let wid = session.workspaceId, let w = app.workspaces.first(where: { $0.workspaceId == wid }) { return w.displayTitle }
        if let cwd = session.cwd, !cwd.isEmpty { return PathUtil.baseName(cwd) }
        return nil
    }

    var body: some View {
        Button {
            Task { await app.openSession(session.sessionId) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if session.pendingCount > 0 {
                        Pill(text: session.pendingQuestionOnly
                             ? L10n.f("等待回答 · %@", "\(session.pendingCount)")
                             : L10n.f("等待确认 · %@", "\(session.pendingCount)"),
                             tone: .amber,
                             icon: session.pendingQuestionOnly ? "questionmark.bubble.fill" : "shield.fill",
                             filled: true)
                    } else {
                        Pill(text: L10n.t("运行中"), tone: .accent, icon: "bolt.fill", filled: true)
                    }
                    if let badge = permissionBadgeText(app: app, session: session) {
                        Pill(text: badge, tone: permissionPillTone(session.permissionPreset), icon: permissionPillIcon(session.permissionPreset))
                    }
                    Spacer(minLength: 4)
                    if session.isPinned {
                        Image(systemName: "pin.fill").font(Font.dshScaled(size: 9.5, weight: .semibold)).foregroundStyle(Palette.amber)
                    }
                    Text(Fmt.relative(session.updatedAt)).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }
                Text(session.title.isEmpty ? L10n.t("未命名会话") : session.title)
                    .font(Font.dshScaled(size: 16.5, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                if let p = session.lastMessagePreview ?? session.snippet, !p.isEmpty {
                    Text(p).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted).lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let ws = workspaceLabel {
                        Label(ws, systemImage: "folder")
                            .font(Font.dshScaled(size: 11, weight: .medium))
                            .foregroundStyle(Palette.faint)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.faint)
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(session.pendingCount > 0 ? Palette.amber.opacity(0.32) : Palette.line, lineWidth: session.pendingCount > 0 ? 1 : 0.6)
            )
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("home.active.\(session.sessionId)")
    }
}

// MARK: - Session row

struct SessionRow: View {
    @EnvironmentObject var app: AppState
    let session: Session
    var onRename: () -> Void
    var onArchive: () -> Void
    var onPin: () -> Void

    private var previewText: String? {
        let t = session.lastMessagePreview ?? session.snippet ?? ""
        return t.isEmpty ? nil : t
    }

    private var iconTone: Tone {
        if session.pendingCount > 0 { return .amber }
        if session.isRunning { return .accent }
        return .neutral
    }

    private var iconName: String {
        if session.pendingCount > 0 { return session.pendingQuestionOnly ? "questionmark.bubble.fill" : "shield.fill" }
        if session.isRunning { return "bolt.horizontal.fill" }
        return "checkmark"
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await app.openSession(session.sessionId) }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(iconTone.bg).frame(width: 30, height: 30)
                        Image(systemName: iconName).font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(iconTone.color)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(session.title.isEmpty ? L10n.t("未命名会话") : session.title)
                                .font(Font.dshScaled(size: 14.5, weight: .semibold))
                                .foregroundStyle(Palette.text)
                                .lineLimit(1)
                            if session.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(Font.dshScaled(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Palette.amber)
                                    .accessibilityLabel(L10n.t("已置顶"))
                                    .accessibilityIdentifier("home.pinned.\(session.sessionId)")
                            }
                        }
                        if let p = previewText {
                            Text(p).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
                        }
                        HStack(spacing: 5) {
                            Text(Fmt.relative(session.updatedAt)).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                            if let m = session.model?.model, !m.isEmpty {
                                Text("· \(m)").font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())

            if !session.isArchived, let badge = permissionBadgeText(app: app, session: session) {
                Pill(text: badge, tone: permissionPillTone(session.permissionPreset), icon: permissionPillIcon(session.permissionPreset))
            }
            if session.pendingCount > 0 {
                Pill(text: session.pendingQuestionOnly
                     ? L10n.f("等待回答 %@", "\(session.pendingCount)")
                     : L10n.f("待确认 %@", "\(session.pendingCount)"),
                     tone: .amber,
                     icon: session.pendingQuestionOnly ? "questionmark.bubble.fill" : "shield.fill")
            }
            Menu {
                Button { Task { await app.openSession(session.sessionId) } } label: { Label(L10n.t("打开"), systemImage: "arrow.up.right.square") }
                Button { onPin() } label: {
                    Label(session.isPinned ? L10n.t("取消置顶") : L10n.t("置顶会话"),
                          systemImage: session.isPinned ? "pin.slash" : "pin")
                }
                Button { onRename() } label: { Label(L10n.t("重命名"), systemImage: "pencil") }
                Button { onArchive() } label: { Label(L10n.t("归档"), systemImage: "archivebox") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 26, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface))
        .contextMenu {
            Button { onPin() } label: {
                Label(session.isPinned ? L10n.t("取消置顶") : L10n.t("置顶会话"),
                      systemImage: session.isPinned ? "pin.slash" : "pin")
            }
            Button { onRename() } label: { Label(L10n.t("重命名"), systemImage: "pencil") }
            Button { onArchive() } label: { Label(L10n.t("归档"), systemImage: "archivebox") }
        }
    }
}

// MARK: - Archived row

struct ArchivedRow: View {
    @EnvironmentObject var app: AppState
    let session: Session

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task { await app.openSession(session.sessionId) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title.isEmpty ? L10n.t("未命名会话") : session.title)
                        .font(Font.dshScaled(size: 14, weight: .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(Fmt.clock(session.updatedAt)).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            Button {
                Task { await app.archiveSession(session.sessionId, archived: false) }
            } label: {
                Text(L10n.t("恢复")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(Palette.accent.opacity(0.14)))
                    .overlay(Capsule().stroke(Palette.accent.opacity(0.35), lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.surface.opacity(0.55)))
    }
}

// MARK: - Rename sheet

struct RenameSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let session: Session
    @State private var title: String
    @State private var saving = false

    init(session: Session) {
        self.session = session
        _title = State(initialValue: session.title)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Palette.bg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    TextField("", text: $title, prompt: Text(L10n.t("会话标题")).foregroundStyle(Palette.faint))
                        .font(Font.dshScaled(size: 15))
                        .foregroundStyle(Palette.text)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.line2, lineWidth: 0.8))
                        .submitLabel(.done)
                        .onSubmit { save() }
                    Text(L10n.t("仅修改标题，不会影响会话内容")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
                    PrimaryButton(title: L10n.t("保存"), icon: "checkmark", enabled: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, loading: saving) {
                        save()
                    }
                    Spacer(minLength: 0)
                }
                .padding(18)
            }
            .navigationTitle(L10n.t("重命名会话"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }.foregroundStyle(Palette.muted)
                }
            }
            .toolbarBackground(Palette.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .presentationDetents([.height(230)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
    }

    private func save() {
        guard !saving else { return }
        saving = true
        let t = title
        let sid = session.sessionId
        Task {
            let ok = await app.renameSession(sid, title: t)
            saving = false
            if ok { dismiss() }
        }
    }
}


// MARK: - permission badge (dsh preset label)

@MainActor
private func permissionBadgeText(app: AppState, session: Session) -> String? {
    guard let preset = session.permissionPreset, !preset.isEmpty, preset != "workspace-write" else { return nil }
    return app.permissionLabel(for: preset)
}

private func permissionPillTone(_ value: String?) -> Tone {
    switch value ?? "" {
    case "read-only": return .amber
    case "danger-full-access": return .red
    case "auto": return .purple
    case "workspace-write": return .accent
    default: return .neutral
    }
}

private func permissionPillIcon(_ value: String?) -> String {
    switch value ?? "" {
    case "read-only": return "eye"
    case "danger-full-access": return "bolt.fill"
    case "auto": return "wand.and.stars"
    default: return "checkmark.shield.fill"
    }
}
