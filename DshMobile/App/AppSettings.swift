import SwiftUI
import UIKit

// MARK: - App appearance settings (font size + language)

/// Font size preset for the whole app. "medium" is the default.
enum AppFontSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    /// Multiplier applied to every font size in the app.
    var scale: CGFloat {
        switch self {
        case .small: return 1.06
        case .medium: return 1.16
        case .large: return 1.28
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

/// App color theme. Light is the default for new installs: a quiet neutral reading canvas
/// (near-white canvas, white floating surfaces, neutral-gray bubbles, near-black type).
/// Dark is an optional refined charcoal theme; system follows the device.
enum AppTheme: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: return L10n.t("深色")
        case .light: return L10n.t("浅色")
        case .system: return L10n.t("跟随系统")
        }
    }

    var icon: String {
        switch self {
        case .dark: return "moon.stars.fill"
        case .light: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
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

/// What plain Send does while the agent is running, aligned with dsh's `ui-conversation.busyEnter`.
/// The phone keeps its existing steer default so upgrading does not change behavior; users can
/// opt into queueing like dsh's stock default.
enum BusyEnterBehavior: String, CaseIterable, Identifiable {
    case steer
    case queue

    var id: String { rawValue }

    var label: String {
        switch self {
        case .steer: return L10n.t("插话发送")
        case .queue: return L10n.t("排队发送")
        }
    }

    var detail: String {
        switch self {
        case .steer: return L10n.t("运行中发送会插入当前步骤，模型尽快收到新指令")
        case .queue: return L10n.t("运行中发送会排到当前轮结束后再处理")
        }
    }
}

/// Local notification categories the user can opt out of separately. They all default on.
enum AppNotificationType: String, CaseIterable, Identifiable {
    case taskResult
    case taskConfirmation
    case scheduledTask

    var id: String { rawValue }

    var label: String {
        switch self {
        case .taskResult: return L10n.t("任务结果通知")
        case .taskConfirmation: return L10n.t("任务待确认通知")
        case .scheduledTask: return L10n.t("定时任务通知")
        }
    }

    var detail: String {
        switch self {
        case .taskResult: return L10n.t("当前会话正常完成时提醒，点按回到结果")
        case .taskConfirmation: return L10n.t("审批或提问正在等你处理时提醒")
        case .scheduledTask: return L10n.t("定时任务触发时提醒，点按进入对应会话")
        }
    }

    var icon: String {
        switch self {
        case .taskResult: return "checkmark.circle.fill"
        case .taskConfirmation: return "hand.raised.fill"
        case .scheduledTask: return "calendar.badge.clock"
        }
    }

    var key: String { "dshm.notify.\(rawValue)" }
}

/// Persisted user preferences shared by all views. Changing `fontSize` or `language` bumps
/// `revision`, which re-creates the view tree so static font helpers / `L10n` pick up new values.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    static let fontSizeKey = "dshm.fontSize"
    static let languageKey = "dshm.language"
    static let themeKey = "dshm.theme"
    static let busyEnterKey = "dshm.busyEnter"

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

    @Published var busyEnter: BusyEnterBehavior {
        didSet {
            guard busyEnter != oldValue else { return }
            UserDefaults.standard.set(busyEnter.rawValue, forKey: AppSettings.busyEnterKey)
            bumpRevision()
        }
    }

    @Published var notifyTaskResult: Bool {
        didSet {
            guard notifyTaskResult != oldValue else { return }
            UserDefaults.standard.set(notifyTaskResult, forKey: AppNotificationType.taskResult.key)
            bumpRevision()
        }
    }

    @Published var notifyTaskConfirmation: Bool {
        didSet {
            guard notifyTaskConfirmation != oldValue else { return }
            UserDefaults.standard.set(notifyTaskConfirmation, forKey: AppNotificationType.taskConfirmation.key)
            bumpRevision()
        }
    }

    @Published var notifyScheduledTask: Bool {
        didSet {
            guard notifyScheduledTask != oldValue else { return }
            UserDefaults.standard.set(notifyScheduledTask, forKey: AppNotificationType.scheduledTask.key)
            bumpRevision()
        }
    }

    func isNotificationEnabled(_ type: AppNotificationType) -> Bool {
        switch type {
        case .taskResult: return notifyTaskResult
        case .taskConfirmation: return notifyTaskConfirmation
        case .scheduledTask: return notifyScheduledTask
        }
    }

    func setNotificationEnabled(_ type: AppNotificationType, _ enabled: Bool) {
        switch type {
        case .taskResult: notifyTaskResult = enabled
        case .taskConfirmation: notifyTaskConfirmation = enabled
        case .scheduledTask: notifyScheduledTask = enabled
        }
    }

    var enabledNotificationTypeCount: Int {
        AppNotificationType.allCases.filter { isNotificationEnabled($0) }.count
    }

    /// Live system appearance, pushed in by RootView from the SwiftUI environment. `theme`
    /// stays the user's explicit preference (dark / light / system); this resolves `system`.
    @Published private(set) var systemIsDark: Bool

    /// Effective appearance: dark/light force a palette, system follows the device.
    var effectiveIsDark: Bool {
        switch theme {
        case .dark: return true
        case .light: return false
        case .system: return systemIsDark
        }
    }

    /// RootView calls this on appear and whenever the environment color scheme changes.
    func updateSystemColorScheme(_ scheme: ColorScheme) {
        let dark = scheme == .dark
        guard dark != systemIsDark else { return }
        systemIsDark = dark
        if theme == .system { bumpRevision() }
    }

    /// Incremented whenever a setting changes; observed at the root as `.id(revision)`.
    @Published private(set) var revision: Int = 0

    private func bumpRevision() {
        revision &+= 1
    }

    private init() {
        let defaults = UserDefaults.standard
        systemIsDark = UITraitCollection.current.userInterfaceStyle == .dark
        // UI-test hook: `-uitest-reset` also restores default appearance so tests don't leak state.
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") {
            defaults.removeObject(forKey: AppSettings.fontSizeKey)
            defaults.removeObject(forKey: AppSettings.languageKey)
            defaults.removeObject(forKey: AppSettings.themeKey)
            defaults.removeObject(forKey: AppSettings.busyEnterKey)
            for type in AppNotificationType.allCases { defaults.removeObject(forKey: type.key) }
            theme = .light
            fontSize = .medium
            language = .system
            busyEnter = .steer
            notifyTaskResult = true
            notifyTaskConfirmation = true
            notifyScheduledTask = true
            return
        }
        theme = AppTheme(rawValue: defaults.string(forKey: AppSettings.themeKey) ?? "") ?? .light
        fontSize = AppFontSize(rawValue: defaults.string(forKey: AppSettings.fontSizeKey) ?? "") ?? .medium
        language = AppLanguage(rawValue: defaults.string(forKey: AppSettings.languageKey) ?? "") ?? .system
        busyEnter = BusyEnterBehavior(rawValue: defaults.string(forKey: AppSettings.busyEnterKey) ?? "") ?? .steer
        notifyTaskResult = defaults.object(forKey: AppNotificationType.taskResult.key) as? Bool ?? true
        notifyTaskConfirmation = defaults.object(forKey: AppNotificationType.taskConfirmation.key) as? Bool ?? true
        notifyScheduledTask = defaults.object(forKey: AppNotificationType.scheduledTask.key) as? Bool ?? true
    }

    var isDarkTheme: Bool { effectiveIsDark }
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
