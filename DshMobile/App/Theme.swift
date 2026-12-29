import SwiftUI

// MARK: - Palette (quiet, content-first reading surfaces)

/// Dynamic palette. Light is the default (new installs): a neutral, low-chroma reading canvas
/// inspired by WorkBuddy's light conversation screen — near-white canvas, white floating
/// surfaces, neutral-gray user bubbles, near-black type and blue reserved for real actions.
/// Dark keeps the same hierarchy with neutral charcoal surfaces (no blue colour washes).
/// Every token resolves against `AppSettings.shared.theme`.
enum Palette {
    static var isDark: Bool { AppSettings.shared.effectiveIsDark }

    private static func pick(_ dark: Int, _ light: Int) -> Color {
        Color(hex: isDark ? dark : light)
    }

    // Surfaces
    static var bg: Color { pick(0x0B0C0F, 0xF8F8F8) }
    static var surface: Color { pick(0x14161A, 0xFFFFFF) }
    static var surface2: Color { pick(0x1B1E23, 0xF1F2F4) }
    static var surface3: Color { pick(0x24282E, 0xE8EAED) }
    /// Floating composer / top-bar controls (white on the light canvas, charcoal in dark).
    static var floating: Color { pick(0x17191D, 0xFFFFFF) }

    // Hairlines: light rgba(0,0,0,0.06 / 0.10), dark white 0.06 / 0.11.
    static var line: Color { isDark ? Color.white.opacity(0.06) : Color(hex: 0x1A1B1E, alpha: 0.06) }
    static var line2: Color { isDark ? Color.white.opacity(0.11) : Color(hex: 0x1A1B1E, alpha: 0.10) }

    // Text: primary near-black / soft white, secondary gray, tertiary lighter gray.
    static var text: Color { pick(0xECEDEF, 0x1A1B1E) }
    static var muted: Color { pick(0x9A9FA8, 0x6B7078) }
    static var faint: Color { pick(0x6E737C, 0x9A9EA6) }
    static var tertiary: Color { pick(0x838892, 0x92969E) }
    static var deepDive: Color { pick(0x9DB0FF, 0x345EBA) }

    // Accent: actions, links and live state only.
    static var accent: Color { pick(0x5B7CFF, 0x4D6BFE) }
    static var accentInk: Color { pick(0xAFC0FF, 0x2F5BD3) }

    static var green: Color { pick(0x4ADE80, 0x18A058) }
    static var amber: Color { pick(0xF6B44A, 0xC27403) }
    static var red: Color { pick(0xFF6B6B, 0xD93A3A) }
    static var purple: Color { pick(0xC084FC, 0x7C4DDB) }

    /// Code / log / command block background.
    static var codeBg: Color { isDark ? Color.black.opacity(0.28) : Color(hex: 0xF0F1F3) }
    /// Subtle shadow used only on floating controls and sheets.
    static var shadow: Color { isDark ? Color.black.opacity(0.38) : Color(hex: 0x1A1B1E, alpha: 0.08) }
    /// Text/icon color on top of a filled accent button.
    static var onAccent: Color { Color.white }
    /// User message bubble: neutral warm gray in light (no blue wash), neutral charcoal in dark.
    static var bubble: Color { pick(0x25282D, 0xEFEFF1) }
    static var bubbleStroke: Color { Color.clear }
    /// Bottom tab bar / floating panel fill.
    static var barFill: Color { isDark ? Color(hex: 0x101114, alpha: 0.96) : Color(hex: 0xFFFFFF, alpha: 0.97) }
    /// Persistent iPad sidebar fill (DSH desktop's slightly cool neutral column).
    static var sidebar: Color { pick(0x0E0F12, 0xF2F3F5) }
    /// Very light raised wash for quiet secondary groups inside the transcript.
    static var quietSurface: Color { isDark ? Color(hex: 0x15171B, alpha: 0.82) : Color(hex: 0xFFFFFF, alpha: 0.72) }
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
