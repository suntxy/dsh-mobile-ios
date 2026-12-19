import SwiftUI

// MARK: - Languages

private func sw(_ s: String) -> Set<String> {
    Set(s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
}

/// Languages recognised for syntax highlighting in the file viewer. Detection is extension-based
/// (plus a light MIME fallback); unknown extensions fall back to plain monospaced text.
enum SyntaxLanguage: String, CaseIterable {
    case swift, python, javascript, typescript, json, yaml, toml, xml, html, css, shell
    case go, rust, java, kotlin, c, cpp, csharp, objectiveC, ruby, php, sql, lua, dart, scala

    var displayName: String {
        switch self {
        case .swift: return "Swift"
        case .python: return "Python"
        case .javascript: return "JavaScript"
        case .typescript: return "TypeScript"
        case .json: return "JSON"
        case .yaml: return "YAML"
        case .toml: return "TOML"
        case .xml: return "XML"
        case .html: return "HTML"
        case .css: return "CSS"
        case .shell: return "Shell"
        case .go: return "Go"
        case .rust: return "Rust"
        case .java: return "Java"
        case .kotlin: return "Kotlin"
        case .c: return "C"
        case .cpp: return "C++"
        case .csharp: return "C#"
        case .objectiveC: return "Objective-C"
        case .ruby: return "Ruby"
        case .php: return "PHP"
        case .sql: return "SQL"
        case .lua: return "Lua"
        case .dart: return "Dart"
        case .scala: return "Scala"
        }
    }

    static func detect(path: String, mime: String? = nil) -> SyntaxLanguage? {
        switch PathUtil.fileExtension(path) {
        case "swift": return .swift
        case "py", "pyw", "pyi": return .python
        case "js", "mjs", "cjs", "jsx": return .javascript
        case "ts", "tsx", "mts", "cts": return .typescript
        case "json", "jsonc", "json5", "geojson": return .json
        case "yaml", "yml": return .yaml
        case "toml": return .toml
        case "xml", "plist", "svg", "xib", "storyboard": return .xml
        case "html", "htm", "xhtml", "vue", "svelte": return .html
        case "css", "scss", "sass", "less": return .css
        case "sh", "bash", "zsh", "fish", "ksh": return .shell
        case "go": return .go
        case "rs": return .rust
        case "java": return .java
        case "kt", "kts": return .kotlin
        case "c", "h": return .c
        case "cpp", "cc", "cxx", "hpp", "hh", "hxx": return .cpp
        case "m", "mm": return .objectiveC
        case "cs": return .csharp
        case "rb": return .ruby
        case "php": return .php
        case "sql": return .sql
        case "lua": return .lua
        case "dart": return .dart
        case "scala", "sc": return .scala
        default:
            break
        }
        let m = (mime ?? "").lowercased()
        if m == "text/javascript" { return .javascript }
        if m == "text/typescript" { return .typescript }
        if m == "text/x-python" { return .python }
        if m == "text/x-go" { return .go }
        if m == "text/x-swift" { return .swift }
        if m == "text/x-shellscript" { return .shell }
        if m == "text/css" { return .css }
        if m == "text/xml" || m == "application/xml" { return .xml }
        if m == "text/x-toml" { return .toml }
        return nil
    }
}

// MARK: - Theme

/// Dark-theme token colors (harmonised with `Palette`).
enum SyntaxTheme {
    static let keyword = Color(hex: 0xC792EA)
    static let type = Color(hex: 0xFFCB6B)
    static let string = Color(hex: 0xA5E075)
    static let number = Color(hex: 0xF78C6C)
    static let comment = Color(hex: 0x5D6577)
    static let function = Color(hex: 0x82AAFF)
    static let property = Color(hex: 0x7FDBCA)
    static let attribute = Color(hex: 0xFFCB6B)
    static let op = Color(hex: 0x89DDFF)
    static let punctuation = Color(hex: 0x8991A3)
    static let plain = Palette.text
}

struct SyntaxSegment: Equatable {
    var text: String
    var color: Color
}

struct SyntaxLineResult {
    var segments: [SyntaxSegment]
    var stateOut: UInt8
}

// MARK: - Highlighter (line-based, cached, stateful for block comments / triple-quoted strings)

final class SyntaxHighlighter {
    static let shared = SyntaxHighlighter()

    private final class Box {
        let value: SyntaxLineResult
        init(_ value: SyntaxLineResult) { self.value = value }
    }

    private let cache = NSCache<NSString, Box>()

    private init() {
        cache.countLimit = 8000
    }

    /// Returns one result per line. Line `n`'s output only depends on the language, the text and the
    /// incoming lexer state, so results are memoised and shared across re-renders and page appends.
    func render(lines: [TextLine], language: SyntaxLanguage) -> [SyntaxLineResult] {
        var state: UInt8 = 0
        var out: [SyntaxLineResult] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            let key = "\(language.rawValue)|\(state)|\(line.text)" as NSString
            if let hit = cache.object(forKey: key) {
                out.append(hit.value)
                state = hit.value.stateOut
            } else {
                let res = SyntaxHighlighter.tokenize(line.text, language: language, stateIn: state)
                cache.setObject(Box(res), forKey: key)
                out.append(res)
                state = res.stateOut
            }
        }
        return out
    }

    // MARK: tokenizer entry

    static func tokenize(_ line: String, language: SyntaxLanguage, stateIn: UInt8) -> SyntaxLineResult {
        if line.isEmpty { return SyntaxLineResult(segments: [], stateOut: stateIn) }
        // Very long lines (minified bundles, base64 blobs) are not worth lexing.
        if line.count > 4000 {
            // Very long lines (minified bundles, base64 blobs) are not worth lexing; keep multi-line
            // block state consistent by scanning only block delimiters.
            let stateOut = longLineStateOut(line, language: language, stateIn: stateIn)
            return SyntaxLineResult(segments: [SyntaxSegment(text: line, color: SyntaxTheme.plain)], stateOut: stateOut)
        }
        let cs = Array(line)
        var out: [SyntaxSegment] = []
        func emit(_ text: String, _ color: Color) {
            guard !text.isEmpty else { return }
            if let last = out.last, last.color == color {
                out[out.count - 1].text += text
            } else {
                out.append(SyntaxSegment(text: text, color: color))
            }
        }
        let stateOut: UInt8
        switch language {
        case .swift, .javascript, .typescript, .go, .rust, .java, .kotlin, .c, .cpp, .csharp, .objectiveC, .dart, .scala, .php:
            stateOut = tokenizeCLike(cs, language, stateIn, emit)
        case .python:
            stateOut = tokenizePython(cs, stateIn, emit)
        case .shell:
            stateOut = tokenizeShell(cs, stateIn, emit)
        case .json:
            stateOut = tokenizeJSON(cs, stateIn, emit)
        case .yaml, .toml:
            stateOut = tokenizeYAML(cs, language, stateIn, emit)
        case .xml, .html:
            stateOut = tokenizeMarkup(cs, stateIn, emit)
        case .css:
            stateOut = tokenizeCSS(cs, stateIn, emit)
        case .sql:
            stateOut = tokenizeSQL(cs, stateIn, emit)
        case .lua:
            stateOut = tokenizeLua(cs, stateIn, emit)
        case .ruby:
            stateOut = tokenizeRuby(cs, stateIn, emit)
        }
        return SyntaxLineResult(segments: out, stateOut: stateOut)
    }

    // MARK: shared helpers

    private static func match(_ token: String, _ cs: [Character], _ i: Int) -> Bool {
        let n = cs.count
        guard i + token.count <= n else { return false }
        var k = 0
        for ch in token {
            if cs[i + k] != ch { return false }
            k += 1
        }
        return true
    }

    private static func isIdentStart(_ c: Character) -> Bool {
        c.isLetter || c == "_"
    }

    private static func isIdentPart(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    /// Block-comment state after skipping an over-long line (only delimiter scanning, no tokenizing).
    private static func longLineStateOut(_ line: String, language: SyntaxLanguage, stateIn: UInt8) -> UInt8 {
        let cs = Array(line)
        switch language {
        case .swift, .javascript, .typescript, .go, .rust, .java, .kotlin, .c, .cpp, .csharp, .objectiveC, .dart, .scala, .php, .css:
            return toggleBlockState(cs, open: "/*", close: "*/", stateIn: stateIn, active: 1)
        case .lua:
            return toggleBlockState(cs, open: "--[[", close: "]]", stateIn: stateIn, active: 1)
        case .xml, .html:
            return toggleBlockState(cs, open: "<!--", close: "-->", stateIn: stateIn, active: 4)
        case .python:
            if stateIn == 2 { return countOccurrences(cs, "\"\"\"") % 2 == 1 ? 2 : 0 }
            if stateIn == 3 { return countOccurrences(cs, "'''") % 2 == 1 ? 3 : 0 }
            if countOccurrences(cs, "\"\"\"") % 2 == 1 { return 2 }
            if countOccurrences(cs, "'''") % 2 == 1 { return 3 }
            return 0
        default:
            return 0
        }
    }

    private static func toggleBlockState(_ cs: [Character], open: String, close: String, stateIn: UInt8, active: UInt8) -> UInt8 {
        var inside = stateIn == active
        var i = 0
        let n = cs.count
        while i < n {
            if inside {
                if match(close, cs, i) { inside = false; i += close.count; continue }
            } else if match(open, cs, i) {
                inside = true
                i += open.count
                continue
            }
            i += 1
        }
        return inside ? active : 0
    }

    private static func countOccurrences(_ cs: [Character], _ token: String) -> Int {
        var count = 0
        var i = 0
        while i < cs.count {
            if match(token, cs, i) { count += 1; i += token.count } else { i += 1 }
        }
        return count
    }

    /// Scans a number literal starting at `i`, returns the end index. A leading `+`/`-` is consumed
    /// only when it precedes an actual numeric literal (so YAML list markers and binary operators
    /// stay untouched). Returns `i` when no number starts here.
    private static func scanNumber(_ cs: [Character], _ i: Int) -> Int {
        let n = cs.count
        var j = i
        guard j < n else { return i }
        if cs[j] == "-" || cs[j] == "+" {
            let next = j + 1
            let digitNext = next < n && (cs[next].isNumber || (cs[next] == "." && next + 1 < n && cs[next + 1].isNumber))
            if !digitNext { return i }
            j += 1
        }
        if j >= n { return i }
        if cs[j] == "0", j + 1 < n, "xXbBoO".contains(cs[j + 1]) {
            j += 2
            while j < n, cs[j].isHexDigit || cs[j] == "_" { j += 1 }
            return j
        }
        while j < n, cs[j].isNumber || cs[j] == "_" { j += 1 }
        if j < n, cs[j] == ".", j + 1 < n, cs[j + 1].isNumber {
            j += 1
            while j < n, cs[j].isNumber || cs[j] == "_" { j += 1 }
        }
        if j < n, cs[j] == "e" || cs[j] == "E" {
            var k = j + 1
            if k < n, cs[k] == "+" || cs[k] == "-" { k += 1 }
            if k < n, cs[k].isNumber {
                j = k
                while j < n, cs[j].isNumber { j += 1 }
            }
        }
        while j < n, "uUlLfFdDn".contains(cs[j]) { j += 1 }
        return j
    }

    /// Scans a quoted string starting at the quote `i`, returns the end index (exclusive).
    private static func scanQuoted(_ cs: [Character], _ i: Int, quote: Character, allowEscape: Bool = true) -> Int {
        let n = cs.count
        var j = i + 1
        var escaped = false
        while j < n {
            let ch = cs[j]
            if escaped { escaped = false; j += 1; continue }
            if allowEscape, ch == "\\" { escaped = true; j += 1; continue }
            if ch == quote { return j + 1 }
            j += 1
        }
        return n
    }

    private static func scanBlockCommentEnd(_ cs: [Character], _ i: Int, end: String) -> (end: Int, closed: Bool) {
        let n = cs.count
        var j = i
        let endChars = Array(end)
        while j < n {
            if j + endChars.count <= n {
                var ok = true
                for k in 0..<endChars.count where cs[j + k] != endChars[k] { ok = false; break }
                if ok { return (j + endChars.count, true) }
            }
            j += 1
        }
        return (n, false)
    }

    // MARK: C-like family

    private struct CLikeSpec {
        var keywords: Set<String>
        var types: Set<String>
        var lineComments: [String]
        var block: Bool
        var backtick: Bool
        var dollarIdent: Bool
        var pascalIsType: Bool
        var attributes: Bool
        var caseInsensitive: Bool
    }

    private static let cSpecCache: [SyntaxLanguage: CLikeSpec] = {
        var m: [SyntaxLanguage: CLikeSpec] = [:]
        let common = "if else for while do switch case default break continue return throw throws try catch finally guard defer repeat in as is where nil null true false new delete typeof instanceof void this super self static let var const func function class struct enum protocol extension import package public private internal fileprivate open protected final override abstract interface implements extends async await yield export from of typealias associatedtype operator subscript init deinit get set willSet didSet mutating nonmutating lazy weak unowned convenience required dynamic indirect some any actor"
        m[.swift] = CLikeSpec(
            keywords: sw("\(common) fn match impl trait pub use mod crate loop move ref unsafe macro"),
            types: sw("String Int Double Float Bool Array Dictionary Set Optional Result Void Any AnyObject CGFloat CGSize CGRect URL Data UUID Date Error Codable Equatable Hashable Identifiable ObservableObject View Text Color Image"),
            lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: true, attributes: true, caseInsensitive: false)
        let js = "if else for while do switch case default break continue return throw try catch finally new delete typeof instanceof void this super class extends implements interface function var let const async await yield import export from as in of static get set true false null undefined NaN Infinity enum namespace declare type public private protected readonly abstract"
        m[.javascript] = CLikeSpec(keywords: sw(js), types: sw("String Number Boolean Object Array Map Set Promise Symbol Date RegExp Error JSON Math console window document"), lineComments: ["//"], block: true, backtick: true, dollarIdent: true, pascalIsType: true, attributes: false, caseInsensitive: false)
        m[.typescript] = CLikeSpec(keywords: sw("\(js) interface type enum implements readonly keyof infer is asserts satisfy unknown never any number string boolean bigint symbol object"), types: sw("String Number Boolean Object Array Map Set Promise Record Partial Required Readonly Pick Omit Date RegExp Error JSON Math console"), lineComments: ["//"], block: true, backtick: true, dollarIdent: true, pascalIsType: true, attributes: false, caseInsensitive: false)
        let go = "break default func interface select case defer go map struct chan else goto package switch const fallthrough if range type continue for import return var true false nil iota make new len cap append copy delete panic recover print println error string int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 float32 float64 bool byte rune"
        m[.go] = CLikeSpec(keywords: sw(go), types: sw("string int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 float32 float64 bool byte rune error any"), lineComments: ["//"], block: true, backtick: true, dollarIdent: false, pascalIsType: false, attributes: false, caseInsensitive: false)
        let rs = "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Result Box Some None Ok Err"
        m[.rust] = CLikeSpec(keywords: sw(rs), types: sw("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Result Box HashMap"), lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: true, attributes: true, caseInsensitive: false)
        let java = "abstract assert boolean break byte case catch char class const continue default do double else enum extends final finally float for goto if implements import instanceof int interface long native new package private protected public return short static strictfp super switch synchronized this throw throws transient try void volatile while true false null var record sealed permits yield"
        m[.java] = CLikeSpec(keywords: sw(java), types: sw("String Integer Long Double Float Boolean Character Object List Map Set ArrayList HashMap Optional Stream Exception RuntimeException"), lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: true, attributes: true, caseInsensitive: false)
        m[.kotlin] = CLikeSpec(keywords: sw("\(java) fun val when object companion data sealed suspend lateinit override open internal inline reified init constructor by where"), types: sw("String Int Long Double Float Boolean Char List MutableList Map MutableMap Set Any Unit Nothing Pair Triple Array"), lineComments: ["//"], block: true, backtick: true, dollarIdent: false, pascalIsType: true, attributes: true, caseInsensitive: false)
        let c = "auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while bool true false NULL nullptr class namespace template typename public private protected virtual override friend operator new delete this using try catch throw"
        m[.c] = CLikeSpec(keywords: sw(c), types: sw("size_t ssize_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t FILE bool void char int long short float double unsigned signed"), lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: false, attributes: false, caseInsensitive: false)
        m[.objectiveC] = CLikeSpec(keywords: sw("\(c) id BOOL YES NO nil Nil self super @interface @implementation @end @property @synthesize @dynamic @protocol @class @selector @try @catch @finally @autoreleasepool @synchronized"), types: sw("NSString NSArray NSDictionary NSNumber NSObject NSError NSData NSURL UIView UIViewController CGFloat CGRect CGSize BOOL id Class SEL"), lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: true, attributes: true, caseInsensitive: false)
        m[.cpp] = CLikeSpec(keywords: sw(c), types: sw("size_t string vector map set unordered_map shared_ptr unique_ptr optional string_view wchar_t"), lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: true, attributes: false, caseInsensitive: false)
        m[.csharp] = CLikeSpec(keywords: sw("\(java) namespace using var async await record get set value out ref params is as typeof nameof lock checked unchecked"), types: sw("String Int32 Int64 Double Single Boolean Char Object List Dictionary HashSet Task IEnumerable Exception"), lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: true, attributes: true, caseInsensitive: false)
        m[.dart] = CLikeSpec(keywords: sw("\(java) var late final async await Future Stream mixin extension on required show hide"), types: sw("String int double bool List Map Set Future Stream Object dynamic void Duration DateTime"), lineComments: ["//"], block: true, backtick: false, dollarIdent: true, pascalIsType: true, attributes: true, caseInsensitive: false)
        m[.scala] = CLikeSpec(keywords: sw("\(java) def val var trait object case match with sealed implicit lazy override extends"), types: sw("String Int Long Double Float Boolean Unit Option Some None List Seq Map Set Vector Future Try Either"), lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: true, attributes: true, caseInsensitive: false)
        m[.php] = CLikeSpec(keywords: sw("abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile eval exit extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or print private protected public require require_once return static switch throw trait try unset use var while xor yield true false null __construct __destruct"), types: sw("string int float bool array object mixed void iterable self parent static"), lineComments: ["//", "#"], block: true, backtick: false, dollarIdent: true, pascalIsType: true, attributes: false, caseInsensitive: false)
        return m
    }()

    private static func specFor(_ lang: SyntaxLanguage) -> CLikeSpec {
        cSpecCache[lang] ?? CLikeSpec(keywords: [], types: [], lineComments: ["//"], block: true, backtick: false, dollarIdent: false, pascalIsType: true, attributes: false, caseInsensitive: false)
    }

    private static func tokenizeCLike(_ cs: [Character], _ lang: SyntaxLanguage, _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let spec = specFor(lang)
        let n = cs.count
        var i = 0
        var state = stateIn
        let isObjC = lang == .objectiveC
        while i < n {
            if state == 1 {
                let (end, closed) = scanBlockCommentEnd(cs, i, end: "*/")
                emit(String(cs[i..<end]), SyntaxTheme.comment)
                i = end
                state = closed ? 0 : 1
                continue
            }
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            // line comments
            var isLineComment = false
            for lc in spec.lineComments where match(lc, cs, i) {
                isLineComment = true
                break
            }
            if isLineComment && !(isObjC && c == "@") {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                i = n
                break
            }
            if spec.block, c == "/", i + 1 < n, cs[i + 1] == "*" {
                state = 1
                emit("/*", SyntaxTheme.comment)
                i += 2
                continue
            }
            // Swift / Objective-C attributes, Rust attributes
            if spec.attributes, c == "@" {
                var j = i + 1
                while j < n, isIdentPart(cs[j]) { j += 1 }
                let raw = String(cs[i..<j])
                // Objective-C directives (@interface, @implementation, @end, @property …) are
                // keywords, not attributes.
                emit(raw, isObjC && spec.keywords.contains(raw) ? SyntaxTheme.keyword : SyntaxTheme.attribute)
                i = j
                continue
            }
            if lang == .rust, c == "#", i + 1 < n, cs[i + 1] == "[" {
                emit("#[", SyntaxTheme.attribute)
                i += 2
                continue
            }
            // Rust lifetimes (`'a`, `'static`) look like unterminated char literals; only `'x'` /
            // `'\n'` are char literals, everything else is a lifetime.
            if lang == .rust, c == "'" {
                let isCharLiteral = (i + 2 < n && cs[i + 2] == "'") || (i + 1 < n && cs[i + 1] == "\\")
                if !isCharLiteral {
                    var j = i + 1
                    while j < n, isIdentPart(cs[j]) { j += 1 }
                    let end = j > i + 1 ? j : i + 1
                    emit(String(cs[i..<end]), SyntaxTheme.type)
                    i = end
                    continue
                }
            }
            // strings
            if c == "\"" || c == "'" || (spec.backtick && c == "`") {
                if spec.backtick && c == "`" {
                    var j = i + 1
                    while j < n, cs[j] != "`" { j += 1 }
                    let end = min(j + 1, n)
                    emit(String(cs[i..<end]), SyntaxTheme.string)
                    i = end
                    continue
                }
                // C char literal: 'a' / '\n'
                let end = scanQuoted(cs, i, quote: c)
                emit(String(cs[i..<end]), SyntaxTheme.string)
                i = end
                continue
            }
            // numbers
            if c.isNumber || (c == "." && i + 1 < n && cs[i + 1].isNumber) {
                let end = scanNumber(cs, i)
                emit(String(cs[i..<end]), SyntaxTheme.number)
                i = end
                continue
            }
            // identifiers
            if isIdentStart(c) || (spec.dollarIdent && c == "$") || (lang == .php && c == "$") || (isObjC && c == "@") {
                var j = i
                if c == "$" || (isObjC && c == "@") { j += 1 }
                if j < n, isIdentStart(cs[j]) || (cs[j].isNumber) {
                    while j < n, isIdentPart(cs[j]) { j += 1 }
                } else if j == i {
                    j += 1
                }
                let raw = String(cs[i..<j])
                let word = raw.hasPrefix("$") || raw.hasPrefix("@") ? String(raw.dropFirst()) : raw
                let key = spec.caseInsensitive ? word.lowercased() : word
                var k = j
                while k < n, cs[k] == " " || cs[k] == "\t" { k += 1 }
                let next: Character = k < n ? cs[k] : " "
                var color = SyntaxTheme.plain
                if spec.keywords.contains(key) {
                    color = SyntaxTheme.keyword
                } else if spec.types.contains(key) {
                    color = SyntaxTheme.type
                } else if next == "(" {
                    color = SyntaxTheme.function
                } else if raw.hasPrefix("$") || raw.hasPrefix("@") {
                    color = SyntaxTheme.property
                } else if i > 0, cs[i - 1] == "." {
                    color = SyntaxTheme.property
                } else if spec.pascalIsType, let f = word.first, f.isUppercase, word.count > 1, word.contains(where: { $0.isLowercase }) {
                    color = SyntaxTheme.type
                } else if spec.caseInsensitive, key == "true" || key == "false" || key == "null" {
                    color = SyntaxTheme.keyword
                }
                emit(raw, color)
                i = j
                continue
            }
            // punctuation / operators
            if "(){}[],;:.".contains(c) {
                emit(String(c), SyntaxTheme.punctuation)
                i += 1
                continue
            }
            if "+-*/%=<>!&|^~?".contains(c) {
                emit(String(c), SyntaxTheme.op)
                i += 1
                continue
            }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return state
    }

    // MARK: Python

    private static let pyKeywords = sw("False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case")
    private static let pyBuiltins = sw("abs all any bin bool bytearray bytes callable chr dict dir divmod enumerate eval exec filter float format frozenset getattr hasattr hash hex id input int isinstance issubclass iter len list map max min next object oct open ord pow print property range repr reversed round set setattr slice sorted staticmethod str sum super tuple type vars zip Exception ValueError TypeError KeyError IndexError RuntimeError AttributeError OSError NotImplementedError StopIteration")

    private static func tokenizePython(_ cs: [Character], _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        var state = stateIn // 2 = """, 3 = '''
        var prevKeyword = ""
        while i < n {
            if state == 2 || state == 3 {
                let endStr = state == 2 ? "\"\"\"" : "'''"
                let (end, closed) = scanBlockCommentEnd(cs, i, end: endStr)
                emit(String(cs[i..<end]), SyntaxTheme.string)
                i = end
                state = closed ? 0 : state
                continue
            }
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            if c == "#" {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                break
            }
            if c == "@", i + 1 < n, isIdentStart(cs[i + 1]) {
                var j = i + 1
                while j < n, isIdentPart(cs[j]) || cs[j] == "." { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.attribute)
                i = j
                continue
            }
            // string with optional prefix (f, r, b, u)
            if c == "\"" || c == "'" {
                if match(String(repeating: c, count: 3), cs, i) {
                    state = c == "\"" ? 2 : 3
                    emit(String(repeating: c, count: 3), SyntaxTheme.string)
                    i += 3
                    continue
                }
                let end = scanQuoted(cs, i, quote: c)
                emit(String(cs[i..<end]), SyntaxTheme.string)
                i = end
                continue
            }
            if isIdentStart(c) {
                var j = i
                while j < n, isIdentPart(cs[j]) { j += 1 }
                let word = String(cs[i..<j])
                // prefixed string: f"..." / r'...' / rb"..."
                if j < n, cs[j] == "\"" || cs[j] == "'", ["f", "r", "b", "u", "fr", "rf", "br", "rb"].contains(word.lowercased()) {
                    let q = cs[j]
                    if match(String(repeating: q, count: 3), cs, j) {
                        state = q == "\"" ? 2 : 3
                        emit(String(cs[i..<(j + 3)]), SyntaxTheme.string)
                        i = j + 3
                        continue
                    }
                    let end = scanQuoted(cs, j, quote: q)
                    emit(String(cs[i..<end]), SyntaxTheme.string)
                    i = end
                    continue
                }
                var k = j
                while k < n, cs[k] == " " || cs[k] == "\t" { k += 1 }
                let next: Character = k < n ? cs[k] : " "
                var color = SyntaxTheme.plain
                if pyKeywords.contains(word) {
                    color = SyntaxTheme.keyword
                } else if prevKeyword == "def" {
                    color = SyntaxTheme.function
                } else if prevKeyword == "class" {
                    color = SyntaxTheme.type
                } else if prevKeyword == "import" || prevKeyword == "from" {
                    color = SyntaxTheme.plain
                } else if pyBuiltins.contains(word) {
                    if next == "(" { color = SyntaxTheme.function } else { color = SyntaxTheme.type }
                } else if next == "(" {
                    color = SyntaxTheme.function
                } else if let f = word.first, f.isUppercase {
                    color = SyntaxTheme.type
                }
                emit(word, color)
                prevKeyword = (word == "def" || word == "class" || word == "import" || word == "from") ? word : ""
                i = j
                continue
            }
            if c.isNumber || (c == "." && i + 1 < n && cs[i + 1].isNumber) {
                let end = scanNumber(cs, i)
                emit(String(cs[i..<end]), SyntaxTheme.number)
                i = end
                continue
            }
            if "(){}[],;:.".contains(c) {
                emit(String(c), SyntaxTheme.punctuation)
                i += 1
                continue
            }
            if "+-*/%=<>!&|^~@".contains(c) {
                emit(String(c), SyntaxTheme.op)
                i += 1
                continue
            }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return state
    }

    // MARK: Shell

    private static let shKeywords = sw("if then else elif fi case esac for while until do done in function select time coproc return exit break continue local export readonly declare typeset unset shift trap eval exec set source alias")
    private static let shBuiltins = sw("echo printf cd pwd read test true false pwd ls cat grep sed awk find xargs wc head tail sort uniq cut tr mkdir rm cp mv ln chmod chown touch basename dirname date env which command type getopts umask ulimit wait jobs kill")

    private static func tokenizeShell(_ cs: [Character], _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        while i < n {
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            if c == "#", i == 0 || cs[i - 1] == " " || cs[i - 1] == "\t" || cs[i - 1] == ";" {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                break
            }
            if c == "\"" || c == "'" {
                let end = scanQuoted(cs, i, quote: c)
                emit(String(cs[i..<end]), SyntaxTheme.string)
                i = end
                continue
            }
            if c == "$" {
                var j = i + 1
                if j < n, cs[j] == "{" {
                    while j < n, cs[j] != "}" { j += 1 }
                    if j < n { j += 1 }
                } else if j < n, cs[j] == "(" {
                    while j < n, cs[j] != ")" { j += 1 }
                    if j < n { j += 1 }
                } else {
                    while j < n, isIdentPart(cs[j]) || cs[j].isNumber || "#?@*!$-".contains(cs[j]) { j += 1 }
                }
                emit(String(cs[i..<j]), SyntaxTheme.property)
                i = j
                continue
            }
            if c == "-", i == 0 || cs[i - 1] == " " || cs[i - 1] == "\t" || cs[i - 1] == "=" || cs[i - 1] == "|" || cs[i - 1] == "(" {
                var j = i + 1
                while j < n, isIdentPart(cs[j]) || cs[j] == "-" { j += 1 }
                if j > i + 1 {
                    emit(String(cs[i..<j]), SyntaxTheme.attribute)
                    i = j
                    continue
                }
            }
            if isIdentStart(c) {
                var j = i
                while j < n, isIdentPart(cs[j]) || cs[j] == "-" || cs[j] == "." || cs[j] == "/" { j += 1 }
                let word = String(cs[i..<j])
                var color = SyntaxTheme.plain
                if shKeywords.contains(word) {
                    color = SyntaxTheme.keyword
                } else if shBuiltins.contains(word) {
                    color = SyntaxTheme.function
                } else if word.contains("/") {
                    color = SyntaxTheme.function
                }
                emit(word, color)
                i = j
                continue
            }
            if c.isNumber {
                let end = scanNumber(cs, i)
                emit(String(cs[i..<end]), SyntaxTheme.number)
                i = end
                continue
            }
            if "|&;<>()".contains(c) {
                emit(String(c), SyntaxTheme.op)
                i += 1
                continue
            }
            if "{}[]".contains(c) {
                emit(String(c), SyntaxTheme.punctuation)
                i += 1
                continue
            }
            if c == "=" {
                emit(String(c), SyntaxTheme.op)
                i += 1
                continue
            }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return 0
    }

    // MARK: JSON

    private static func tokenizeJSON(_ cs: [Character], _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        while i < n {
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            if c == "/", i + 1 < n, cs[i + 1] == "/" {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                break
            }
            if c == "\"" {
                let end = scanQuoted(cs, i, quote: "\"")
                var k = end
                while k < n, cs[k] == " " || cs[k] == "\t" { k += 1 }
                let isKey = k < n && cs[k] == ":"
                emit(String(cs[i..<end]), isKey ? SyntaxTheme.property : SyntaxTheme.string)
                i = end
                continue
            }
            if c == "-" || c == "+" || c.isNumber {
                let end = scanNumber(cs, i)
                if end > i {
                    emit(String(cs[i..<end]), SyntaxTheme.number)
                    i = end
                    continue
                }
            }
            if isIdentStart(c) {
                var j = i
                while j < n, isIdentPart(cs[j]) { j += 1 }
                let word = String(cs[i..<j])
                emit(word, ["true", "false", "null"].contains(word) ? SyntaxTheme.keyword : SyntaxTheme.plain)
                i = j
                continue
            }
            if "{}[],:".contains(c) {
                emit(String(c), SyntaxTheme.punctuation)
                i += 1
                continue
            }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return 0
    }

    // MARK: YAML / TOML

    private static func tokenizeYAML(_ cs: [Character], _ language: SyntaxLanguage, _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        // Leading key (YAML: `key:` / `- key:`; TOML: `key =`) gets property color.
        var k = 0
        while k < n, cs[k] == " " || cs[k] == "\t" { k += 1 }
        if language == .toml, k < n, cs[k] == "[", let close = cs[k...].firstIndex(of: "]") {
            emit(String(cs[0..<k]), SyntaxTheme.plain)
            emit(String(cs[k...close]), SyntaxTheme.type)
            emit(String(cs[(close + 1)...]), SyntaxTheme.plain)
            return 0
        }
        // Skip list marker for YAML
        var keyStart = k
        if language == .yaml, keyStart + 1 < n, cs[keyStart] == "-", cs[keyStart + 1] == " " {
            keyStart += 2
        }
        var keyEnd = keyStart
        while keyEnd < n, cs[keyEnd] != " " && cs[keyEnd] != "\t" && cs[keyEnd] != ":" && cs[keyEnd] != "=" && cs[keyEnd] != "#" { keyEnd += 1 }
        var p = keyEnd
        while p < n, cs[p] == " " || cs[p] == "\t" { p += 1 }
        let sep: Character? = p < n ? cs[p] : nil
        let hasKey = keyEnd > keyStart && ((language == .yaml && sep == ":") || (language == .toml && sep == "="))
        if hasKey {
            emit(String(cs[0..<keyStart]), SyntaxTheme.plain)
            let key = String(cs[keyStart..<keyEnd])
            emit(key, (key.hasPrefix("\"") || key.hasPrefix("'")) ? SyntaxTheme.string : SyntaxTheme.property)
            emit(String(cs[keyEnd...p]), SyntaxTheme.plain)
            i = p + 1
        }
        while i < n {
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            if language == .toml, c == "#", i == 0 || cs[i - 1] == " " || cs[i - 1] == "\t" || cs[i - 1] == "=" || cs[i - 1] == "," {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                break
            }
            if language == .yaml, c == "#", i == 0 || cs[i - 1] == " " || cs[i - 1] == "\t" {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                break
            }
            if c == "\"" || c == "'" {
                let end = scanQuoted(cs, i, quote: c)
                emit(String(cs[i..<end]), SyntaxTheme.string)
                i = end
                continue
            }
            if c == "-" || c == "+" || c.isNumber {
                let end = scanNumber(cs, i)
                if end > i {
                    emit(String(cs[i..<end]), SyntaxTheme.number)
                    i = end
                    continue
                }
            }
            if isIdentStart(c) {
                var j = i
                while j < n, isIdentPart(cs[j]) || cs[j] == "-" || cs[j] == "." || cs[j] == "/" { j += 1 }
                let word = String(cs[i..<j])
                let lower = word.lowercased()
                var color = SyntaxTheme.plain
                if ["true", "false", "null", "yes", "no", "on", "off", "~"].contains(lower) {
                    color = SyntaxTheme.keyword
                } else if language == .yaml, j < n, cs[j] == ":" {
                    color = SyntaxTheme.property
                }
                emit(word, color)
                i = j
                continue
            }
            if "[]{}:,=".contains(c) {
                emit(String(c), SyntaxTheme.punctuation)
                i += 1
                continue
            }
            if c == "-" {
                emit(String(c), SyntaxTheme.op)
                i += 1
                continue
            }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return 0
    }

    // MARK: XML / HTML

    private static func tokenizeMarkup(_ cs: [Character], _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        // 4 = inside <!-- -->, 5 = inside a tag that continues on the next line
        var state = stateIn
        while i < n {
            if state == 4 {
                let (end, closed) = scanBlockCommentEnd(cs, i, end: "-->")
                emit(String(cs[i..<end]), SyntaxTheme.comment)
                i = end
                state = closed ? 0 : 4
                continue
            }
            if state == 5 {
                let c = cs[i]
                if c == ">" {
                    emit(">", SyntaxTheme.punctuation)
                    i += 1
                    state = 0
                    continue
                }
                if c == "/", i + 1 < n, cs[i + 1] == ">" {
                    emit("/>", SyntaxTheme.punctuation)
                    i += 2
                    state = 0
                    continue
                }
                if c == "\"" || c == "'" {
                    let end = scanQuoted(cs, i, quote: c)
                    emit(String(cs[i..<end]), SyntaxTheme.string)
                    i = end
                    continue
                }
                if c == "=" {
                    emit("=", SyntaxTheme.op)
                    i += 1
                    continue
                }
                if isIdentStart(c) {
                    var j = i
                    while j < n, isIdentPart(cs[j]) || cs[j] == "-" || cs[j] == ":" || cs[j] == "." { j += 1 }
                    emit(String(cs[i..<j]), SyntaxTheme.property)
                    i = j
                    continue
                }
                emit(String(c), SyntaxTheme.plain)
                i += 1
                continue
            }
            let c = cs[i]
            if c == "<" {
                if match("<!--", cs, i) {
                    state = 4
                    emit("<!--", SyntaxTheme.comment)
                    i += 4
                    continue
                }
                if match("<![CDATA[", cs, i) {
                    let (end, closed) = scanBlockCommentEnd(cs, i + 9, end: "]]>")
                    emit(String(cs[i..<end]), SyntaxTheme.string)
                    i = end
                    if !closed { return 0 }
                    continue
                }
                if i + 1 < n, cs[i + 1] == "!" || cs[i + 1] == "?" {
                    var j = i + 2
                    while j < n, cs[j] != ">" { j += 1 }
                    let end = min(j + 1, n)
                    emit(String(cs[i..<end]), SyntaxTheme.keyword)
                    i = end
                    continue
                }
                // Only `<` followed by a tag name or `/` opens a tag; text like `a < b` stays text.
                let nextIsTag = i + 1 < n && (isIdentStart(cs[i + 1]) || cs[i + 1] == "/")
                if nextIsTag {
                    var j = i + 1
                    if j < n, cs[j] == "/" { j += 1 }
                    let afterSlashIdent = j < n && isIdentStart(cs[j])
                    if afterSlashIdent || j == i + 1 {
                        emit(String(cs[i..<j]), SyntaxTheme.punctuation)
                        let nameStart = j
                        while j < n, isIdentPart(cs[j]) || cs[j] == "-" || cs[j] == ":" || cs[j] == "." { j += 1 }
                        if j > nameStart { emit(String(cs[nameStart..<j]), SyntaxTheme.keyword) }
                        i = j
                        state = 5
                        continue
                    }
                }
                emit(String(c), SyntaxTheme.plain)
                i += 1
                continue
            }
            // text content
            if c == "&" {
                var j = i + 1
                while j < n, cs[j] != ";" && cs[j] != " " && j - i < 12 { j += 1 }
                if j < n, cs[j] == ";" {
                    emit(String(cs[i...j]), SyntaxTheme.number)
                    i = j + 1
                    continue
                }
            }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return state
    }

    // MARK: CSS / SCSS

    private static func tokenizeCSS(_ cs: [Character], _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        var state = stateIn // 1 = /* */
        var inBlock = false
        while i < n {
            if state == 1 {
                let (end, closed) = scanBlockCommentEnd(cs, i, end: "*/")
                emit(String(cs[i..<end]), SyntaxTheme.comment)
                i = end
                state = closed ? 0 : 1
                continue
            }
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            if c == "/", i + 1 < n, cs[i + 1] == "*" {
                state = 1
                emit("/*", SyntaxTheme.comment)
                i += 2
                continue
            }
            if c == "/", i + 1 < n, cs[i + 1] == "/" {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                break
            }
            if c == "\"" || c == "'" {
                let end = scanQuoted(cs, i, quote: c)
                emit(String(cs[i..<end]), SyntaxTheme.string)
                i = end
                continue
            }
            if c == "{" { inBlock = true; emit("{", SyntaxTheme.punctuation); i += 1; continue }
            if c == "}" { inBlock = false; emit("}", SyntaxTheme.punctuation); i += 1; continue }
            if c == "#" {
                var j = i + 1
                while j < n, cs[j].isHexDigit { j += 1 }
                if j > i + 1, j == n || !isIdentPart(cs[j]) {
                    emit(String(cs[i..<j]), SyntaxTheme.number)
                    i = j
                    continue
                }
            }
            if c == "@", i + 1 < n, isIdentStart(cs[i + 1]) {
                var j = i + 1
                while j < n, isIdentPart(cs[j]) || cs[j] == "-" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.keyword)
                i = j
                continue
            }
            if c == "!" {
                var j = i + 1
                while j < n, cs[j].isLetter { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.keyword)
                i = j
                continue
            }
            if c.isNumber {
                var j = i
                while j < n, cs[j].isNumber || cs[j] == "." || cs[j] == "%" { j += 1 }
                while j < n, cs[j].isLetter { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.number)
                i = j
                continue
            }
            if isIdentStart(c) || c == "-" || c == "." || c == "#" {
                var j = i
                if cs[j] == "-" || cs[j] == "." || cs[j] == "#" { j += 1 }
                while j < n, isIdentPart(cs[j]) || cs[j] == "-" { j += 1 }
                let raw = String(cs[i..<j])
                var k = j
                while k < n, cs[k] == " " || cs[k] == "\t" { k += 1 }
                let next: Character = k < n ? cs[k] : " "
                var color = SyntaxTheme.plain
                if inBlock, next == ":" {
                    color = raw.hasPrefix("--") || isIdentStart(raw.first ?? " ") ? SyntaxTheme.property : SyntaxTheme.plain
                } else if raw.hasPrefix(".") || raw.hasPrefix("#") {
                    color = SyntaxTheme.type
                } else if next == "(" {
                    color = SyntaxTheme.function
                } else if ["important", "and", "not", "only", "from", "to"].contains(raw.lowercased()) && raw.hasPrefix("-") == false {
                    color = SyntaxTheme.keyword
                }
                emit(raw, color)
                i = j
                continue
            }
            if ":;,()".contains(c) {
                emit(String(c), SyntaxTheme.punctuation)
                i += 1
                continue
            }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return state
    }

    // MARK: SQL

    private static let sqlKeywords = sw("select from where insert into values update set delete create table alter drop index view join left right inner outer full on as and or not null is in like between group by order having limit offset distinct union all case when then else end primary key foreign references default unique check constraint exists asc desc count sum avg min max begin commit rollback transaction if replace trigger procedure function returns declare")

    private static func tokenizeSQL(_ cs: [Character], _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        var state = stateIn
        while i < n {
            if state == 1 {
                let (end, closed) = scanBlockCommentEnd(cs, i, end: "*/")
                emit(String(cs[i..<end]), SyntaxTheme.comment)
                i = end
                state = closed ? 0 : 1
                continue
            }
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            if c == "-", i + 1 < n, cs[i + 1] == "-" {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                break
            }
            if c == "/", i + 1 < n, cs[i + 1] == "*" {
                state = 1
                emit("/*", SyntaxTheme.comment)
                i += 2
                continue
            }
            if c == "'" || c == "\"" || c == "`" {
                let end = scanQuoted(cs, i, quote: c)
                emit(String(cs[i..<end]), c == "'" ? SyntaxTheme.string : SyntaxTheme.type)
                i = end
                continue
            }
            if c.isNumber {
                let end = scanNumber(cs, i)
                emit(String(cs[i..<end]), SyntaxTheme.number)
                i = end
                continue
            }
            if isIdentStart(c) {
                var j = i
                while j < n, isIdentPart(cs[j]) { j += 1 }
                let word = String(cs[i..<j])
                var k = j
                while k < n, cs[k] == " " || cs[k] == "\t" { k += 1 }
                let next: Character = k < n ? cs[k] : " "
                let color: Color
                if sqlKeywords.contains(word.lowercased()) {
                    color = SyntaxTheme.keyword
                } else if next == "(" {
                    color = SyntaxTheme.function
                } else {
                    color = SyntaxTheme.plain
                }
                emit(word, color)
                i = j
                continue
            }
            if "(),;.".contains(c) {
                emit(String(c), SyntaxTheme.punctuation)
                i += 1
                continue
            }
            if "=<>!+-*/%".contains(c) {
                emit(String(c), SyntaxTheme.op)
                i += 1
                continue
            }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return state
    }

    // MARK: Lua

    private static let luaKeywords = sw("and break do else elseif end false for function goto if in local nil not or repeat return then true until while self")

    private static func tokenizeLua(_ cs: [Character], _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        var state = stateIn // 1 = --[[ ]]
        while i < n {
            if state == 1 {
                let (end, closed) = scanBlockCommentEnd(cs, i, end: "]]")
                emit(String(cs[i..<end]), SyntaxTheme.comment)
                i = end
                state = closed ? 0 : 1
                continue
            }
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            if c == "-", i + 1 < n, cs[i + 1] == "-" {
                if match("--[[", cs, i) {
                    state = 1
                    emit("--[[", SyntaxTheme.comment)
                    i += 4
                } else {
                    emit(String(cs[i..<n]), SyntaxTheme.comment)
                    break
                }
                continue
            }
            if c == "\"" || c == "'" {
                let end = scanQuoted(cs, i, quote: c)
                emit(String(cs[i..<end]), SyntaxTheme.string)
                i = end
                continue
            }
            if c.isNumber {
                let end = scanNumber(cs, i)
                emit(String(cs[i..<end]), SyntaxTheme.number)
                i = end
                continue
            }
            if isIdentStart(c) {
                var j = i
                while j < n, isIdentPart(cs[j]) { j += 1 }
                let word = String(cs[i..<j])
                var k = j
                while k < n, cs[k] == " " || cs[k] == "\t" { k += 1 }
                let next: Character = k < n ? cs[k] : " "
                let color: Color
                if luaKeywords.contains(word) {
                    color = SyntaxTheme.keyword
                } else if next == "(" {
                    color = SyntaxTheme.function
                } else if ["string", "table", "math", "io", "os", "print", "pairs", "ipairs", "tostring", "tonumber", "require"].contains(word) {
                    color = SyntaxTheme.type
                } else {
                    color = SyntaxTheme.plain
                }
                emit(word, color)
                i = j
                continue
            }
            if "(){}[],;:.".contains(c) { emit(String(c), SyntaxTheme.punctuation); i += 1; continue }
            if "=<>+-*/%#~".contains(c) { emit(String(c), SyntaxTheme.op); i += 1; continue }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return state
    }

    // MARK: Ruby

    private static let rbKeywords = sw("BEGIN END alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield require require_relative include extend attr_accessor attr_reader attr_writer")

    private static func tokenizeRuby(_ cs: [Character], _ stateIn: UInt8, _ emit: (String, Color) -> Void) -> UInt8 {
        let n = cs.count
        var i = 0
        while i < n {
            let c = cs[i]
            if c == " " || c == "\t" {
                var j = i
                while j < n, cs[j] == " " || cs[j] == "\t" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.plain)
                i = j
                continue
            }
            if c == "#" {
                emit(String(cs[i..<n]), SyntaxTheme.comment)
                break
            }
            if c == "\"" || c == "'" {
                let end = scanQuoted(cs, i, quote: c)
                emit(String(cs[i..<end]), SyntaxTheme.string)
                i = end
                continue
            }
            if c == ":", i + 1 < n, isIdentStart(cs[i + 1]), i == 0 || cs[i - 1] == " " || cs[i - 1] == "(" || cs[i - 1] == "," {
                var j = i + 1
                while j < n, isIdentPart(cs[j]) || cs[j] == "!" || cs[j] == "?" { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.property)
                i = j
                continue
            }
            if c == "@" || c == "$" {
                var j = i + 1
                while j < n, isIdentPart(cs[j]) { j += 1 }
                emit(String(cs[i..<j]), SyntaxTheme.property)
                i = j
                continue
            }
            if c.isNumber {
                let end = scanNumber(cs, i)
                emit(String(cs[i..<end]), SyntaxTheme.number)
                i = end
                continue
            }
            if isIdentStart(c) {
                var j = i
                while j < n, isIdentPart(cs[j]) || cs[j] == "?" || cs[j] == "!" { j += 1 }
                let word = String(cs[i..<j])
                var k = j
                while k < n, cs[k] == " " || cs[k] == "\t" { k += 1 }
                let next: Character = k < n ? cs[k] : " "
                let color: Color
                if rbKeywords.contains(word) {
                    color = SyntaxTheme.keyword
                } else if next == "(" {
                    color = SyntaxTheme.function
                } else if let f = word.first, f.isUppercase {
                    color = SyntaxTheme.type
                } else {
                    color = SyntaxTheme.plain
                }
                emit(word, color)
                i = j
                continue
            }
            if "(){}[],;:.".contains(c) { emit(String(c), SyntaxTheme.punctuation); i += 1; continue }
            if "=<>+-*/%&|^!~".contains(c) { emit(String(c), SyntaxTheme.op); i += 1; continue }
            emit(String(c), SyntaxTheme.plain)
            i += 1
        }
        return 0
    }
}
