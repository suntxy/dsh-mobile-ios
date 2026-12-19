import SwiftUI

// MARK: - App appearance settings (font size + language)

/// Font size preset for the whole app. "medium" is the default (system scale 1.0).
enum AppFontSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    /// Multiplier applied to every font size in the app.
    var scale: CGFloat {
        switch self {
        case .small: return 0.9
        case .medium: return 1.0
        case .large: return 1.16
        }
    }

    var label: String {
        switch self {
        case .small: return L10n.t("小")
        case .medium: return L10n.t("中")
        case .large: return L10n.t("大")
        }
    }
}

/// App color theme. Dark is the original dsh-mobile look; Light mirrors the DeepSeek Harness
/// desktop light tokens (white canvas, neutral-bluish surfaces, deepseek-500 blue accent).
enum AppTheme: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: return L10n.t("深色")
        case .light: return L10n.t("浅色")
        }
    }

    var icon: String {
        switch self {
        case .dark: return "moon.stars.fill"
        case .light: return "sun.max.fill"
        }
    }
}

/// UI language. `system` follows the device preferred language (Chinese for zh-*, English otherwise).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zh
    case en

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return L10n.t("跟随系统")
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
}

/// Persisted user preferences shared by all views. Changing `fontSize` or `language` bumps
/// `revision`, which re-creates the view tree so static font helpers / `L10n` pick up new values.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    static let fontSizeKey = "dshm.fontSize"
    static let languageKey = "dshm.language"
    static let themeKey = "dshm.theme"

    @Published var theme: AppTheme {
        didSet {
            guard theme != oldValue else { return }
            UserDefaults.standard.set(theme.rawValue, forKey: AppSettings.themeKey)
            bumpRevision()
        }
    }

    @Published var fontSize: AppFontSize {
        didSet {
            guard fontSize != oldValue else { return }
            UserDefaults.standard.set(fontSize.rawValue, forKey: AppSettings.fontSizeKey)
            bumpRevision()
        }
    }

    @Published var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: AppSettings.languageKey)
            bumpRevision()
        }
    }

    /// Incremented whenever a setting changes; observed at the root as `.id(revision)`.
    @Published private(set) var revision: Int = 0

    private func bumpRevision() {
        revision &+= 1
    }

    private init() {
        let defaults = UserDefaults.standard
        // UI-test hook: `-uitest-reset` also restores default appearance so tests don't leak state.
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") {
            defaults.removeObject(forKey: AppSettings.fontSizeKey)
            defaults.removeObject(forKey: AppSettings.languageKey)
            defaults.removeObject(forKey: AppSettings.themeKey)
            theme = .dark
            fontSize = .medium
            language = .system
            return
        }
        theme = AppTheme(rawValue: defaults.string(forKey: AppSettings.themeKey) ?? "") ?? .dark
        fontSize = AppFontSize(rawValue: defaults.string(forKey: AppSettings.fontSizeKey) ?? "") ?? .medium
        language = AppLanguage(rawValue: defaults.string(forKey: AppSettings.languageKey) ?? "") ?? .system
    }

    var isDarkTheme: Bool { theme == .dark }
    /// Effective theme name for accessibility / settings labels.
    var themeDescription: String { theme.label }

    var fontScale: CGFloat { fontSize.scale }

    /// System preferred language is Chinese (zh-Hans / zh-Hant / zh-*).
    static var systemPrefersChinese: Bool {
        let first = Locale.preferredLanguages.first ?? "en"
        return first.lowercased().hasPrefix("zh")
    }

    /// Effective language code after resolving `system`.
    var effectiveLanguageCode: String {
        switch language {
        case .zh: return "zh"
        case .en: return "en"
        case .system: return AppSettings.systemPrefersChinese ? "zh" : "en"
        }
    }

    /// Human readable "currently effective" description, e.g. "简体中文（跟随系统）".
    var effectiveLanguageDescription: String {
        let isZh = effectiveLanguageCode == "zh"
        switch language {
        case .system:
            if isZh { return L10n.t("简体中文（跟随系统）") }
            return L10n.t("English（跟随系统）")
        default:
            return isZh ? "简体中文" : "English"
        }
    }
}

// MARK: - Runtime localization (Chinese source strings → English lookup)

/// Lightweight runtime localization: source code keeps Chinese literals as keys; when the effective
/// language is English, `t`/`f` look the key up in `L10n.enTable` (see LocalizationEnglish.swift).
/// Missing keys fall back to the Chinese source text, so a partial catalog never shows blank UI.
enum L10n {
    static var isEnglish: Bool { AppSettings.shared.effectiveLanguageCode == "en" }

    static func t(_ zh: String) -> String {
        guard isEnglish else { return zh }
        return enTable[zh] ?? zh
    }

    /// `zhFormat` uses `%@` placeholders for every Swift interpolation, e.g. `L10n.f("%@ 分钟前", "\(n)")`.
    static func f(_ zhFormat: String, _ args: CVarArg...) -> String {
        let fmt = t(zhFormat)
        guard !args.isEmpty else { return fmt }
        return String(format: fmt, locale: Locale(identifier: "en_US_POSIX"), arguments: args)
    }

    /// Lookup with explicit language code (useful for static metadata in both languages).
    static func t(_ zh: String, lang: String) -> String {
        guard lang == "en" else { return zh }
        return enTable[zh] ?? zh
    }
}

// MARK: - Scaled font helpers

extension Font {
    /// Runtime-scaled system font: multiplies `size` by the user's font-size setting (中 = 1.0).
    static func dshScaled(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        let scaled = (size * AppSettings.shared.fontScale * 2).rounded() / 2
        return .system(size: max(1, scaled), weight: weight, design: design)
    }
}
