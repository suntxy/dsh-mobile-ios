import SwiftUI

/// Left-side drawer: lists the dsh workspaces ("分组") with their path and the sessions
/// belonging to each group. Tapping a session opens it and closes the drawer.
struct GroupsDrawer: View {
    @EnvironmentObject var app: AppState
    /// Groups start collapsed so a long session list doesn't bury the group headers.
    @State private var expanded: Set<String> = []

    /// Same derivation as dsh's Workspace browser: one group per workspace ledger,
    /// then the single 「未分组」 bucket for sessions outside every ledger. No cwd guessing.
    private var groups: [WorkspaceSessionGroup] {
        WorkspaceGrouping.groups(workspaces: app.workspaces,
                                 sessions: app.sessions,
                                 currentSessionId: app.sessionId)
    }

    private var totalSessions: Int {
        groups.reduce(0) { $0 + $1.sessions.count }
    }

    private var drawerWidth: CGFloat {
        min(max(UIScreen.main.bounds.width * 0.86, 280), PadLayout.isPad ? 390 : 350)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(Palette.isDark ? 0.5 : 0.24)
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
            // Workspace membership is dsh's sessionIds ledger; reload both sides every
            // time the drawer opens so the grouping matches the host right now.
            await app.refreshMeta()
            await app.refreshSessions()
        }
    }

    // MARK: - header

    private var header: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Palette.surface2)
                    .frame(width: 36, height: 36)
                Image(systemName: "square.stack.3d.up.fill")
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.muted)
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
                Image(systemName: "plus")
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Palette.floating))
                    .overlay(Circle().stroke(Palette.line, lineWidth: 0.6))
                    .shadow(color: Palette.shadow.opacity(0.9), radius: 8, y: 2)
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
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Palette.floating))
                    .overlay(Circle().stroke(Palette.line, lineWidth: 0.6))
                    .shadow(color: Palette.shadow.opacity(0.9), radius: 8, y: 2)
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

    private func groupBlock(_ g: WorkspaceSessionGroup) -> some View {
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
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface))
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
                            Text(s.pendingQuestionOnly
                                 ? L10n.f("· 等待回答 %@", "\(s.pendingCount)")
                                 : L10n.f("· 待确认 %@", "\(s.pendingCount)"))
                                .font(Font.dshScaled(size: 10.5, weight: .semibold)).foregroundStyle(Palette.amber)
                        } else if s.isRunning {
                            Text(L10n.t("· 运行中")).font(Font.dshScaled(size: 10.5, weight: .semibold)).foregroundStyle(Palette.accentInk)
                        }
                    }
                }
                Spacer(minLength: 4)
                if s.isPinned {
                    Image(systemName: "pin.fill")
                        .font(Font.dshScaled(size: 9.5, weight: .semibold))
                        .foregroundStyle(Palette.amber)
                        .accessibilityLabel(L10n.t("已置顶"))
                }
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
