import Foundation

/// One group in the left-side workspace drawer.
///
/// Mirrors dsh's Workspace browser (`dsh-client-ui-workspace/src/client/tree.ts`):
/// a group per Workspace in host order, then one shared 「未分组」 bucket for every
/// visible session that is not in any Workspace's `sessionIds` ledger.
struct WorkspaceSessionGroup: Identifiable, Equatable {
    var id: String
    var title: String
    var path: String?
    var updatedAt: Double?
    var sessions: [Session]
    var isUngrouped: Bool = false
}

enum WorkspaceGrouping {
    /// Browser key dsh uses for the bucket outside every Workspace (`UNGROUPED_KEY`).
    static let ungroupedId = "ungrouped"

    /// Build the drawer groups exactly the way dsh's workspace browser does.
    ///
    /// - Membership comes from `Workspace.sessionIds` (dsh's authoritative ledger).
    ///   It is never guessed from `cwd` or from a workspace's path: in dsh an
    ///   independent session whose cwd happens to match a workspace still belongs
    ///   to 未分组 until it is attached to that workspace.
    /// - Sessions outside every ledger fall into one 未分组 group (not one group
    ///   per cwd), placed after the workspace groups.
    /// - Visibility follows dsh: archived rows are hidden by default, and blank
    ///   "新会话" rows are hidden except for the currently selected one.
    /// - Workspaces keep the host's order; sessions inside a group are newest first
    ///   (dsh's default `updated` order).
    ///
    /// Older gateways (< 0.4.8) do not send `sessionIds`. For those, membership
    /// falls back to `Session.workspaceId`, which dsh derives from the same ledger —
    /// still never to cwd.
    static func groups(
        workspaces: [Workspace],
        sessions: [Session],
        currentSessionId: String? = nil
    ) -> [WorkspaceSessionGroup] {
        let visible = sessions.filter { s in
            if s.isArchived { return false }
            if s.blank == true, s.sessionId != currentSessionId { return false }
            return true
        }
        let byId = Dictionary(visible.map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first })
        var accounted = Set<String>()
        var out: [WorkspaceSessionGroup] = []

        for workspace in workspaces {
            let members: [Session]
            if let ledger = workspace.sessionIds {
                ledger.forEach { accounted.insert($0) }
                members = ledger.compactMap { byId[$0] }
            } else {
                members = visible.filter { $0.workspaceId == workspace.workspaceId }
                members.forEach { accounted.insert($0.sessionId) }
            }
            out.append(WorkspaceSessionGroup(
                id: "ws:\(workspace.workspaceId)",
                title: workspace.displayTitle,
                path: workspace.path,
                updatedAt: workspace.updatedAt,
                sessions: sortedByRecency(members, currentSessionId: currentSessionId)))
        }

        let strays = visible.filter { !accounted.contains($0.sessionId) }
        if !strays.isEmpty {
            out.append(WorkspaceSessionGroup(
                id: ungroupedId,
                title: L10n.t("未分组"),
                path: nil,
                updatedAt: strays.map(\.updatedAt).max(),
                sessions: sortedByRecency(strays, currentSessionId: currentSessionId),
                isUngrouped: true))
        }
        return out
    }

    /// dsh's default `updated` order, with the selected provisional blank session
    /// pinned first (`pinCurrentBlank` in dsh's tree.ts).
    private static func sortedByRecency(_ sessions: [Session], currentSessionId: String?) -> [Session] {
        // dsh's tree.ts `sectionMembers`: the selected blank row first, then pinned
        // rows (registry-global pin set), then the remaining rows by recency.
        var sorted = sessions.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.sessionId < b.sessionId
        }
        if let currentSessionId,
           let idx = sorted.firstIndex(where: { $0.sessionId == currentSessionId }),
           sorted[idx].blank == true {
            let current = sorted.remove(at: idx)
            sorted.insert(current, at: 0)
        }
        return sorted
    }
}
