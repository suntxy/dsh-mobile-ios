import SwiftUI

/// Lightweight block-level Markdown renderer (headings, lists, quotes, code fences, paragraphs).
/// Inline emphasis/code/links are handled with AttributedString(markdown:).
enum MarkdownBlock: Equatable {
    case heading(Int, String)
    case bullet(String)
    case ordered(String, String)
    case code(String, String?)
    case quote(String)
    case paragraph(String)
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
            if line.hasPrefix("```") {
                flushParagraph(); flushQuote()
                let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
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
            if line == "---" || line == "***" {
                flushParagraph(); flushQuote()
                blocks.append(.divider)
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
        guard !digits.isEmpty, idx < line.endIndex, line[idx] == "." else { return nil }
        let afterDot = line.index(after: idx)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let text = String(line[line.index(after: afterDot)...])
        return (digits, text)
    }
}

struct InlineMarkdown: View {
    var text: String

    var body: some View {
        if let attr = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attr)
        } else {
            Text(text)
        }
    }
}

struct MarkdownText: View {
    var text: String
    var baseSize: CGFloat = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            let blocks = MarkdownParser.parse(text)
            if blocks.isEmpty && !text.isEmpty {
                Text(text).font(Font.dshScaled(size: baseSize)).foregroundStyle(Palette.text).textSelection(.enabled)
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
                .padding(.top, 2)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•").font(Font.dshScaled(size: baseSize)).foregroundStyle(Palette.muted)
                InlineMarkdown(text: text)
                    .font(Font.dshScaled(size: baseSize))
                    .foregroundStyle(Palette.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 2)
        case .ordered(let number, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(number).").font(Font.dshScaled(size: baseSize, weight: .medium).monospacedDigit()).foregroundStyle(Palette.muted)
                InlineMarkdown(text: text)
                    .font(Font.dshScaled(size: baseSize))
                    .foregroundStyle(Palette.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .code(let code, let lang):
            VStack(alignment: .leading, spacing: 4) {
                if let lang, !lang.isEmpty {
                    Text(lang).font(Font.dshScaled(size: 10, weight: .semibold)).foregroundStyle(Palette.faint)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code.isEmpty ? " " : code)
                        .font(Typo.mono(12.5))
                        .foregroundStyle(Palette.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 0.8))
        case .quote(let text):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5).fill(Palette.muted.opacity(0.6)).frame(width: 3)
                InlineMarkdown(text: text)
                    .font(Font.dshScaled(size: baseSize - 1))
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .paragraph(let text):
            InlineMarkdown(text: text)
                .font(Font.dshScaled(size: baseSize))
                .foregroundStyle(Palette.text)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .divider:
            Rectangle().fill(Palette.line).frame(height: 1)
        }
    }
}
