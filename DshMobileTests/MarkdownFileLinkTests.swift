import XCTest
@testable import DshMobile

final class MarkdownFileLinkTests: XCTestCase {
    func testAbsoluteAndEncodedDestinationsResolveToLocalFiles() {
        let path = "/Users/adrian/Documents/投研/research/final_outputs/RU_backtest_trades_kline.png"
        let encoded = URL(fileURLWithPath: path).absoluteString
        XCTAssertEqual(MarkdownFileLinkParser.parse(url: URL(string: encoded)!), MarkdownLocalLink(path: path, line: nil))
        XCTAssertEqual(MarkdownFileLinkParser.parseDestination("<\(path)>"), MarkdownLocalLink(path: path, line: nil))
        XCTAssertEqual(MarkdownFileLinkParser.parseDestination("/Users/adrian/A%20B/%E6%8A%A5%E5%91%8A.md"),
                       MarkdownLocalLink(path: "/Users/adrian/A B/报告.md", line: nil))
        XCTAssertEqual(MarkdownFileLinkParser.parse(url: URL(string: "/Users/adrian/A%20B/%E6%8A%A5%E5%91%8A.md")!),
                       MarkdownLocalLink(path: "/Users/adrian/A B/报告.md", line: nil))
    }

    func testRelativePathsAndLineSuffixes() {
        XCTAssertEqual(MarkdownFileLinkParser.parseDestination("./adaptive_box_v2.py#L24-L30"),
                       MarkdownLocalLink(path: "./adaptive_box_v2.py", line: 24))
        XCTAssertEqual(MarkdownFileLinkParser.parseDestination("samples/demo.swift:3-5"),
                       MarkdownLocalLink(path: "samples/demo.swift", line: 3))
        XCTAssertEqual(MarkdownFileLinkParser.parseDestination("src/a.swift:7:2"),
                       MarkdownLocalLink(path: "src/a.swift", line: 7))
        XCTAssertEqual(MarkdownFileLinkParser.parseDestination("report.md"), MarkdownLocalLink(path: "report.md", line: nil))
        XCTAssertEqual(MarkdownFileLinkParser.parseDestination("file:///tmp/a.swift#L5"),
                       MarkdownLocalLink(path: "/tmp/a.swift", line: 5))
        XCTAssertEqual(MarkdownFileLinkParser.parseDestination("file:///tmp/a.png"),
                       MarkdownLocalLink(path: "/tmp/a.png", line: nil))
    }

    func testNonLocalDestinationsAreLeftToTheSystem() {
        XCTAssertNil(MarkdownFileLinkParser.parseDestination("https://example.com/a.md"))
        XCTAssertNil(MarkdownFileLinkParser.parseDestination("http://example.com/x.png?raw=1"))
        XCTAssertNil(MarkdownFileLinkParser.parseDestination("mailto:a@b.com"))
        XCTAssertNil(MarkdownFileLinkParser.parseDestination("#section"))
        XCTAssertNil(MarkdownFileLinkParser.parseDestination(""))
        // A query string is not a local file link (same rule as dsh's parseFileLink).
        XCTAssertNil(MarkdownFileLinkParser.parseDestination("report.md?download=1"))
        XCTAssertEqual(MarkdownFileLinkParser.parse(url: URL(string: "https://example.com/x")!), nil)
    }

    func testInlineCodeFileMentionsUseVocabularyAndConservativeHeuristic() {
        let known: Set<String> = ["report.md", "src/config.js", "Makefile", "final/RU报告.md"]
        XCTAssertEqual(MarkdownFileLinkParser.inlineCodeLink("report.md", knownFiles: known)?.path, "report.md")
        XCTAssertEqual(MarkdownFileLinkParser.inlineCodeLink("src/config.js", knownFiles: known)?.path, "src/config.js")
        XCTAssertEqual(MarkdownFileLinkParser.inlineCodeLink("Makefile", knownFiles: known)?.path, "Makefile")
        XCTAssertEqual(MarkdownFileLinkParser.inlineCodeLink("RU报告.md", knownFiles: known)?.path, "RU报告.md")
        XCTAssertEqual(MarkdownFileLinkParser.inlineCodeLink("adaptive_box_v2.py", knownFiles: [])?.path, "adaptive_box_v2.py")
        XCTAssertNotNil(MarkdownFileLinkParser.inlineCodeLink("samples/demo.swift", knownFiles: []))
        XCTAssertNil(MarkdownFileLinkParser.inlineCodeLink("0.4.23", knownFiles: []))
        XCTAssertNil(MarkdownFileLinkParser.inlineCodeLink("basis_dom_chg_5d", knownFiles: []))
        XCTAssertNil(MarkdownFileLinkParser.inlineCodeLink("自然增长率", knownFiles: []))
        XCTAssertNil(MarkdownFileLinkParser.inlineCodeLink("not a path.md", knownFiles: []))
        XCTAssertNil(MarkdownFileLinkParser.inlineCodeLink("https://example.com", knownFiles: []))
        // A uniquely matching basename maps to the produced file's full path, like dsh does.
        let aliases = ["make_trade_kline.py": "research/ru/make_trade_kline.py",
                       "README.md": "README.md"]
        XCTAssertEqual(MarkdownFileLinkParser.inlineCodeLink("make_trade_kline.py", knownFiles: Set(aliases.keys), aliases: aliases)?.path,
                       "research/ru/make_trade_kline.py")
        XCTAssertEqual(MarkdownFileLinkParser.inlineCodeLink("README.md", knownFiles: Set(aliases.keys), aliases: aliases)?.path,
                       "README.md")
        XCTAssertNotNil(MarkdownFileLinkParser.inlineCodeExternalURL("https://example.com/a"))
        XCTAssertNil(MarkdownFileLinkParser.inlineCodeExternalURL("report.md"))
    }

    func testInlineImageSplitting() {
        let text = "图已经画好：\n\n![RU策略回测K线](</Users/adrian/A B/图.png>)\n\n详见上图。"
        let parts = MarkdownFileLinkParser.splitInline(text)
        XCTAssertEqual(parts, [
            .text("图已经画好：\n\n"),
            .image(MarkdownImageRef(alt: "RU策略回测K线", destination: "/Users/adrian/A B/图.png", linkDestination: nil)),
            .text("\n\n详见上图。"),
        ])

        let linked = "[![预览](<samples/photo.png>)](<samples/demo.md#L24-L30>)"
        XCTAssertEqual(MarkdownFileLinkParser.splitInline(linked), [
            .image(MarkdownImageRef(alt: "预览", destination: "samples/photo.png", linkDestination: "samples/demo.md#L24-L30")),
        ])

        let titled = "前 ![alt](samples/a.png \"标题\") 后"
        XCTAssertEqual(MarkdownFileLinkParser.splitInline(titled), [
            .text("前 "),
            .image(MarkdownImageRef(alt: "alt", destination: "samples/a.png", linkDestination: nil)),
            .text(" 后"),
        ])

        XCTAssertEqual(MarkdownFileLinkParser.splitInline("转义 \\![x](a.png) 不是图"), [.text("转义 \\![x](a.png) 不是图")])
        XCTAssertEqual(MarkdownFileLinkParser.splitInline("坏图 ![x]("), [.text("坏图 ![x](")])
        XCTAssertEqual(MarkdownFileLinkParser.splitInline("普通 **加粗** 和 [链接](report.md)"), [.text("普通 **加粗** 和 [链接](report.md)")])
    }

    func testInternalURLRoundTripKeepsPathAndLine() {
        let link = MarkdownLocalLink(path: "/Users/adrian/投研/报告 2026.md", line: 24)
        let url = MarkdownFileLinkParser.internalURL(for: link)
        XCTAssertNotNil(url)
        XCTAssertEqual(url?.scheme, "dshfile")
        XCTAssertEqual(MarkdownFileLinkParser.parse(url: url!), link)
        XCTAssertEqual(MarkdownFileLinkParser.parse(url: URL(string: "dshfile://open?path=report.md")!),
                       MarkdownLocalLink(path: "report.md", line: nil))
    }
}
