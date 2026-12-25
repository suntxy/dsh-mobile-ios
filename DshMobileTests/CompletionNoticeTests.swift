import XCTest
@testable import DshMobile

final class CompletionNoticeTests: XCTestCase {
    private func notice(_ id: String, _ at: Double, title: String = "测试会话", detail: String = "已完成") -> TaskCompletionNotice {
        TaskCompletionNotice(id: id, sessionId: "sid-1", sessionTitle: title, detail: detail, at: at, seq: Int(at))
    }

    func testFirstBulkSnapshotEstablishesBaselineWithoutNotifyingHistory() {
        var ledger = CompletionNoticeLedger()
        let old = [notice("s:1", 100), notice("s:2", 200)]
        XCTAssertEqual(ledger.ingest(old, bulk: true), [], "历史完成只做基线，不补发旧通知")
        XCTAssertTrue(ledger.initialized)
        XCTAssertEqual(ledger.seen, ["s:1", "s:2"])

        // A later snapshot/background batch delivers only completions the user has not seen.
        let fresh = ledger.ingest([notice("s:2", 200), notice("s:3", 300)], bulk: true)
        XCTAssertEqual(fresh.map(\.id), ["s:3"])
        XCTAssertEqual(ledger.ingest([notice("s:3", 300)], bulk: true), [], "同一完成不会重复通知")
    }

    func testFirstLiveCompletionIsDeliveredEvenBeforeBaseline() {
        var ledger = CompletionNoticeLedger()
        let fresh = ledger.ingest([notice("s:9", 900)], bulk: false)
        XCTAssertEqual(fresh.map(\.id), ["s:9"], "与首个快照竞速的实时完成不能丢")
        XCTAssertTrue(ledger.initialized)
        XCTAssertEqual(ledger.ingest([notice("s:9", 900)], bulk: true), [])
    }

    func testLedgerPersistsAndBoundsSeenIds() throws {
        let suite = "CompletionNoticeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var ledger = CompletionNoticeLedger()
        _ = ledger.ingest([notice("s:0", 0)], bulk: true)
        _ = ledger.ingest([notice("s:1", 1)], bulk: true)
        ledger.save(defaults: defaults)

        var loaded = CompletionNoticeLedger.load(defaults: defaults)
        XCTAssertTrue(loaded.initialized)
        XCTAssertEqual(loaded.ingest([notice("s:1", 1), notice("s:2", 2)], bulk: true).map(\.id), ["s:2"])
        loaded.save(defaults: defaults)

        let many = (0..<(CompletionNoticeLedger.maxSeen + 25)).map { notice("bulk-\($0)", Double($0 + 10)) }
        var bounded = CompletionNoticeLedger()
        _ = bounded.ingest(many, bulk: true)
        XCTAssertEqual(bounded.seen.count, CompletionNoticeLedger.maxSeen)
        XCTAssertEqual(bounded.seen.last, "bulk-\(CompletionNoticeLedger.maxSeen + 24)")
    }

    func testCompletionPayloadDecodesFromGatewayShapes() throws {
        let direct = #"{"id":"session-1:42","sessionId":"session-1","sessionTitle":"日报","detail":"已完成，共 3 项","at":1798179000000,"seq":42}"#
        let decoded = try JSONDecoder().decode(TaskCompletionNotice.self, from: Data(direct.utf8))
        XCTAssertEqual(decoded.id, "session-1:42")
        XCTAssertEqual(decoded.sessionTitle, "日报")
        XCTAssertEqual(decoded.detail, "已完成，共 3 项")
        XCTAssertEqual(decoded.seq, 42)

        let envelope = #"{"completions":[{"id":"a:1","sessionId":"a","at":1,"seq":1}]}"#
        let list = try JSONDecoder().decode(CompletionNoticesResponse.self, from: Data(envelope.utf8))
        XCTAssertEqual(list.completions?.count, 1)
        XCTAssertEqual(list.completions?.first?.sessionId, "a")
    }
}
