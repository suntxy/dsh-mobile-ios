import Foundation
import SwiftUI

/// A local file reference extracted from assistant Markdown (or an inline-code file mention).
/// `line` is the first line requested by DSH-style `#L24-L30` / `:24-30` suffixes; the app
/// currently opens at the top of the file and strips the suffix from the path.
struct MarkdownLocalLink: Equatable, Hashable {
    var path: String
    var line: Int?
}

/// One piece of a paragraph after extracting Markdown images. Text pieces still carry normal
/// inline Markdown (emphasis / links / inline code) and are rendered with AttributedString.
enum MarkdownInlinePart: Equatable {
    case text(String)
    case image(MarkdownImageRef)
}

struct MarkdownImageRef: Equatable {
    var alt: String
    var destination: String
    /// For `[![alt](image)](destination)` the image itself opens `linkDestination`.
    var linkDestination: String?
}

/// Parsing rules mirrored from dsh's `parseFileLink` + local Markdown image handling.
enum MarkdownFileLinkParser {
    private static let suffixRegex = try! NSRegularExpression(pattern: #":(\d+)(?::\d+|-(\d+))?$"#)
    private static let fragmentRegex = try! NSRegularExpression(pattern: #"^L(\d+)(?:-L(\d+))?$"#)
    private static let schemeRegex = try! NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9+.-]*:"#)

    /// Extensions that make an inline-code token (`adaptive_box_v2.py`, `report.md`) a likely
    /// file mention. dsh resolves these against the turn's produced/delivered file vocabulary;
    /// the app has no deliverables feed, so it combines that vocabulary with this conservative
    /// suffix heuristic (and still lets the file viewer show a clear error if no such file exists).
    static let fileExtensions: Set<String> = [
        "md", "markdown", "txt", "csv", "tsv", "json", "yaml", "yml", "xml", "html", "htm",
        "pdf", "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "bmp", "ico",
        "mp4", "mov", "m4v", "webm", "mp3", "wav", "m4a", "zip", "tar", "gz",
        "xlsx", "xls", "docx", "doc", "pptx", "ppt", "py", "js", "mjs", "cjs", "ts", "tsx",
        "jsx", "swift", "go", "rs", "java", "kt", "c", "h", "cpp", "hpp", "cs", "sh", "bash",
        "zsh", "sql", "css", "scss", "toml", "ini", "cfg", "conf", "log", "ipynb", "r", "rb",
        "php", "vue", "svelte", "lock", "patch", "diff",
    ]

    // MARK: - Link destinations

    /// Parse a URL delivered by an AttributedString link tap (or our internal `dshfile:` link).
    static func parse(url: URL) -> MarkdownLocalLink? {
        if url.scheme?.lowercased() == "dshfile" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let rawPath = items.first(where: { $0.name == "path" })?.value, !rawPath.isEmpty else { return nil }
            let line = items.first(where: { $0.name == "line" })?.value.flatMap(Int.init)
            return MarkdownLocalLink(path: rawPath, line: line)
        }
        return parseDestination(url.absoluteString)
    }

    /// Parse any Markdown link destination: absolute / relative paths, angle-bracket wrapped
    /// destinations, percent escapes, `file://` URLs and optional line suffixes. HTTP(S) and
    /// other non-file URL schemes return nil so they keep the system browser behaviour.
    static func parseDestination(_ input: String) -> MarkdownLocalLink? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("<"), raw.hasSuffix(">"), raw.count >= 2 {
            raw = String(raw.dropFirst().dropLast())
        }
        guard !raw.isEmpty, !raw.hasPrefix("#") else { return nil }
        if raw.rangeOfCharacter(from: .controlCharacters) != nil { return nil }

        // file:// URL (the only URL scheme treated as local).
        if raw.lowercased().hasPrefix("file:") {
            return parseFileURL(raw)
        }

        // Any other URL scheme is external (http, https, mailto, tel, …).
        let ns = raw as NSString
        if schemeRegex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) != nil { return nil }

        var pathPart = raw
        var line: Int?
        if let hash = raw.firstIndex(of: "#") {
            let fragment = String(raw[raw.index(after: hash)...])
            line = parseLineFragment(fragment)
            pathPart = String(raw[..<hash])
        }
        if pathPart.contains("?") { return nil }
        if pathPart.isEmpty { return nil }
        if line == nil, let stripped = stripLineSuffix(pathPart) {
            pathPart = stripped.path
            line = stripped.line
        }
        guard let decoded = pathPart.removingPercentEncoding else { return nil }
        if decoded.isEmpty || decoded.rangeOfCharacter(from: .controlCharacters) != nil { return nil }
        return MarkdownLocalLink(path: decoded, line: line)
    }

    /// Build the internal URL used for clickable inline-code file mentions. Using a custom
    /// scheme lets AttributedString carry both path and line through SwiftUI's OpenURLAction.
    static func internalURL(for link: MarkdownLocalLink) -> URL? {
        var comps = URLComponents()
        comps.scheme = "dshfile"
        comps.host = "open"
        var items = [URLQueryItem(name: "path", value: link.path)]
        if let line = link.line { items.append(URLQueryItem(name: "line", value: String(line))) }
        comps.queryItems = items
        return comps.url
    }

    private static func parseFileURL(_ raw: String) -> MarkdownLocalLink? {
        var rest = String(raw.dropFirst("file:".count))
        if rest.hasPrefix("//") { rest = String(rest.dropFirst(2)) }
        if rest.lowercased().hasPrefix("localhost/") { rest = String(rest.dropFirst("localhost".count)) }
        var pathPart = rest
        var line: Int?
        if let hash = pathPart.firstIndex(of: "#") {
            let fragment = String(pathPart[pathPart.index(after: hash)...])
            line = parseLineFragment(fragment)
            pathPart = String(pathPart[..<hash])
        }
        guard let decoded = pathPart.removingPercentEncoding, !decoded.isEmpty else { return nil }
        var path = decoded
        if line == nil, let stripped = stripLineSuffix(decoded) {
            path = stripped.path
            line = stripped.line
        }
        guard !path.isEmpty else { return nil }
        return MarkdownLocalLink(path: path, line: line)
    }

    private static func parseLineFragment(_ fragment: String) -> Int? {
        let ns = fragment as NSString
        guard let m = fragmentRegex.firstMatch(in: fragment, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2,
              let start = Int(ns.substring(with: m.range(at: 1))), start >= 1 else { return nil }
        if m.numberOfRanges >= 3, m.range(at: 2).location != NSNotFound,
           let end = Int(ns.substring(with: m.range(at: 2))), end < start { return nil }
        return start
    }

    private static func stripLineSuffix(_ value: String) -> (path: String, line: Int?)? {
        let ns = value as NSString
        guard let m = suffixRegex.firstMatch(in: value, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let path = ns.substring(to: m.range.location)
        guard !path.isEmpty else { return nil }
        let line = Int(ns.substring(with: m.range(at: 1)))
        return (path, (line ?? 0) > 0 ? line : nil)
    }

    // MARK: - Inline-code file mentions

    /// Decide whether an inline-code token is a file mention. Known produced/delivered paths
    /// (exact path or uniquely matching basename, resolved through `aliases`) win; otherwise
    /// conservative path/extension heuristics apply.
    static func inlineCodeLink(_ token: String, knownFiles: Set<String>, aliases: [String: String] = [:]) -> MarkdownLocalLink? {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 2, value.count <= 600,
              !value.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        if value.contains("://") {
            if value.lowercased().hasPrefix("file:") { return parseDestination(value) }
            return nil
        }
        // dsh maps a basename token to the produced file's full path when the match is unique.
        if let mapped = aliases[value] ?? aliases[PathUtil.baseName(value)] {
            if let parsed = parseDestination(mapped) { return parsed }
        }
        if knownFiles.contains(value) { return parseDestination(value) }
        let base = PathUtil.baseName(value)
        if knownFiles.contains(base) { return parseDestination(value) }
        if value.hasPrefix("/") || value.hasPrefix("./") || value.hasPrefix("../") {
            return parseDestination(value)
        }
        if value.contains("/") {
            return parseDestination(value)
        }
        let ext = (value as NSString).pathExtension.lowercased()
        if !ext.isEmpty, fileExtensions.contains(ext), value.contains(".") {
            return parseDestination(value)
        }
        return nil
    }

    static func inlineCodeExternalURL(_ token: String) -> URL? {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    // MARK: - Inline images

    /// Split a paragraph into ordinary inline Markdown text and `![alt](destination)` images.
    /// Supports angle-wrapped destinations with spaces / Chinese paths, escaped `!`, and
    /// optional link-wrapped images (`[![alt](image)](destination)`).
    static func splitInline(_ text: String) -> [MarkdownInlinePart] {
        guard text.contains("![") else { return [.text(text)] }
        var parts: [MarkdownInlinePart] = []
        var plainStart = text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c == "\\" {
                i = text.index(i, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                continue
            }
            if c == "!" {
                if let parsed = parseImage(text, at: i) {
                    appendText(text, plainStart..<i, to: &parts)
                    parts.append(.image(parsed.image))
                    i = parsed.end
                    plainStart = i
                    continue
                }
            }
            if c == "[", text.index(after: i) < text.endIndex, text[text.index(after: i)] == "!" {
                if let parsed = parseLinkedImage(text, at: i) {
                    appendText(text, plainStart..<i, to: &parts)
                    parts.append(.image(parsed.image))
                    i = parsed.end
                    plainStart = i
                    continue
                }
            }
            i = text.index(after: i)
        }
        appendText(text, plainStart..<text.endIndex, to: &parts)
        return parts
    }

    private static func appendText(_ source: String, _ range: Range<String.Index>, to parts: inout [MarkdownInlinePart]) {
        guard range.lowerBound < range.upperBound else { return }
        parts.append(.text(String(source[range])))
    }

    private static func parseLinkedImage(_ s: String, at start: String.Index) -> (image: MarkdownImageRef, end: String.Index)? {
        let bang = s.index(after: start)
        guard let inner = parseImage(s, at: bang) else { return nil }
        var i = inner.end
        guard i < s.endIndex, s[i] == "]" else { return nil }
        i = s.index(after: i)
        guard i < s.endIndex, s[i] == "(" else { return nil }
        i = s.index(after: i)
        guard let dest = parseDestinationAndEnd(s, from: i) else { return nil }
        var image = inner.image
        image.linkDestination = dest.destination
        return (image, dest.end)
    }

    private static func parseImage(_ s: String, at start: String.Index) -> (image: MarkdownImageRef, end: String.Index)? {
        guard start < s.endIndex, s[start] == "!" else { return nil }
        var i = s.index(after: start)
        guard i < s.endIndex, s[i] == "[" else { return nil }
        i = s.index(after: i)
        var alt = ""
        while i < s.endIndex {
            let c = s[i]
            if c == "\\", i < s.index(before: s.endIndex) {
                alt.append(s[s.index(after: i)])
                i = s.index(i, offsetBy: 2)
                continue
            }
            if c == "]" { break }
            alt.append(c)
            i = s.index(after: i)
        }
        guard i < s.endIndex, s[i] == "]" else { return nil }
        i = s.index(after: i)
        guard i < s.endIndex, s[i] == "(" else { return nil }
        i = s.index(after: i)
        guard let dest = parseDestinationAndEnd(s, from: i), !dest.destination.isEmpty else { return nil }
        return (MarkdownImageRef(alt: alt.trimmingCharacters(in: .whitespacesAndNewlines), destination: dest.destination, linkDestination: nil), dest.end)
    }

    /// Parse `destination [title])` starting just after `(`; returns the destination and the
    /// index after the closing `)`. Angle-wrapped destinations may contain spaces / parentheses.
    private static func parseDestinationAndEnd(_ s: String, from start: String.Index) -> (destination: String, end: String.Index)? {
        var i = start
        while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
        guard i < s.endIndex else { return nil }
        var dest = ""
        if s[i] == "<" {
            i = s.index(after: i)
            while i < s.endIndex, s[i] != ">" {
                if s[i] == "\\", i < s.index(before: s.endIndex) {
                    dest.append(s[s.index(after: i)])
                    i = s.index(i, offsetBy: 2)
                    continue
                }
                dest.append(s[i])
                i = s.index(after: i)
            }
            guard i < s.endIndex, s[i] == ">" else { return nil }
            i = s.index(after: i)
        } else {
            var depth = 0
            while i < s.endIndex {
                let c = s[i]
                if c == "\\", i < s.index(before: s.endIndex) {
                    dest.append(s[s.index(after: i)])
                    i = s.index(i, offsetBy: 2)
                    continue
                }
                if c == "(" { depth += 1; dest.append(c); i = s.index(after: i); continue }
                if c == ")" {
                    if depth == 0 { break }
                    depth -= 1; dest.append(c); i = s.index(after: i); continue
                }
                if c.isWhitespace && depth == 0 { break }
                dest.append(c)
                i = s.index(after: i)
            }
        }
        // Skip optional title in quotes / parentheses, then find the closing `)`.
        while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
        if i < s.endIndex, s[i] == "\"" || s[i] == "'" || s[i] == "(" {
            let quote = s[i] == "(" ? ")" : String(s[i])
            i = s.index(after: i)
            while i < s.endIndex {
                if s[i] == "\\", i < s.index(before: s.endIndex) { i = s.index(i, offsetBy: 2); continue }
                if String(s[i]) == quote { i = s.index(after: i); break }
                i = s.index(after: i)
            }
            while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
        }
        guard i < s.endIndex, s[i] == ")" else { return nil }
        return (dest.trimmingCharacters(in: .whitespacesAndNewlines), s.index(after: i))
    }
}

// MARK: - Environment wiring

struct MarkdownFileOpenAction {
    var open: (MarkdownLocalLink) -> Void
    static let noop = MarkdownFileOpenAction { _ in }
}

private struct MarkdownFileOpenKey: EnvironmentKey {
    static let defaultValue = MarkdownFileOpenAction.noop
}

private struct MarkdownFileAliasesKey: EnvironmentKey {
    /// Token (full path / uniquely matching basename / display alias) → canonical file path.
    static let defaultValue: [String: String] = [:]
}

extension EnvironmentValues {
    var openMarkdownFile: MarkdownFileOpenAction {
        get { self[MarkdownFileOpenKey.self] }
        set { self[MarkdownFileOpenKey.self] = newValue }
    }
    var markdownFileAliases: [String: String] {
        get { self[MarkdownFileAliasesKey.self] }
        set { self[MarkdownFileAliasesKey.self] = newValue }
    }
}
