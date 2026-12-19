import SwiftUI

// MARK: - Palette (mirrors prototype/style.css v3 tokens)

enum Palette {
    static let bg = Color(hex: 0x07080C)
    static let surface = Color(hex: 0x0F1117)
    static let surface2 = Color(hex: 0x161922)
    static let surface3 = Color(hex: 0x1D2130)
    static let line = Color.white.opacity(0.08)
    static let line2 = Color.white.opacity(0.14)
    static let text = Color(hex: 0xE9ECF3)
    static let muted = Color(hex: 0x8991A3)
    static let faint = Color(hex: 0x5D6577)
    static let accent = Color(hex: 0x4D6BFE)
    static let accentInk = Color(hex: 0x9DB0FF)
    static let green = Color(hex: 0x30D158)
    static let amber = Color(hex: 0xFF9F0A)
    static let red = Color(hex: 0xFF453A)
    static let purple = Color(hex: 0xBF5AF2)
}

extension Color {
    init(hex: Int, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

/// Semantic tone shared by pills, toasts and dividers.
enum Tone: Equatable {
    case neutral
    case accent
    case green
    case amber
    case red
    case purple

    var color: Color {
        switch self {
        case .neutral: return Palette.muted
        case .accent: return Palette.accentInk
        case .green: return Palette.green
        case .amber: return Palette.amber
        case .red: return Palette.red
        case .purple: return Palette.purple
        }
    }
    var bg: Color { color.opacity(0.14) }
    var stroke: Color { color.opacity(0.38) }
}

// MARK: - Typography

enum Typo {
    static func title(_ size: CGFloat = 17) -> Font { Font.dshScaled(size: size, weight: .semibold) }
    static func body(_ size: CGFloat = 15) -> Font { Font.dshScaled(size: size, weight: .regular) }
    static func small(_ size: CGFloat = 12) -> Font { Font.dshScaled(size: size, weight: .regular) }
    static func medium(_ size: CGFloat = 13) -> Font { Font.dshScaled(size: size, weight: .medium) }
    static func bold(_ size: CGFloat = 15) -> Font { Font.dshScaled(size: size, weight: .semibold) }
    static func mono(_ size: CGFloat = 12.5) -> Font { Font.dshScaled(size: size, weight: .regular, design: .monospaced) }
    static func monoBold(_ size: CGFloat = 12.5) -> Font { Font.dshScaled(size: size, weight: .semibold, design: .monospaced) }
}

// MARK: - Formatting helpers

enum Fmt {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let timeSecondsFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// Chinese short date-time, e.g. "12月19日 11:25".
    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    /// English short date-time, e.g. "Dec 19, 11:25".
    private static let dateTimeFormatterEn: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()

    static func clock(_ ms: Double?) -> String {
        guard let ms else { return "" }
        let date = Date(timeIntervalSinceMilliseconds: ms)
        let cal = Calendar.current
        if cal.isDateInToday(date) { return timeFormatter.string(from: date) }
        if cal.isDateInYesterday(date) { return L10n.t("昨天 ") + timeFormatter.string(from: date) }
        return (L10n.isEnglish ? dateTimeFormatterEn : dateTimeFormatter).string(from: date)
    }

    static func clockSeconds(_ ms: Double?) -> String {
        guard let ms else { return "" }
        return timeSecondsFormatter.string(from: Date(timeIntervalSinceMilliseconds: ms))
    }

    static func relative(_ ms: Double?) -> String {
        guard let ms else { return "" }
        let diff = Date().timeIntervalSince1970 - ms / 1000
        if diff < 45 { return L10n.t("刚刚") }
        if diff < 3600 { return L10n.f("%@ 分钟前", "\(Int(diff / 60))") }
        if diff < 86400 { return L10n.f("%@ 小时前", "\(Int(diff / 3600))") }
        if diff < 86400 * 2 { return L10n.t("昨天") }
        if diff < 86400 * 7 { return L10n.f("%@ 天前", "\(Int(diff / 86400))") }
        return clock(ms)
    }

    static func duration(_ ms: Int?) -> String {
        guard let ms else { return "" }
        if ms < 1000 { return "\(ms) ms" }
        return String(format: "%.2f s", Double(ms) / 1000)
    }

    static func bytes(_ n: Int?) -> String {
        guard let n else { return "" }
        if n < 1024 { return "\(n) B" }
        if n < 1024 * 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
        if n < 1024 * 1024 * 1024 { return String(format: "%.1f MB", Double(n) / 1024 / 1024) }
        return String(format: "%.2f GB", Double(n) / 1024 / 1024 / 1024)
    }

    static func seconds(_ ms: Double?) -> String {
        guard let ms else { return "0" }
        let s = max(0, Int((Date().timeIntervalSince1970 - ms / 1000).rounded()))
        if s < 60 { return L10n.f("%@ 秒", "\(s)") }
        if s < 3600 { return L10n.f("%@ 分 %@ 秒", "\(s / 60)", "\(s % 60)") }
        return L10n.f("%@ 小时 %@ 分", "\(s / 3600)", "\((s % 3600) / 60)")
    }
}

extension Date {
    init(timeIntervalSinceMilliseconds ms: Double) {
        self.init(timeIntervalSince1970: ms / 1000)
    }
    var millisecondsSince1970: Double { timeIntervalSince1970 * 1000 }
}

enum PathUtil {
    static func baseName(_ path: String) -> String {
        let p = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return p.split(separator: "/").last.map(String.init) ?? path
    }
    static func fileExtension(_ path: String) -> String {
        (path as NSString).pathExtension.lowercased()
    }
    static func isImage(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "webp", "gif", "bmp", "svg", "ico", "heic"].contains(fileExtension(path))
    }
    static func isImageMime(_ mime: String) -> Bool {
        mime.lowercased().hasPrefix("image/") && !mime.lowercased().contains("svg")
    }
}
