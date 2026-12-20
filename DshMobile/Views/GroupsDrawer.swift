import SwiftUI

/// Left-side drawer: lists the dsh workspaces ("分组") with their path and the sessions
/// belonging to each group. Tapping a session opens it and closes the drawer.
struct GroupsDrawer: View {
    @EnvironmentObject var app: AppState
    /// Groups start collapsed so a long session list doesn't bury the group headers.
    @State private var expanded: Set<String> = []

    private struct SessionGroup: Identifiable {
        var id: String
        var title: String
        var path: String?
        var updatedAt: Double?
        var sessions: [Session]
    }

    private var groups: [SessionGroup] {
        let live = app.sessions.filter { !$0.isArchived }
        var used = Set<String>()
        var out: [SessionGroup] = []
        for w in app.workspaces {
            let ss = live.filter { s in
                if s.workspaceId == w.workspaceId { return true }
                if s.workspaceId == nil, let cwd = s.cwd, !cwd.isEmpty, cwd == w.path { return true }
                return false
            }
            ss.forEach { used.insert($0.sessionId) }
            out.append(SessionGroup(id: "ws:\(w.workspaceId)",
                                    title: w.displayTitle,
                                    path: w.path,
                                    updatedAt: w.updatedAt,
                                    sessions: ss.sorted { $0.updatedAt > $1.updatedAt }))
        }
        let rest = live.filter { !used.contains($0.sessionId) }
        if !rest.isEmpty {
            let byCwd = Dictionary(grouping: rest) { s in
                (s.cwd?.isEmpty == false) ? (s.cwd ?? "") : ""
            }
            let sorted = byCwd.sorted { ($0.value.map(\.updatedAt).max() ?? 0) > ($1.value.map(\.updatedAt).max() ?? 0) }
            for (cwd, list) in sorted {
                let title = cwd.isEmpty ? L10n.t("未分组") : PathUtil.baseName(cwd)
                out.append(SessionGroup(id: "cwd:\(cwd)",
                                        title: title,
                                        path: cwd.isEmpty ? nil : cwd,
                                        updatedAt: list.map(\.updatedAt).max(),
                                        sessions: list.sorted { $0.updatedAt > $1.updatedAt }))
            }
        }
        return out
    }

    private var totalSessions: Int {
        groups.reduce(0) { $0 + $1.sessions.count }
    }

    private var drawerWidth: CGFloat {
        min(max(UIScreen.main.bounds.width * 0.86, 280), 350)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(Palette.isDark ? 0.5 : 0.32)
                .ignoresSafeArea()
                .onTapGesture { app.showGroups = false }
                .accessibilityIdentifier("groups.backdrop")

            VStack(spacing: 0) {
                header
                Rectangle().fill(Palette.line).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if groups.isEmpty {
                            if app.loadingSessions {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small).tint(Palette.accentInk)
                                    Text(L10n.t("正在加载分组…")).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 30)
                            } else {
                                EmptyHint(icon: "square.stack.3d.up",
                                          title: L10n.t("暂无分组"),
                                          detail: L10n.t("在桌面端打开项目后，这里会显示工作区与其会话"))
                            }
                        } else {
                            ForEach(groups) { g in groupBlock(g) }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                }
                .refreshable {
                    await app.refreshMeta()
                    await app.refreshSessions()
                }
            }
            .frame(width: drawerWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Palette.bg)
            .overlay(alignment: .trailing) {
                Rectangle().fill(Palette.line2).frame(width: 1)
            }
            .transition(.move(edge: .leading))
        }
        .task {
            if app.workspaces.isEmpty { await app.refreshMeta() }
            await app.refreshSessions()
        }
    }

    // MARK: - header

    private var header: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Palette.accent.opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: "square.stack.3d.up.fill")
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.accentInk)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("分组与会话"))
                    .font(Font.dshScaled(size: 17, weight: .bold))
                    .foregroundStyle(Palette.text)
                Text(L10n.f("%@ 个分组 · %@ 个会话", "\(groups.count)", "\(totalSessions)"))
                    .font(Font.dshScaled(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                app.showGroups = false
                app.mainTab = .chat
                app.closeSession()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(Font.dshScaled(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.accentInk)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Palette.accent.opacity(0.14)))
                    .overlay(Circle().stroke(Palette.accent.opacity(0.3), lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.t("新建会话"))
            .accessibilityIdentifier("groups.newSession")

            Button {
                app.showGroups = false
            } label: {
                Image(systemName: "xmark")
                    .font(Font.dshScaled(size: 11, weight: .bold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Palette.surface2))
                    .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.t("关闭"))
            .accessibilityIdentifier("groups.close")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    // MARK: - group block

    private func groupBlock(_ g: SessionGroup) -> some View {
        let isOpen = expanded.contains(g.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isOpen { expanded.remove(g.id) } else { expanded.insert(g.id) }
                }
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill((g.path == nil ? Palette.muted : Palette.accent).opacity(0.14))
                            .frame(width: 30, height: 30)
                        Image(systemName: g.path == nil ? "tray.fill" : "folder.fill")
                            .font(Font.dshScaled(size: 12, weight: .semibold))
                            .foregroundStyle(g.path == nil ? Palette.muted : Palette.accentInk)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(g.title)
                                .font(Font.dshScaled(size: 14, weight: .semibold))
                                .foregroundStyle(Palette.text)
                                .lineLimit(1)
                            Text("\(g.sessions.count)")
                                .font(Font.dshScaled(size: 10.5, weight: .bold))
                                .foregroundStyle(Palette.muted)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Palette.surface2))
                        }
                        if let p = g.path, !p.isEmpty {
                            Text(p)
                                .font(Typo.mono(10.5))
                                .foregroundStyle(Palette.faint)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 4)
                    if let u = g.updatedAt {
                        Text(Fmt.relative(u)).font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                    }
                    Image(systemName: "chevron.right")
                        .font(Font.dshScaled(size: 10, weight: .bold))
                        .foregroundStyle(Palette.faint)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            // Identifier lives on the header button only: the outer card used to carry it, which
            // propagated down and replaced every child's own identifier (e.g. session rows).
            .accessibilityIdentifier("group.\(g.id)")
            .accessibilityLabel(g.title)
            .accessibilityValue(isOpen ? "expanded" : "collapsed")

            if isOpen {
                if g.sessions.isEmpty {
                    Rectangle().fill(Palette.line).frame(height: 0.7).padding(.horizontal, 11)
                    Text(L10n.t("这个分组下还没有会话"))
                        .font(Font.dshScaled(size: 11.5))
                        .foregroundStyle(Palette.faint)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Rectangle().fill(Palette.line).frame(height: 0.7).padding(.horizontal, 11)
                    ForEach(Array(g.sessions.enumerated()), id: \.element.sessionId) { idx, s in
                        sessionRow(s)
                        if idx < g.sessions.count - 1 {
                            Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 0.6).padding(.leading, 30).padding(.trailing, 11)
                        }
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.line, lineWidth: 1))
    }

    private func sessionRow(_ s: Session) -> some View {
        Button {
            app.showGroups = false
            Task { await app.openSession(s.sessionId) }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(s.pendingCount > 0 ? Palette.amber : (s.isRunning ? Palette.accent : Palette.faint.opacity(0.6)))
                    .frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title.isEmpty ? L10n.t("未命名会话") : s.title)
                        .font(Font.dshScaled(size: 13, weight: s.sessionId == app.sessionId ? .bold : .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(Fmt.relative(s.updatedAt)).font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                        if s.pendingCount > 0 {
                            Text(L10n.f("· 待确认 %@", "\(s.pendingCount)")).font(Font.dshScaled(size: 10.5, weight: .semibold)).foregroundStyle(Palette.amber)
                        } else if s.isRunning {
                            Text(L10n.t("· 运行中")).font(Font.dshScaled(size: 10.5, weight: .semibold)).foregroundStyle(Palette.accentInk)
                        }
                    }
                }
                Spacer(minLength: 4)
                if s.sessionId == app.sessionId {
                    Pill(text: L10n.t("当前"), tone: .accent)
                }
                Image(systemName: "chevron.right")
                    .font(Font.dshScaled(size: 9, weight: .bold))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(s.title.isEmpty ? L10n.t("未命名会话") : s.title)
        .accessibilityIdentifier("group.session.\(s.title.isEmpty ? "untitled" : s.title)")
    }
}
