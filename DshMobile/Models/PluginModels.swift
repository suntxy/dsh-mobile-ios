import Foundation

struct PluginLocalizedText: Codable, Equatable {
    var zh: String
    var en: String

    func text(lang: String) -> String {
        if lang == "en" { return en.isEmpty ? zh : en }
        return zh.isEmpty ? en : zh
    }
}

struct PluginRowInfo: Codable, Equatable, Identifiable {
    var id: String
    var moduleName: String?
    var title: PluginLocalizedText?
    var entryId: String?
}

struct PluginErrorInfo: Codable, Equatable {
    var code: String
    var diagnostic: String?
    var incompatible: [JSONValue]?
    var platforms: [String]?
}

struct PluginInstallTarget: Codable, Equatable {
    var spec: String
    var version: String
}

/// One dsh profile/installation bundle as projected by the gateway (`GET /plugins`).
struct PluginBundle: Codable, Equatable, Identifiable {
    var name: String
    var title: PluginLocalizedText?
    var description: PluginLocalizedText?
    var version: String?
    var official: Bool?
    var optional: Bool?
    var installed: Bool?
    var enabled: Bool?
    var removable: Bool?
    var availability: String?
    var update: String?
    var installTarget: PluginInstallTarget?
    var readOnlyReason: String?
    var listedByDefault: Bool?
    var error: PluginErrorInfo?
    var rows: [PluginRowInfo]?
    var overrideCount: Int?

    var id: String { name }
    var isEnabled: Bool { enabled == true }
    var isInstalled: Bool { installed == true }
    var isOfficial: Bool { official == true }
    var isOptional: Bool { optional == true }
    var rowCount: Int { rows?.count ?? 0 }
    func displayTitle(lang: String) -> String {
        let t = title?.text(lang: lang) ?? ""
        return t.isEmpty ? name : t
    }
    func displayDescription(lang: String) -> String {
        description?.text(lang: lang) ?? ""
    }
    var isSelfGateway: Bool { name == "dsh-mobile-gateway" }
    var isCoreManaged: Bool { readOnlyReason != nil || isSelfGateway }
    var canToggle: Bool { error == nil && !isCoreManaged }
    /// Shipped-but-off optional bundle (no download needed) vs on-demand official missing package.
    var needsDownload: Bool { !isInstalled && availability == "missing" }
}

struct PluginsResponse: Codable, Equatable {
    var ok: Bool?
    var available: Bool?
    var plugins: [PluginBundle]?
}

struct PluginPackageResult: Codable, Equatable {
    var exitCode: Int?
    var timedOut: Bool?
    var output: String?
}

struct PluginChangeResult: Codable, Equatable {
    var changed: Bool?
    var application: String?
    var restartReason: String?
    var stage: String?
    var target: String?
    var bundle: String?
    var version: String?
    var enabled: Bool?
    var error: PluginErrorInfo?
    var pendingBuilds: [String]?
    var approvedBuilds: [String]?
    var packageResult: PluginPackageResult?
}

struct PluginChangeEnvelope: Codable, Equatable {
    var ok: Bool?
    var result: PluginChangeResult?
}

struct PluginInspection: Codable, Equatable {
    var status: String
    var kind: String?
    var name: String?
    var version: String?
    var description: String?
    var bundle: Bool?
    var registry: String?
    var host: String?
    var problem: String?
    var reason: String?
    var registries: [String]?

    var accepted: Bool { status == "accepted" }
}

struct PluginInspectEnvelope: Codable, Equatable {
    var ok: Bool?
    var inspection: PluginInspection?
}
