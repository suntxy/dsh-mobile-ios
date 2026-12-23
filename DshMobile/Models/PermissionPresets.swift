import Foundation

/// One selectable dsh permission preset, as returned by `permissionPresets.catalog()`.
/// `name` is host-supplied; built-in values get the same product label as dsh's composer.
struct PermissionPresetOption: Codable, Identifiable, Equatable {
    var value: String
    var name: String
    var description: String?

    var id: String { value }
    var isAutoReview: Bool { value == "auto" }
    var displayName: String { PermissionPresetDisplay.label(value: value, hostName: name) }
}

/// Process-level permission catalog exposed by the running dsh host (`GET /permission-presets`).
struct PermissionCatalog: Codable, Equatable {
    var options: [PermissionPresetOption]
    var defaultOptions: [PermissionPresetOption]?
    var defaultPreset: String?
}

struct PermissionPresetResponse: Codable, Equatable {
    var ok: Bool?
    var preset: String?
    var currentValue: String?
    var session: Session?
}

/// Mirror of dsh `client-ui-permission-presets` presentation rules:
/// - built-in machine values render as the product labels (localised in the app language)
///   when the host supplied no custom label (its name equals the value or the English label);
/// - a host-configured name is shown verbatim; conventional kebab-case is title-cased;
/// - `auto` always renders as the shipped experimental "Auto review" label.
enum PermissionPresetDisplay {
    private static let labels: [String: String] = [
        "read-only": "仅可查看",
        "workspace-write": "工作区内修改",
        "danger-full-access": "完全权限",
        "auto": "自动审查",
    ]
    private static let englishDefaults: [String: String] = [
        "read-only": "Read Only",
        "workspace-write": "Workspace Write",
        "danger-full-access": "Full access",
        "auto": "Auto review",
    ]

    static func label(value: String, hostName: String? = nil) -> String {
        if value == "auto" { return L10n.t("自动审查") }
        let name = hostName ?? value
        if let key = labels[value], name == value || name == englishDefaults[value] {
            return L10n.t(key)
        }
        return displayPresetName(name)
    }

    /// dsh `displayPresetName`: "conventional kebab-case" -> Title Case, otherwise unchanged.
    static func displayPresetName(_ name: String) -> String {
        guard name.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil else { return name }
        return name.split(separator: "-").map { part in
            part.prefix(1).uppercased() + part.dropFirst()
        }.joined(separator: " ")
    }

    /// Description shown for a preset. `auto` keeps dsh's shipped experimental copy.
    static func description(for option: PermissionPresetOption) -> String? {
        if option.value == "auto" { return L10n.t(autoDescription) }
        guard let d = option.description, !d.isEmpty else { return nil }
        return d
    }

    static let autoDescription = "无沙箱运行；每次原生工具调用和 PTC 内层调用前由同一模型进行实验性审查。"
}
