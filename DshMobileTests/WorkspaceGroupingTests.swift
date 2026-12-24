import XCTest
@testable import DshMobile

final class WorkspaceGroupingTests: XCTestCase {
    private func makeSession(
        _ id: String,
        updatedAt: Double,
        cwd: String? = nil,
        workspaceId: String? = nil,
        blank: Bool? = nil,
        archived: Bool? = nil,
        pinned: Bool? = nil
    ) -> Session {
        Session(sessionId: id, title: id, updatedAt: updatedAt, blank: blank,
                cwd: cwd, workspaceId: workspaceId, archived: archived, pinned: pinned)
    }

    func testPinnedSessionsLeadTheirGroupWhileCurrentBlankStaysFirst() {
        let ws = makeWorkspace("ws-a", path: "/repo/a", updatedAt: 10, sessionIds: ["old-pin", "newest", "middle", "blank"])
        let sessions = [
            makeSession("old-pin", updatedAt: 5, pinned: true),
            makeSession("newest", updatedAt: 30),
            makeSession("middle", updatedAt: 20),
            makeSession("blank", updatedAt: 1, blank: true),
        ]
        let groups = WorkspaceGrouping.groups(workspaces: [ws], sessions: sessions, currentSessionId: "blank")
        XCTAssertEqual(groups[0].sessions.map(\.sessionId), ["blank", "old-pin", "newest", "middle"],
                       "current blank first, then pinned rows, then unpinned by recency")
        XCTAssertTrue(groups[0].sessions[1].isPinned)
    }

    private func makeWorkspace(
        _ id: String,
        path: String,
        updatedAt: Double,
        sessionIds: [String]?
    ) -> Workspace {
        Workspace(workspaceId: id, path: path, title: id, updatedAt: updatedAt, sessionIds: sessionIds)
    }

    /// The user-reported case: independent sessions with different cwds are spread over
    /// many cwd-named groups in the app, while dsh shows one shared 「未分组」 bucket.
    func testAllIndependentSessionsShareOneUngroupedBucket() {
        let ws = makeWorkspace("ws-a", path: "/repo/a", updatedAt: 10, sessionIds: ["member"])
        let sessions = [
            makeSession("member", updatedAt: 5, cwd: "/repo/a", workspaceId: "ws-a"),
            makeSession("stray-one", updatedAt: 30, cwd: "/repo/one", workspaceId: nil),
            makeSession("stray-two", updatedAt: 20, cwd: "/repo/two", workspaceId: nil),
            makeSession("stray-three", updatedAt: 25, cwd: nil, workspaceId: nil),
        ]

        let groups = WorkspaceGrouping.groups(workspaces: [ws], sessions: sessions)

        XCTAssertEqual(groups.map(\.id), ["ws:ws-a", "ungrouped"])
        XCTAssertEqual(groups[0].sessions.map(\.sessionId), ["member"])
        XCTAssertEqual(groups[1].title, L10n.t("未分组"))
        XCTAssertTrue(groups[1].isUngrouped)
        XCTAssertNil(groups[1].path, "the ungrouped bucket has no workspace path")
        XCTAssertEqual(groups[1].sessions.map(\.sessionId), ["stray-one", "stray-three", "stray-two"],
                       "ungrouped sessions are newest first, regardless of cwd")
        XCTAssertEqual(groups[1].updatedAt, 30)
    }

    /// dsh membership is the workspace.sessionIds ledger — not "session.workspaceId is empty
    /// and its cwd happens to equal the workspace path".
    func testMembershipUsesSessionIdsLedgerNotCwdOrPerSessionWorkspaceId() {
        let ws = makeWorkspace("ws-a", path: "/repo/a", updatedAt: 10, sessionIds: ["member"])
        let sessions = [
            makeSession("member", updatedAt: 5, cwd: "/repo/a", workspaceId: "ws-a"),
            // Same cwd as the workspace but not in its ledger: dsh keeps it 未分组.
            makeSession("loose-same-cwd", updatedAt: 7, cwd: "/repo/a", workspaceId: nil),
            // A stale/odd per-session field must not override the authoritative ledger.
            makeSession("loose-claims-ws", updatedAt: 8, cwd: "/repo/a", workspaceId: "ws-a"),
        ]

        let groups = WorkspaceGrouping.groups(workspaces: [ws], sessions: sessions)

        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].sessions.map(\.sessionId), ["member"])
        XCTAssertEqual(groups[1].sessions.map(\.sessionId), ["loose-claims-ws", "loose-same-cwd"])
    }

    func testWorkspaceOrderAndEmptyWorkspacesFollowHost() {
        let workspaces = [
            makeWorkspace("ws-empty", path: "/repo/empty", updatedAt: 3, sessionIds: []),
            makeWorkspace("ws-b", path: "/repo/b", updatedAt: 1, sessionIds: ["b1", "b2"]),
        ]
        let sessions = [
            makeSession("b1", updatedAt: 10, cwd: "/repo/b", workspaceId: "ws-b"),
            makeSession("b2", updatedAt: 20, cwd: "/repo/b", workspaceId: "ws-b"),
        ]

        let groups = WorkspaceGrouping.groups(workspaces: workspaces, sessions: sessions)

        XCTAssertEqual(groups.map(\.id), ["ws:ws-empty", "ws:ws-b"])
        XCTAssertTrue(groups[0].sessions.isEmpty)
        XCTAssertEqual(groups[0].path, "/repo/empty")
        XCTAssertEqual(groups[1].sessions.map(\.sessionId), ["b2", "b1"])
        XCTAssertNil(groups.last?.isUngrouped == true ? groups.last : nil, "no empty ungrouped group")
    }

    /// Gateways before 0.4.8 do not send sessionIds: fall back to the per-session workspaceId
    /// (which dsh derives from the same ledger) and STILL never split strays by cwd.
    func testOlderGatewayWithoutLedgerFallsBackToWorkspaceIdAndStillUngroups() {
        let ws = makeWorkspace("ws-a", path: "/repo/a", updatedAt: 10, sessionIds: nil)
        let sessions = [
            makeSession("member", updatedAt: 5, cwd: "/repo/a", workspaceId: "ws-a"),
            makeSession("stray-one", updatedAt: 30, cwd: "/repo/one", workspaceId: nil),
            makeSession("stray-two", updatedAt: 20, cwd: "/repo/a", workspaceId: nil),
        ]

        let groups = WorkspaceGrouping.groups(workspaces: [ws], sessions: sessions)

        XCTAssertEqual(groups.map(\.id), ["ws:ws-a", "ungrouped"])
        XCTAssertEqual(groups[0].sessions.map(\.sessionId), ["member"])
        XCTAssertEqual(groups[1].sessions.map(\.sessionId), ["stray-one", "stray-two"])
    }

    func testArchivedHiddenAndBlankOnlyVisibleWhenCurrent() {
        let ws = makeWorkspace("ws-a", path: "/repo/a", updatedAt: 10, sessionIds: ["real", "blank-member", "archived"])
        let sessions = [
            makeSession("real", updatedAt: 5, cwd: "/repo/a", workspaceId: "ws-a"),
            makeSession("blank-member", updatedAt: 6, cwd: "/repo/a", workspaceId: "ws-a", blank: true),
            makeSession("archived", updatedAt: 7, cwd: "/repo/a", workspaceId: "ws-a", archived: true),
            makeSession("blank-stray", updatedAt: 8, cwd: "/tmp/x", workspaceId: nil, blank: true),
            makeSession("stray", updatedAt: 9, cwd: "/tmp/y", workspaceId: nil),
        ]

        var groups = WorkspaceGrouping.groups(workspaces: [ws], sessions: sessions)
        XCTAssertEqual(groups[0].sessions.map(\.sessionId), ["real"])
        XCTAssertEqual(groups[1].sessions.map(\.sessionId), ["stray"])

        // The selected provisional New Session stays visible (dsh pins it in its group).
        groups = WorkspaceGrouping.groups(workspaces: [ws], sessions: sessions, currentSessionId: "blank-member")
        XCTAssertEqual(groups[0].sessions.map(\.sessionId), ["blank-member", "real"])
        XCTAssertEqual(groups[1].sessions.map(\.sessionId), ["stray"])

        groups = WorkspaceGrouping.groups(workspaces: [ws], sessions: sessions, currentSessionId: "blank-stray")
        XCTAssertEqual(groups[1].sessions.map(\.sessionId), ["blank-stray", "stray"])
    }

    func testSessionsOutsideEveryLedgerStillUngroupWhenNoWorkspaces() {
        let sessions = [
            makeSession("a", updatedAt: 1, cwd: "/one", workspaceId: nil),
            makeSession("b", updatedAt: 2, cwd: "/two", workspaceId: nil),
        ]
        let groups = WorkspaceGrouping.groups(workspaces: [], sessions: sessions)
        XCTAssertEqual(groups.map(\.id), ["ungrouped"])
        XCTAssertEqual(groups[0].sessions.map(\.sessionId), ["b", "a"])
    }
}
