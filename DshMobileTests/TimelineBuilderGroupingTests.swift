import XCTest
@testable import DshMobile

final class TimelineBuilderGroupingTests: XCTestCase {
    private func event(_ seq: Int, _ type: String, _ object: [String: Any]? = nil) -> SessionEvent {
        var value: JSONValue?
        if let object, let data = try? JSONSerialization.data(withJSONObject: object) {
            value = try? JSONDecoder().decode(JSONValue.self, from: data)
        }
        return SessionEvent(seq: seq, type: type, time: nil, data: value)
    }

    private func assistant(_ seq: Int, reasoning: String? = nil, text: String? = nil) -> SessionEvent {
        var content: [[String: Any]] = []
        if let reasoning { content.append(["type": "reasoning", "text": reasoning]) }
        if let text { content.append(["type": "text", "text": text]) }
        return event(seq, "assistant/message", ["turn": 1, "message": ["role": "assistant", "content": content]])
    }

    private func build(_ events: [SessionEvent], changes: [Int: WorkspaceChangesSummary] = [:]) -> [TimelineItem] {
        TimelineBuilder.build(events: events, pending: [], resolved: [:], policy: "ask",
                              streamingText: "", streamingReasoning: "", streamActive: false,
                              diffMap: [:], changes: changes)
    }

    func testStageReplyEndsTheProcessGroupLikeDsh() {
        let events: [SessionEvent] = [
            event(1, "user/message", ["content": [["type": "text", "text": "hi"]]]),
            assistant(2, reasoning: "先看看目录", text: "阶段回复"),
            event(3, "tool/call", ["turn": 1, "callId": "c1", "name": "read", "arguments": "{}"]),
            event(4, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c1", "content": [["type": "text", "text": "ok"]]], "meta": ["exitCode": 0]]),
            assistant(5, reasoning: "再想想", text: "最终答复"),
            event(6, "turn/end", ["turn": 1, "reason": ["kind": "completed"]]),
        ]
        let items = build(events)
        let groups = items.compactMap { item -> [TimelineStep]? in
            if case .steps(_, let steps) = item { return steps }
            return nil
        }
        XCTAssertEqual(groups.count, 2, "dsh 语义：阶段回复会结束上一组，后续内容进入新组")
        guard groups.count == 2 else { return }
        guard case .note(_, let noteText) = groups[0].last else {
            XCTFail("阶段回复应作为折叠组内的 note，而不是主流程 assistant")
            return
        }
        XCTAssertEqual(noteText, "阶段回复")
        XCTAssertTrue(groups[0].contains { step in
            if case .thinking(_, let t, _) = step { return t == "先看看目录" }
            return false
        })
        XCTAssertTrue(groups[1].contains { step in
            if case .tool(let t) = step { return t.name == "read" }
            return false
        })

        // Only the final answer is a top-level assistant bubble.
        let assistants = items.compactMap { item -> String? in
            if case .assistant(_, let text, _) = item { return text }
            return nil
        }
        XCTAssertEqual(assistants, ["最终答复"])
        XCTAssertEqual(StepGroupSummary.title(for: groups[0]), "已完成分析")
        XCTAssertEqual(StepGroupSummary.title(for: groups[1]), "已读取文件")
    }

    func testWorkspaceChangesInsertsDeliverableCardByEventSeq() {
        let events: [SessionEvent] = [
            event(1, "user/message", ["content": [["type": "text", "text": "写报告"]]]),
            assistant(2, text: "最终答复"),
            event(3, "workspace/changes", ["turn": 1]),
            event(4, "turn/end", ["turn": 1, "reason": ["kind": "completed"]]),
        ]
        let summary = WorkspaceChangesSummary(
            seq: 3, turn: 1, cwd: "/tmp/work",
            files: [WorkspaceChangedFile(path: "report.md", display: "report.md", added: 7, deleted: 2, binary: nil, oversized: nil)],
            total: 1, added: 7, deleted: 2)
        // Without a fetched summary the event alone stays out of the timeline.
        XCTAssertFalse(build(events).contains { if case .turnChanges = $0 { return true }; return false })

        let items = build(events, changes: [3: summary])
        let assistantIndex = items.firstIndex { if case .assistant = $0 { return true }; return false }
        let cardIndex = items.firstIndex { if case .turnChanges = $0 { return true }; return false }
        let dividerIndex = items.firstIndex { if case .divider = $0 { return true }; return false }
        XCTAssertNotNil(cardIndex)
        guard let cardIndex, let assistantIndex, let dividerIndex else { return }
        XCTAssertLessThan(assistantIndex, cardIndex)
        XCTAssertLessThan(cardIndex, dividerIndex)
        guard case .turnChanges(let id, let seq, let decoded) = items[cardIndex] else { return }
        XCTAssertEqual(id, "3")
        XCTAssertEqual(seq, 3)
        XCTAssertEqual(decoded, summary)
    }

    func testWorkspaceChangesAnnouncedAfterTurnEndStillSitsBeforeItsDivider() {
        // dsh's fallback recorder can append workspace/changes after turn/end. The card must
        // stay attached to the completed turn instead of appearing below its divider.
        let events: [SessionEvent] = [
            event(1, "user/message", ["content": [["type": "text", "text": "写报告"]]]),
            assistant(2, text: "最终答复"),
            event(3, "turn/end", ["turn": 1, "reason": ["kind": "completed"]]),
            event(4, "workspace/changes", ["turn": 1]),
        ]
        let summary = WorkspaceChangesSummary(
            seq: 4, turn: 1, cwd: "/tmp/work",
            files: [WorkspaceChangedFile(path: "report.md", display: "report.md", added: 7, deleted: 2, binary: nil, oversized: nil)],
            total: 1, added: 7, deleted: 2)
        let items = build(events, changes: [4: summary])
        let cardIndex = items.firstIndex { if case .turnChanges = $0 { return true }; return false }
        let dividerIndex = items.firstIndex { if case .divider = $0 { return true }; return false }
        XCTAssertNotNil(cardIndex)
        XCTAssertNotNil(dividerIndex)
        if let cardIndex, let dividerIndex { XCTAssertLessThan(cardIndex, dividerIndex) }
    }
}
