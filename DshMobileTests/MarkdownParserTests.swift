import XCTest
@testable import DshMobile

final class MarkdownParserTests: XCTestCase {
    func testGitHubTableBecomesTableBlock() {
        let md = """
        ## 结果

        | 项目 | 状态 | 备注 |
        | :--- | :---: | ---: |
        | 构建 | ✅ 通过 | `0 warnings` |
        | 部署 | **完成** | 42 |

        表后文字
        """
        let blocks = MarkdownParser.parse(md)
        XCTAssertEqual(blocks.count, 3)
        guard case .heading(2, "结果") = blocks[0] else { return XCTFail("heading: \(blocks[0])") }
        guard case .table(let headers, let rows) = blocks[1] else { return XCTFail("table: \(blocks[1])") }
        XCTAssertEqual(headers, ["项目", "状态", "备注"])
        XCTAssertEqual(rows, [["构建", "✅ 通过", "`0 warnings`"], ["部署", "**完成**", "42"]])
        guard case .paragraph("表后文字") = blocks[2] else { return XCTFail("tail: \(blocks[2])") }
    }

    func testTableWithoutOuterPipesAndEscapedPipe() {
        let md = """
        名称 | 命令
        --- | ---
        管道 | echo a \\| cat
        """
        let blocks = MarkdownParser.parse(md)
        guard case .table(let headers, let rows) = blocks.first else { return XCTFail("no table") }
        XCTAssertEqual(headers, ["名称", "命令"])
        XCTAssertEqual(rows, [["管道", "echo a | cat"]])
    }

    func testTaskListAndFencedCodeAndOrderedParen() {
        let md = """
        - [x] 已完成
        - [ ] 待办

        1) 第一项
        2) 第二项

        ~~~swift
        let a = 1
        ~~~
        """
        let blocks = MarkdownParser.parse(md)
        guard case .taskItem("已完成", true) = blocks[0] else { return XCTFail("task done: \(blocks)") }
        guard case .taskItem("待办", false) = blocks[1] else { return XCTFail("task open: \(blocks)") }
        guard case .ordered("1", "第一项") = blocks[2] else { return XCTFail("ordered: \(blocks)") }
        guard case .ordered("2", "第二项") = blocks[3] else { return XCTFail("ordered: \(blocks)") }
        guard case .code(let code, let lang) = blocks[4] else { return XCTFail("code: \(blocks)") }
        XCTAssertEqual(lang, "swift")
        XCTAssertEqual(code, "let a = 1")
    }

    func testOrdinaryDashesStayDividerAndPlainParagraphKeepsMarkdown() {
        let blocks = MarkdownParser.parse("第一行\n第二行\n\n---\n\n**粗体** 和 [链接](https://example.com)")
        XCTAssertEqual(blocks[0], .paragraph("第一行\n第二行"))
        XCTAssertEqual(blocks[1], .divider)
        XCTAssertEqual(blocks[2], .paragraph("**粗体** 和 [链接](https://example.com)"))
    }
}
