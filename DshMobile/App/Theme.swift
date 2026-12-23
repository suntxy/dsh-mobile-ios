import SwiftUI

// MARK: - Palette (dark = original dsh mobile look, light = DeepSeek Harness design tokens)

/// Dynamic palette. Every token resolves against `AppSettings.shared.theme`; changing the theme
/// bumps `settings.revision`, which rebuilds the view tree so all tokens re-resolve.
enum Palette {
    static var isDark: Bool { AppSettings.shared.effectiveIsDark }

    private static func pick(_ dark: Int, _ light: Int) -> Color {
        Color(hex: isDark ? dark : light)
    }

    // Surfaces: light uses white canvas, neutral-bluish-50 panels, neutral-bluish-60/150 inputs.
    static var bg: Color { pick(0x07080C, 0xFFFFFF) }
    static var surface: Color { pick(0x0F1117, 0xF9FAFB) }
    static var surface2: Color { pick(0x161922, 0xF5F6F7) }
    static var surface3: Color { pick(0x1D2130, 0xE9ECF2) }

    // Borders: light uses rgba(0,0,0,0.08) / rgba(0,0,0,0.14) per dsh border-l2/l4.
    static var line: Color { isDark ? Color.white.opacity(0.08) : Color(hex: 0x0F1115, alpha: 0.08) }
    static var line2: Color { isDark ? Color.white.opacity(0.14) : Color(hex: 0x0F1115, alpha: 0.14) }

    // Text: light uses label primary #0F1115 / secondary #61666B / tertiary #81858C.
    static var text: Color { pick(0xE9ECF3, 0x0F1115) }
    static var muted: Color { pick(0x8991A3, 0x61666B) }
    static var faint: Color { pick(0x5D6577, 0x81858C) }
    /// dsh tertiary label used for the compact intermediate-process strip: light #81858C,
    /// dark #ADB2B8 (lighter than the older `faint` so activity rows read as quiet text).
    static var tertiary: Color { pick(0xADB2B8, 0x81858C) }
    /// dsh's live / deep-diving accent.
    static var deepDive: Color { pick(0x7D9ADE, 0x345EBA) }

    // Accent: deepseek-500 #4176E6, text-safe deepseek-600 #3461C4.
    static var accent: Color { pick(0x4D6BFE, 0x4176E6) }
    static var accentInk: Color { pick(0x9DB0FF, 0x3461C4) }

    static var green: Color { pick(0x30D158, 0x16A34A) }
    static var amber: Color { pick(0xFF9F0A, 0xD97706) }
    static var red: Color { pick(0xFF453A, 0xDC2626) }
    static var purple: Color { pick(0xBF5AF2, 0x7C3AED) }

    /// Code / log / command block background.
    static var codeBg: Color { isDark ? Color.black.opacity(0.28) : Color(hex: 0xF1F3F5) }
    /// Drop shadows (lighter in light mode).
    static var shadow: Color { isDark ? Color.black.opacity(0.45) : Color.black.opacity(0.12) }
    /// Text/icon color on top of a filled accent button.
    static var onAccent: Color { Color.white }
    /// User message bubble (deepseek-50 / deepseek-200 in light).
    static var bubble: Color { isDark ? Color(hex: 0x4D6BFE, alpha: 0.22) : Color(hex: 0xEDF3FE) }
    static var bubbleStroke: Color { isDark ? Color(hex: 0x4D6BFE, alpha: 0.40) : Color(hex: 0xD3E2FF) }
    /// Bottom tab bar / floating panel fill.
    static var barFill: Color { isDark ? Color(hex: 0x0F1117, alpha: 0.96) : Color(hex: 0xFFFFFF, alpha: 0.97) }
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

    /// dsh-style process duration: whole seconds, e.g. `12秒` / `1分20秒` / `1小时2分3秒`
    /// (en: `12s` / `1m 20s` / `1h 2m 3s`). Very short work keeps dsh's one-second floor.
    static func processDuration(_ ms: Double?) -> String {
        guard let ms, ms.isFinite else { return "" }
        let total = max(1, Int((max(0, ms) / 1000).rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if L10n.isEnglish {
            var parts: [String] = []
            if hours > 0 { parts.append("\(hours)h") }
            if total >= 60 { parts.append("\(minutes)m") }
            parts.append("\(seconds)s")
            return parts.joined(separator: " ")
        }
        if hours > 0 { return "\(hours)小时\(minutes)分\(seconds)秒" }
        if total >= 60 { return "\(minutes)分\(seconds)秒" }
        return "\(seconds)秒"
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
