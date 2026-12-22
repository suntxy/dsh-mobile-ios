import XCTest
@testable import DshMobile

final class StepGroupSummaryTests: XCTestCase {
    private func tool(_ name: String, _ id: String, callId: String? = nil, status: ToolItem.Status = .done) -> TimelineStep {
        var item = ToolItem(id: id, seq: 0, callId: callId ?? id, name: name, command: nil)
        if status == .running { item.resultText = nil } else { item.resultText = "ok" }
        return .tool(item)
    }

    func testToolNameClassificationFollowsDshCategories() {
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "read"), .read)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "read_image"), .readImage)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "grep"), .search)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "glob"), .search)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "fs_inspect"), .search)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "write"), .write)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "edit"), .edit)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "apply_patch"), .edit)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "bash"), .commands)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "terminal_send"), .commands)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "run_code"), .code)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "cua_run_code"), .code)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "web_search"), .webSearch)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "web_fetch"), .webFetch)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "subagent"), .subagents)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "todo_write"), .plan)
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "some_mcp_tool"), .tools)
        // Legacy/mock aliases the app already renders.
        XCTAssertEqual(StepGroupSummary.kind(forToolName: "write_file"), .write)
    }

    func testCountsRankByCountAndKeepFirstOccurrenceOnTies() {
        let steps: [TimelineStep] = [
            tool("bash", "a"), tool("read", "b"), tool("bash", "c"), tool("grep", "d"),
        ]
        let counts = StepGroupSummary.counts(for: steps)
        XCTAssertEqual(counts.map(\.kind), [.commands, .read, .search])
        XCTAssertEqual(counts.map(\.count), [2, 1, 1])
        XCTAssertEqual(StepGroupSummary.completedTitle(counts: counts), "执行了命令，已读取文件，已搜索代码")
    }

    func testDuplicateCallIdsCountOnce() {
        let steps: [TimelineStep] = [
            tool("bash", "one", callId: "same"), tool("bash", "two", callId: "same"),
            tool("read", "three", callId: "read-1"),
        ]
        let counts = StepGroupSummary.counts(for: steps)
        XCTAssertEqual(counts.first { $0.kind == .commands }?.count, 1)
        XCTAssertEqual(counts.first { $0.kind == .read }?.count, 1)
    }

    func testCompletedSummaryUsesDshCombinationRules() {
        XCTAssertEqual(StepGroupSummary.completedTitle(counts: []), "已完成分析")
        XCTAssertEqual(StepGroupSummary.completedTitle(for: [tool("read", "r"), tool("grep", "s")]), "已读取文件并搜索代码")
        XCTAssertEqual(
            StepGroupSummary.completedTitle(for: [tool("read", "r"), tool("bash", "c"), tool("edit", "e")]),
            "已读取文件，执行了命令，修改了文件")
        let four: [TimelineStep] = [tool("read", "r"), tool("grep", "s"), tool("edit", "e"), tool("bash", "c")]
        XCTAssertEqual(StepGroupSummary.completedTitle(for: four), "已读取文件，已搜索代码，修改了文件等")
    }

    func testLiveTitleShowsRunningCategoryOrNextThought() {
        let running = tool("bash", "c", status: .running)
        XCTAssertEqual(StepGroupSummary.title(for: [running]), "正在运行命令")
        let thinking: TimelineStep = .thinking(id: "t", text: "…", streaming: true)
        XCTAssertEqual(StepGroupSummary.title(for: [tool("read", "r"), thinking]), "已读取文件，正在思考下一步")
        XCTAssertEqual(StepGroupSummary.title(for: [thinking]), "正在分析请求")
        XCTAssertEqual(StepGroupSummary.title(for: [tool("read", "r")]), "已读取文件")
    }

    func testLeadingKindPicksMostUsedCategoryElseThinking() {
        XCTAssertEqual(StepGroupSummary.leadingKind(for: [tool("bash", "c"), tool("bash", "c2"), tool("read", "r")]), .commands)
        XCTAssertEqual(StepGroupSummary.leadingKind(for: [.thinking(id: "t", text: "…", streaming: false)]), .context)
    }
}
