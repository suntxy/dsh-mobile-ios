import XCTest
@testable import DshMobile

final class TimelineBuilderGroupingTests: XCTestCase {
    private func event(_ seq: Int, _ type: String, _ object: [String: Any]? = nil, time: Double? = nil) -> SessionEvent {
        var value: JSONValue?
        if let object, let data = try? JSONSerialization.data(withJSONObject: object) {
            value = try? JSONDecoder().decode(JSONValue.self, from: data)
        }
        return SessionEvent(seq: seq, type: type, time: time, data: value)
    }

    private func assistant(_ seq: Int, reasoning: String? = nil, text: String? = nil, time: Double? = nil) -> SessionEvent {
        var content: [[String: Any]] = []
        if let reasoning { content.append(["type": "reasoning", "text": reasoning]) }
        if let text { content.append(["type": "text", "text": text]) }
        return event(seq, "assistant/message", ["turn": 1, "message": ["role": "assistant", "content": content]], time: time)
    }

    private func build(_ events: [SessionEvent],
                       changes: [Int: WorkspaceChangesSummary] = [:],
                       streamActive: Bool = false,
                       streamingText: String = "",
                       streamingReasoning: String = "") -> [TimelineItem] {
        TimelineBuilder.build(events: events, pending: [], resolved: [:], policy: "ask",
                              streamingText: streamingText, streamingReasoning: streamingReasoning,
                              streamActive: streamActive, diffMap: [:], changes: changes)
    }

    private func processRuns(in items: [TimelineItem]) -> [ProcessRun] {
        items.compactMap { item in
            if case .process(_, let run) = item { return run }
            return nil
        }
    }

    func testStageReplyStaysInsideSingleCompactProcess() {
        let events: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 1000),
            event(2, "user/message", ["content": [["type": "text", "text": "hi"]]], time: 1000),
            assistant(3, reasoning: "先看看目录", text: "阶段回复", time: 1500),
            event(4, "tool/call", ["turn": 1, "callId": "c1", "name": "read", "arguments": "{}"], time: 2000),
            event(5, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c1",
                                                           "content": [["type": "text", "text": "ok"]]],
                                      "meta": ["exitCode": 0, "durationMs": 120]], time: 2200),
            assistant(6, reasoning: "再想想", text: "最终答复", time: 3000),
            event(7, "turn/end", ["turn": 1, "reason": ["kind": "completed"]], time: 3500),
        ]
        let items = build(events)
        let runs = processRuns(in: items)
        XCTAssertEqual(runs.count, 1, "dsh standard 语义：同一轮只有一个紧凑过程摘要，阶段回复不再拆成多组")
        guard let run = runs.first else { return }

        guard case .note(_, let noteText) = run.steps.first(where: { if case .note = $0 { return true }; return false }) else {
            XCTFail("阶段回复应作为过程内的 note，而不是主流程 assistant")
            return
        }
        XCTAssertEqual(noteText, "阶段回复")
        XCTAssertTrue(run.steps.contains { step in
            if case .thinking(_, let t, _) = step { return t == "先看看目录" || t == "再想想" }
            return false
        })
        XCTAssertTrue(run.steps.contains { step in
            if case .tool(let t) = step { return t.name == "read" }
            return false
        })

        // Only the final answer is a top-level assistant bubble.
        let assistants = items.compactMap { item -> String? in
            if case .assistant(_, let text, _) = item { return text }
            return nil
        }
        XCTAssertEqual(assistants, ["最终答复"])

        // Timing is the whole turn (turn/start → turn/end), not just the last tool.
        XCTAssertEqual(run.startedAt, 1000)
        XCTAssertEqual(run.endedAt, 3500)
        XCTAssertEqual(run.phase, .completed)
        XCTAssertEqual(run.elapsedMs(), 2500)
        XCTAssertEqual(ProcessPresentation.elapsedText(for: run), "2秒")
        XCTAssertEqual(ProcessPresentation.line(for: run), "已完成，用时 2秒")
        XCTAssertEqual(StepGroupSummary.title(for: run.steps), "已读取文件")
        XCTAssertEqual(ProcessPresentation.keySummary(for: run), "已读取文件")

        // Normal completed turns no longer emit a "第 N 轮完成" divider between messages.
        XCTAssertFalse(items.contains { if case .divider = $0 { return true }; return false })
        // The compact process sits between the user's input and the final answer.
        let userIndex = items.firstIndex { if case .user = $0 { return true }; return false }
        let processIndex = items.firstIndex { if case .process = $0 { return true }; return false }
        let assistantIndex = items.firstIndex { if case .assistant = $0 { return true }; return false }
        XCTAssertNotNil(userIndex)
        XCTAssertNotNil(processIndex)
        XCTAssertNotNil(assistantIndex)
        if let userIndex, let processIndex, let assistantIndex {
            XCTAssertLessThan(userIndex, processIndex)
            XCTAssertLessThan(processIndex, assistantIndex)
        }
    }

    func testModelRetryBecomesKeyStepInsideTheSameProcess() {
        let events: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 10000),
            event(2, "user/message", ["content": [["type": "text", "text": "hi"]]], time: 10000),
            assistant(3, reasoning: "先试试", time: 10400),
            event(4, "llm/retry", ["retryId": "r1", "turn": 1, "step": 1, "retry": 1, "maxRetries": 3,
                                    "mode": "normal", "delayMs": 500,
                                    "failure": ["message": "rate limited", "code": "429"]], time: 11000),
            event(5, "llm/retry-started", ["retryId": "r1", "turn": 1, "step": 1, "retry": 1], time: 11500),
            event(6, "llm/retry", ["retryId": "r1", "turn": 1, "step": 1, "retry": 2, "maxRetries": 3,
                                    "mode": "normal", "delayMs": 1000,
                                    "failure": ["message": "timeout", "code": "ETIMEDOUT"]], time: 12000),
            event(7, "llm/retry-started", ["retryId": "r1", "turn": 1, "step": 1, "retry": 2], time: 12500),
            event(8, "tool/call", ["turn": 1, "callId": "c1", "name": "bash", "arguments": "{\"command\":\"ls\"}"], time: 13000),
            event(9, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c1",
                                                            "content": [["type": "text", "text": "ok"]]],
                                      "meta": ["exitCode": 0, "durationMs": 1000]], time: 14000),
            assistant(10, text: "最终答复", time: 15000),
            event(11, "turn/end", ["turn": 1, "reason": ["kind": "completed"]], time: 16000),
        ]
        let items = build(events)
        let runs = processRuns(in: items)
        XCTAssertEqual(runs.count, 1)
        guard let run = runs.first else { return }
        let retries = run.steps.compactMap { step -> ModelRetryStep? in
            if case .retry(let r) = step { return r }
            return nil
        }
        XCTAssertEqual(retries.count, 2, "同一 retryId 的两个 attempt 都应聚合为关键步骤")
        XCTAssertTrue(retries.allSatisfy { $0.started && !$0.cancelled })
        XCTAssertEqual(retries.first?.failureMessage, "rate limited")
        XCTAssertEqual(retries.first?.failureCode, "429")
        XCTAssertEqual(retries.first?.maximumLabel, "3")

        let counts = StepGroupSummary.counts(for: run.steps)
        XCTAssertEqual(counts.first?.kind, .retry)
        XCTAssertEqual(counts.first?.count, 2)
        XCTAssertEqual(counts.map(\.kind), [.retry, .commands])
        let keySteps = ProcessPresentation.keyCounts(for: run)
        XCTAssertLessThanOrEqual(keySteps.count, 3, "主会话最多展示三个关键步骤")
        XCTAssertEqual(keySteps.first?.kind, .retry)
        XCTAssertEqual(ProcessPresentation.keySummary(for: run), "已重试模型请求 ×2 · 执行了命令")
        XCTAssertEqual(StepGroupSummary.title(for: run.steps), "已重试模型请求并执行了命令")
        XCTAssertEqual(run.elapsedMs(), 6000)
    }

    func testScheduledRetryCancelledWhenTurnClosesBeforeItStarts() {
        let events: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 1000),
            event(2, "llm/retry", ["retryId": "r2", "turn": 1, "step": 1, "retry": 1,
                                    "maxRetries": 2, "mode": "normal", "delayMs": 4000,
                                    "failure": ["message": "overloaded"]], time: 1200),
            event(3, "turn/end", ["turn": 1, "reason": ["kind": "cancelled"]], time: 1500),
        ]
        let items = build(events)
        guard let run = processRuns(in: items).first else { XCTFail("应保留紧凑过程记录"); return }
        guard case .retry(let r)? = run.steps.first else { XCTFail("应解析 llm/retry"); return }
        XCTAssertTrue(r.cancelled)
        XCTAssertFalse(r.started)
        XCTAssertEqual(run.phase, .cancelled)
        XCTAssertNil(ProcessPresentation.elapsedText(for: run), "dsh 对停止轮不显示耗时")
        XCTAssertEqual(ProcessPresentation.line(for: run), "已停止")
        let keyCounts = StepGroupSummary.counts(for: run.steps)
        // Cancelled attempts stay visible as the reason retrying stopped, but live title no longer says retrying.
        XCTAssertEqual(keyCounts.count, 1)
        XCTAssertNil(StepGroupSummary.liveTitle(for: run.steps))
    }

    func testLiveProcessUsesTurnStartAndTicksUntilTurnEnd() {
        let started: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 20000),
            event(2, "user/message", ["content": [["type": "text", "text": "hi"]]], time: 20000),
            event(3, "tool/call", ["turn": 1, "callId": "c1", "name": "bash",
                                    "arguments": "{\"command\":\"pnpm test\"}"], time: 21000),
        ]
        let live = build(started, streamActive: true)
        guard let run = processRuns(in: live).first else { XCTFail("运行中应有一个紧凑过程"); return }
        XCTAssertEqual(run.phase, .running)
        XCTAssertTrue(run.isLive)
        XCTAssertNil(run.endedAt)
        XCTAssertEqual(run.startedAt, 20000)
        XCTAssertEqual(ProcessPresentation.statusTitle(for: run), "正在运行命令")
        XCTAssertEqual(ProcessPresentation.elapsedText(for: run, nowMs: 23400), "3秒")
        XCTAssertEqual(ProcessPresentation.line(for: run, nowMs: 23400), "正在运行命令 · 3秒")

        // Tool completes and the turn ends: the same process record settles with total time.
        let finished = started + [
            event(4, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c1",
                                                           "content": [["type": "text", "text": "ok"]]],
                                      "meta": ["exitCode": 0, "durationMs": 500]], time: 22000),
            assistant(5, text: "最终答复", time: 24000),
            event(6, "turn/end", ["turn": 1, "reason": ["kind": "completed"]], time: 26000),
        ]
        let settled = build(finished)
        guard let done = processRuns(in: settled).first else { XCTFail("结束后应保留摘要"); return }
        XCTAssertEqual(done.phase, .completed)
        XCTAssertEqual(done.startedAt, 20000)
        XCTAssertEqual(done.endedAt, 26000)
        XCTAssertEqual(ProcessPresentation.line(for: done), "已完成，用时 6秒")
        XCTAssertEqual(ProcessPresentation.keySummary(for: done), "执行了命令")
    }

    func testLivePlaceholderBeforeFirstStepAndNoEmptyAssistantBubble() {
        let events: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 30000),
            event(2, "user/message", ["content": [["type": "text", "text": "hi"]]], time: 30000),
        ]
        let items = build(events, streamActive: true)
        XCTAssertFalse(items.contains { if case .assistant = $0 { return true }; return false },
                       "首个 token 前不显示空 assistant 气泡")
        guard let run = processRuns(in: items).first else { XCTFail("运行中应有轻量状态条"); return }
        XCTAssertTrue(run.steps.isEmpty)
        XCTAssertEqual(run.phase, .running)
        XCTAssertEqual(run.startedAt, 30000)
        XCTAssertEqual(ProcessPresentation.statusTitle(for: run), "正在分析请求")
        XCTAssertEqual(ProcessPresentation.line(for: run, nowMs: 31500), "正在分析请求 · 1秒")
    }

    func testStageReplyCarryingToolCallNeverFlashesAsAssistantWhileLive() {
        let stage: [[String: Any]] = [
            ["type": "reasoning", "text": "先看看目录"],
            ["type": "text", "text": "收到，我来执行这条指令。"],
            ["type": "tool-call", "id": "c1", "name": "bash", "arguments": "{\"command\":\"ls -la\"}"],
        ]
        let events: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 40000),
            event(2, "user/message", ["content": [["type": "text", "text": "slow task"]]], time: 40000),
            event(3, "assistant/message", ["turn": 1, "message": ["role": "assistant", "content": stage]], time: 40500),
            event(4, "tool/call", ["turn": 1, "callId": "c1", "name": "bash", "arguments": "{\"command\":\"ls -la\"}"], time: 40600),
        ]
        let items = build(events, streamActive: true)
        XCTAssertFalse(items.contains { if case .assistant = $0 { return true }; return false },
                       "带 tool-call 的阶段回复即使在运行中也绝不能作为主 assistant 闪现")
        guard let run = processRuns(in: items).first else { XCTFail("应有运行中的紧凑过程"); return }
        XCTAssertEqual(run.phase, .running)
        XCTAssertTrue(run.steps.contains { step in
            if case .note(_, let text) = step { return text == "收到，我来执行这条指令。" }
            return false
        })
        XCTAssertEqual(StepGroupSummary.title(for: run.steps), "正在运行命令")

        // A late/replayed text delta can leave the just-committed interim intro in the
        // streaming buffer while the tool runs. The builder must keep it as process content,
        // not append a second live assistant bubble for it.
        for active in [false, true] {
            let stale = build(events, streamActive: active, streamingText: "收到，我来执行这条指令。")
            XCTAssertFalse(stale.contains { if case .assistant = $0 { return true }; return false },
                           "运行中工具阶段不应把残留的阶段回复渲染成 live assistant（streamActive=\(active)）")
            let staleRuns = processRuns(in: stale)
            XCTAssertEqual(staleRuns.count, 1)
            XCTAssertEqual(staleRuns.first?.phase, .running)
        }

        // After the tool result, a genuinely different streaming final answer is not suppressed.
        let afterTool = events + [
            event(5, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c1",
                                                           "content": [["type": "text", "text": "ok"]]],
                                      "meta": ["exitCode": 0, "durationMs": 120]], time: 41000),
        ]
        let genuine = build(afterTool, streamActive: true, streamingText: "这是最终回答")
        XCTAssertTrue(genuine.contains { item in
            if case .assistant(_, let text, let streaming) = item { return text == "这是最终回答" && streaming }
            return false
        })
    }

    func testQueuedInputMidTurnKeepsProcessLiveUntilTurnEnds() {
        let stage: [[String: Any]] = [
            ["type": "text", "text": "收到，我来执行这条指令。"],
            ["type": "tool-call", "id": "c1", "name": "bash", "arguments": "{\"command\":\"ls -la\"}"],
        ]
        let liveEvents: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 50000),
            event(2, "user/message", ["content": [["type": "text", "text": "slow task"]]], time: 50000),
            event(3, "assistant/message", ["turn": 1, "message": ["role": "assistant", "content": stage]], time: 50500),
            event(4, "tool/call", ["turn": 1, "callId": "c1", "name": "bash", "arguments": "{\"command\":\"ls -la\"}"], time: 50600),
            event(5, "user/message", ["content": [["type": "text", "text": "more"]]], time: 52000),
        ]
        let live = build(liveEvents, streamActive: true)
        let runs = processRuns(in: live)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.phase, .running, "运行中的排队/插话输入不应把前面过程提前标为已完成")
        let userBubbles = live.compactMap { item -> String? in
            if case .user(_, let text) = item { return text }
            return nil
        }
        XCTAssertEqual(userBubbles, ["slow task", "more"])

        let finished = liveEvents + [
            event(6, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c1",
                                                           "content": [["type": "text", "text": "ok"]]],
                                      "meta": ["exitCode": 0, "durationMs": 4800]], time: 55400),
            assistant(7, text: "执行完成。", time: 56000),
            event(8, "turn/end", ["turn": 1, "reason": ["kind": "completed"]], time: 57000),
        ]
        let settled = build(finished)
        guard let done = processRuns(in: settled).first else { XCTFail("应保留紧凑过程"); return }
        XCTAssertEqual(done.phase, .completed)
        XCTAssertEqual(done.startedAt, 50000)
        XCTAssertEqual(done.endedAt, 57000)
        XCTAssertEqual(ProcessPresentation.line(for: done), "已完成，用时 7秒")
    }

    func testProcessDurationUsesDshWholeSeconds() {
        XCTAssertEqual(Fmt.processDuration(200), "1秒", "dsh 最短 1 秒")
        XCTAssertEqual(Fmt.processDuration(2500), "2秒")
        XCTAssertEqual(Fmt.processDuration(59999), "59秒")
        XCTAssertEqual(Fmt.processDuration(60000), "1分0秒")
        XCTAssertEqual(Fmt.processDuration(65000), "1分5秒")
        XCTAssertEqual(Fmt.processDuration(3600000), "1小时0分0秒")
        XCTAssertEqual(Fmt.processDuration(3723000), "1小时2分3秒")
        XCTAssertEqual(Fmt.processDuration(nil), "")
    }

    func testProcessKeyStepsCapAtThreeRanksByCount() {
        let events: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 1000),
            event(2, "tool/call", ["turn": 1, "callId": "c1", "name": "read", "arguments": "{}"], time: 1100),
            event(3, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c1", "content": [["type": "text", "text": "a"]]], "meta": ["exitCode": 0]], time: 1200),
            event(4, "tool/call", ["turn": 1, "callId": "c2", "name": "bash", "arguments": "{\"command\":\"ls\"}"], time: 1300),
            event(5, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c2", "content": [["type": "text", "text": "b"]]], "meta": ["exitCode": 0]], time: 1400),
            event(6, "tool/call", ["turn": 1, "callId": "c3", "name": "edit", "arguments": "{}"], time: 1500),
            event(7, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c3", "content": [["type": "text", "text": "c"]]], "meta": ["exitCode": 0]], time: 1600),
            event(8, "tool/call", ["turn": 1, "callId": "c4", "name": "write", "arguments": "{}"], time: 1700),
            event(9, "tool/result", ["turn": 1, "message": ["role": "tool", "toolCallId": "c4", "content": [["type": "text", "text": "d"]]], "meta": ["exitCode": 0]], time: 1800),
            assistant(10, text: "done", time: 2000),
            event(11, "turn/end", ["turn": 1, "reason": ["kind": "completed"]], time: 2200),
        ]
        guard let run = processRuns(in: build(events)).first else { XCTFail("missing process"); return }
        let counts = StepGroupSummary.counts(for: run.steps)
        XCTAssertEqual(counts.map(\.kind), [.read, .commands, .edit, .write])
        XCTAssertEqual(ProcessPresentation.keyCounts(for: run).map(\.kind), [.read, .commands, .edit],
                       "主会话最多显示前三类，其余仍在过程小窗明细中")
        XCTAssertEqual(StepGroupSummary.title(for: run.steps), "已读取文件，执行了命令，修改了文件等")
        XCTAssertEqual(ProcessPresentation.steps(for: .all, in: run).count, 4)
        XCTAssertEqual(ProcessPresentation.steps(for: .kind(.commands), in: run).count, 1)
    }

    func testWorkspaceChangesAppendsAfterFinalAnswerWithoutCompletedDivider() {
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
        XCTAssertNotNil(cardIndex)
        guard let cardIndex, let assistantIndex else { return }
        XCTAssertLessThan(assistantIndex, cardIndex)
        XCTAssertFalse(items.contains { if case .divider = $0 { return true }; return false })
        guard case .turnChanges(let id, let seq, let decoded) = items[cardIndex] else { return }
        XCTAssertEqual(id, "3")
        XCTAssertEqual(seq, 3)
        XCTAssertEqual(decoded, summary)
    }

    func testWorkspaceChangesAnnouncedAfterTurnEndStillJoinsItsTurn() {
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
        let assistantIndex = items.firstIndex { if case .assistant = $0 { return true }; return false }
        let cardIndex = items.firstIndex { if case .turnChanges = $0 { return true }; return false }
        XCTAssertNotNil(cardIndex)
        guard let cardIndex, let assistantIndex else { return }
        XCTAssertGreaterThan(cardIndex, assistantIndex)
    }

    func testErrorAndCancelledTurnsKeepAnInlineNotice() {
        let errorEvents: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 1000),
            event(2, "user/message", ["content": [["type": "text", "text": "hi"]]], time: 1000),
            event(3, "turn/end", ["turn": 1, "reason": ["kind": "error", "message": "provider 500"]], time: 1500),
        ]
        let errorItems = build(errorEvents)
        guard case .divider(_, let label, let tone)? = errorItems.first(where: { if case .divider = $0 { return true }; return false }) else {
            XCTFail("失败轮保留显式提示"); return
        }
        XCTAssertTrue(label.contains("出错结束"))
        XCTAssertTrue(label.contains("provider 500"))
        XCTAssertEqual(tone, .red)

        let abortedEvents: [SessionEvent] = [
            event(1, "turn/start", ["turn": 1], time: 1000),
            event(2, "user/message", ["content": [["type": "text", "text": "hi"]]], time: 1000),
            event(3, "turn/end", ["turn": 1, "reason": ["kind": "aborted"]], time: 1500),
        ]
        let abortedItems = build(abortedEvents)
        guard case .divider(_, let abortedLabel, let abortedTone)? = abortedItems.first(where: { if case .divider = $0 { return true }; return false }) else {
            XCTFail("真实宿主 aborted 也应显示停止提示"); return
        }
        XCTAssertEqual(abortedLabel, "已停止")
        XCTAssertEqual(abortedTone, .amber)
    }
}
