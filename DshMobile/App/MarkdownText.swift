import SwiftUI

/// Lightweight block-level Markdown renderer (headings, lists, quotes, code fences, paragraphs).
/// Inline emphasis/code/links are handled with AttributedString(markdown:).
enum MarkdownBlock: Equatable {
    case heading(Int, String)
    case bullet(String)
    case taskItem(String, Bool)
    case ordered(String, String)
    case code(String, String?)
    case quote(String)
    case paragraph(String)
    case table([String], [[String]])
    case divider
}

enum MarkdownParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        var paragraph: [String] = []
        var quote: [String] = []

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
        }
        func flushQuote() {
            if !quote.isEmpty {
                blocks.append(.quote(quote.joined(separator: "\n")))
                quote = []
            }
        }

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)
            let trimmedRight = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flushParagraph(); flushQuote()
                let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let fence = line.hasPrefix("~~~") ? "~~~" : "```"
                var code: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                blocks.append(.code(code.joined(separator: "\n"), lang.isEmpty ? nil : lang))
                i += 1
                continue
            }
            if line.isEmpty {
                flushParagraph(); flushQuote()
                i += 1
                continue
            }
            if let hashes = headingPrefix(line) {
                flushParagraph(); flushQuote()
                blocks.append(.heading(hashes.0, hashes.1))
                i += 1
                continue
            }
            // GitHub-flavoured pipe table: header + delimiter (--- / :---: / ---:) + rows.
            if line.contains("|"), i + 1 < lines.count, isTableDelimiter(lines[i + 1]) {
                flushParagraph(); flushQuote()
                let headers = splitTableRow(line)
                let delimiter = splitTableRow(lines[i + 1])
                if !headers.isEmpty, delimiter.count == headers.count {
                    i += 2
                    var rows: [[String]] = []
                    while i < lines.count {
                        let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                        if candidate.isEmpty || !candidate.contains("|") { break }
                        var cells = splitTableRow(candidate)
                        if cells.count < headers.count { cells += Array(repeating: "", count: headers.count - cells.count) }
                        rows.append(Array(cells.prefix(headers.count)))
                        i += 1
                    }
                    blocks.append(.table(headers, rows))
                    continue
                }
            }
            if line == "---" || line == "***" {
                flushParagraph(); flushQuote()
                blocks.append(.divider)
                i += 1
                continue
            }
            if let task = taskPrefix(line) {
                flushParagraph(); flushQuote()
                blocks.append(.taskItem(task.1, task.0))
                i += 1
                continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flushParagraph(); flushQuote()
                blocks.append(.bullet(String(line.dropFirst(2))))
                i += 1
                continue
            }
            if line.hasPrefix("> ") {
                flushParagraph()
                quote.append(String(line.dropFirst(2)))
                i += 1
                continue
            }
            if let ordered = orderedPrefix(line) {
                flushParagraph(); flushQuote()
                blocks.append(.ordered(ordered.0, ordered.1))
                i += 1
                continue
            }
            if trimmedRight.isEmpty { i += 1; continue }
            flushQuote()
            paragraph.append(raw)
            i += 1
        }
        flushParagraph(); flushQuote()
        return blocks
    }

    private static func headingPrefix(_ line: String) -> (Int, String)? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
        }
        guard level >= 1, level <= 6, line.count > level else { return nil }
        let rest = line.dropFirst(level)
        guard rest.hasPrefix(" ") else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func orderedPrefix(_ line: String) -> (String, String)? {
        var digits = ""
        var idx = line.startIndex
        while idx < line.endIndex, line[idx].isNumber {
            digits.append(line[idx])
            idx = line.index(after: idx)
        }
        guard !digits.isEmpty, idx < line.endIndex, line[idx] == "." || line[idx] == ")" else { return nil }
        let afterDot = line.index(after: idx)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let text = String(line[line.index(after: afterDot)...])
        return (digits, text)
    }

    private static func taskPrefix(_ line: String) -> (Bool, String)? {
        for prefix in ["- [ ] ", "* [ ] ", "- [x] ", "- [X] ", "* [x] ", "* [X] "] {
            if line.hasPrefix(prefix) {
                let done = prefix.contains("[x]") || prefix.contains("[X]")
                return (done, String(line.dropFirst(prefix.count)))
            }
        }
        return nil
    }

    /// Split a pipe-table row, keeping escaped `\\|` inside a cell.
    private static func splitTableRow(_ raw: String) -> [String] {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("|") { line.removeFirst() }
        if line.hasSuffix("|") { line.removeLast() }
        let sentinel = "\u{0001}"
        line = line.replacingOccurrences(of: "\\|", with: sentinel)
        return line.components(separatedBy: "|").map {
            $0.replacingOccurrences(of: sentinel, with: "|").trimmingCharacters(in: .whitespaces)
        }
    }

    private static func isTableDelimiter(_ raw: String) -> Bool {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard line.contains("-"), line.contains("|") || line.hasPrefix("-") else { return false }
        let cells = splitTableRow(line)
        guard !cells.isEmpty else { return false }
        for cell in cells {
            guard !cell.isEmpty else { return false }
            var dashes = 0
            for ch in cell {
                if ch == "-" { dashes += 1 } else if ch == ":" || ch == " " { continue } else { return false }
            }
            if dashes == 0 { return false }
        }
        return true
    }
}

/// Inline Markdown text with tappable local file links and inline image previews.
/// Normal inline formatting (bold / italic / code / links) still comes from AttributedString;
/// local links are routed through `openMarkdownFile` (FileViewer) instead of the system browser.
struct InlineMarkdown: View {
    var text: String
    @Environment(\.openMarkdownFile) private var openFile
    @Environment(\.markdownFileAliases) private var knownFiles

    var body: some View {
        let parts = MarkdownFileLinkParser.splitInline(text)
        if parts.contains(where: { part in
            if case .image = part { return true }
            return false
        }) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    switch part {
                    case .text(let chunk):
                        inlineText(chunk)
                    case .image(let image):
                        MarkdownInlineImage(image: image)
                            .padding(.vertical, 2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            inlineText(text)
        }
    }

    private func inlineText(_ value: String) -> some View {
        Text(attributedString(value))
            .environment(\.openURL, OpenURLAction { url in
                if let link = MarkdownFileLinkParser.parse(url: url) {
                    openFile.open(link)
                    return .handled
                }
                return .systemAction
            })
    }

    /// Builds the inline AttributedString and additionally turns inline-code file mentions
    /// (`` `report.md` ``, `` `samples/demo.swift` ``, produced-file paths) into links.
    private func attributedString(_ value: String) -> AttributedString {
        guard var attr = try? AttributedString(
            markdown: value,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return AttributedString(value) }
        guard value.contains("`") else { return attr }
        var additions: [(Range<AttributedString.Index>, URL)] = []
        for run in attr.runs {
            guard run.link == nil, let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
            let token = String(attr[run.range].characters)
            if let link = MarkdownFileLinkParser.inlineCodeLink(token, knownFiles: Set(knownFiles.keys), aliases: knownFiles),
               let url = MarkdownFileLinkParser.internalURL(for: link) {
                additions.append((run.range, url))
            } else if let url = MarkdownFileLinkParser.inlineCodeExternalURL(token) {
                additions.append((run.range, url))
            }
        }
        for (range, url) in additions { attr[range].link = url }
        return attr
    }
}

struct MarkdownText: View {
    var text: String
    var baseSize: CGFloat = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            let blocks = MarkdownParser.parse(text)
            if blocks.isEmpty && !text.isEmpty {
                Text(text)
                    .font(Font.dshScaled(size: baseSize))
                    .foregroundStyle(Palette.text)
                    .lineSpacing(5)
                    .textSelection(.enabled)
            }
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            let size: CGFloat = level <= 1 ? baseSize + 5 : level == 2 ? baseSize + 3 : baseSize + 1
            InlineMarkdown(text: text)
                .font(Font.dshScaled(size: size, weight: .semibold))
                .foregroundStyle(Palette.text)
                .lineSpacing(3)
                .padding(.top, level <= 2 ? 7 : 4)
                .padding(.bottom, 1)
                .textSelection(.enabled)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                    .font(Font.dshScaled(size: baseSize, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 7, alignment: .leading)
                InlineMarkdown(text: text)
                    .font(Font.dshScaled(size: baseSize))
                    .foregroundStyle(Palette.text)
                    .lineSpacing(4.5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 1)
            .padding(.vertical, 1)
        case .taskItem(let text, let done):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .font(Font.dshScaled(size: baseSize - 1, weight: .semibold))
                    .foregroundStyle(done ? Palette.green : Palette.muted)
                InlineMarkdown(text: text)
                    .font(Font.dshScaled(size: baseSize))
                    .foregroundStyle(done ? Palette.muted : Palette.text)
                    .lineSpacing(4.5)
                    .strikethrough(done, color: Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 1)
        case .ordered(let number, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(number).")
                    .font(Font.dshScaled(size: baseSize, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.muted)
                InlineMarkdown(text: text)
                    .font(Font.dshScaled(size: baseSize))
                    .foregroundStyle(Palette.text)
                    .lineSpacing(4.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .code(let code, let lang):
            VStack(alignment: .leading, spacing: 5) {
                if let lang, !lang.isEmpty {
                    Text(lang).font(Font.dshScaled(size: 10.5, weight: .semibold)).foregroundStyle(Palette.faint)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code.isEmpty ? " " : code)
                        .font(Typo.mono(13))
                        .foregroundStyle(Palette.text)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.codeBg))
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Palette.line2).frame(width: 3)
                InlineMarkdown(text: text)
                    .font(Font.dshScaled(size: baseSize - 1))
                    .foregroundStyle(Palette.muted)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
        case .paragraph(let text):
            InlineMarkdown(text: text)
                .font(Font.dshScaled(size: baseSize))
                .foregroundStyle(Palette.text)
                .lineSpacing(5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 1)
        case .table(let headers, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    GridRow {
                        ForEach(Array(headers.enumerated()), id: \.offset) { _, cell in
                            InlineMarkdown(text: cell.isEmpty ? " " : cell)
                                .font(Font.dshScaled(size: 12.5, weight: .semibold))
                                .foregroundStyle(Palette.text)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    Divider().gridCellColumns(max(headers.count, 1))
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(0..<max(headers.count, row.count), id: \.self) { idx in
                                InlineMarkdown(text: idx < row.count ? row[idx] : "")
                                    .font(Font.dshScaled(size: 12.5))
                                    .foregroundStyle(Palette.text)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 0.6))
        case .divider:
            Rectangle().fill(Palette.line).frame(height: 1)
        }
    }
}
