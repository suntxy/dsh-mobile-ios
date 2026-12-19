import Foundation

/// Transport kinds the app can use to reach the Mac. LAN is preferred, Tailscale is the fallback.
enum ChannelKind: String, Codable, Hashable, CaseIterable {
    case lan
    case tailscale
    case loopback
    case other

    var label: String {
        switch self {
        case .lan: return L10n.t("局域网直连")
        case .tailscale: return L10n.t("Tailscale 远程")
        case .loopback: return L10n.t("本机回环")
        case .other: return L10n.t("远程主机")
        }
    }

    var shortLabel: String {
        switch self {
        case .lan: return L10n.t("局域网")
        case .tailscale: return "Tailscale"
        case .loopback: return L10n.t("本机回环")
        case .other: return L10n.t("远程")
        }
    }

    var icon: String {
        switch self {
        case .lan: return "wifi"
        case .tailscale: return "network"
        case .loopback: return "desktopcomputer"
        case .other: return "globe"
        }
    }

    /// Classify a normalized host URL: plaintext http → LAN, https → Tailscale, loopback literals → loopback.
    static func of(host: String) -> ChannelKind {
        let h = host.lowercased()
        if h.hasPrefix("http://127.") || h.hasPrefix("http://localhost") || h.hasPrefix("http://[::1]") { return .loopback }
        if h.hasPrefix("http://") { return .lan }
        if h.hasPrefix("https://") { return .tailscale }
        return .other
    }
}

enum ChannelProbePhase: String, Equatable {
    case idle
    case checking
    case ok
    case failed
}

/// Result of the phone's own reachability probe (`GET /me`) against one channel candidate.
struct ChannelProbe: Equatable {
    var kind: ChannelKind
    var host: String = ""
    var phase: ChannelProbePhase = .idle
    var latencyMs: Int? = nil
    var error: String? = nil
    var hint: String? = nil
    var checkedAt: Date? = nil
    var active: Bool = false
}

// MARK: - Gateway `channels` payload (returned in /me, pair/complete, /channel/report, admin/status)

struct ChannelsPayload: Codable, Equatable {
    var checkedAt: Double?
    var current: String?
    var connections: ChannelConnections?
    var selfCheck: ChannelSelfCheck?
    var lan: ChannelInfo?
    var tailscale: ChannelInfo?

    var currentKind: ChannelKind? {
        guard let current, !current.isEmpty else { return nil }
        return ChannelKind(rawValue: current) ?? .other
    }
}

struct ChannelConnections: Codable, Equatable {
    var lan: Int?
    var tailscale: Int?
    var loopback: Int?
}

struct ChannelSelfCheck: Codable, Equatable {
    var at: Double?
    var lan: ChannelSelfEntry?
    var tailscale: ChannelSelfEntry?
}

struct ChannelSelfEntry: Codable, Equatable {
    var ok: Bool?
    var at: Double?
    var latencyMs: Double?
    var error: String?
    var origin: String?
}

struct ChannelTailscaleInfo: Codable, Equatable {
    var installed: Bool?
    var backendState: String?
    var dnsName: String?
    var selfOnline: Bool?
}

struct ChannelDeviceRef: Codable, Equatable {
    var deviceId: String?
    var deviceName: String?
    var connectedAt: Double?
    var lastSeenAt: Double?
}

struct ChannelPhoneReport: Codable, Equatable {
    var deviceId: String?
    var deviceName: String?
    var ok: Bool?
    var origin: String?
    var latencyMs: Double?
    var error: String?
    var hint: String?
    var at: Double?
    var fresh: Bool?
}

struct ChannelInfo: Codable, Equatable {
    var kind: String?
    var label: String?
    var status: String?      // ok | ready | failed | disabled
    var ok: Bool?
    var localReady: Bool?
    var localState: String?
    var localError: String?
    var enabled: Bool?
    var origin: String?
    var origins: [String]?
    var addresses: [String]?
    var serviceType: String?
    var serviceName: String?
    var advertised: Bool?
    var reachable: Bool?
    var selfCheck: ChannelSelfEntry?
    var phoneConnected: Bool?
    var connections: Int?
    var devices: [ChannelDeviceRef]?
    var phoneReport: ChannelPhoneReport?
    var phoneOk: Bool?
    var hintCodes: [String]?
    var hints: [String]?
    // tailscale-only extras
    var mode: String?
    var port: Int?
    var path: String?
    var reusedOpenPort: Bool?
    var mountAdded: Bool?
    var tailscale: ChannelTailscaleInfo?

    var isOK: Bool { status == "ok" || ok == true }
    var isReadyWaiting: Bool { status == "ready" }
    var isDisabled: Bool { status == "disabled" }
    var isFailed: Bool { status == "failed" }
}

struct ChannelReportResponse: Codable {
    var ok: Bool?
    var channels: ChannelsPayload?
}

// MARK: - Hint codes → actionable zh texts

enum ChannelHints {
    static func text(for code: String, detail: String? = nil) -> String? {
        switch code {
        case "lan_disabled":
            return L10n.t("局域网直连已关闭（配置 lanEnabled: false）。在插件配置中开启并重启网关后可用。")
        case "lan_detecting":
            return L10n.t("桌面端正在检测局域网地址与 Bonjour 广播，请稍后点「重新检测通道」。")
        case "lan_no_address":
            return L10n.t("Mac 未检测到局域网 IP 地址：请把 Mac 连接到 Wi‑Fi 或以太网，然后在桌面端「手机连接」点「重新检测通道」。")
        case "lan_local_error":
            return L10n.t("桌面端 Bonjour 广播异常") + (detail.map { "（\($0)）" } ?? "") + L10n.t("。可在桌面端点「重新检测通道」重试；按 IP 直连通常仍然可用。")
        case "lan_selfcheck_failed":
            return L10n.t("Mac 无法访问自己的局域网地址") + (detail.map { "（\($0)）" } ?? "") + L10n.t("：请检查 macOS 防火墙是否允许 DeepSeek Harness / dsh 接收传入连接，或更换 Wi‑Fi。")
        case "lan_waiting_phone":
            return L10n.t("桌面端局域网通道已就绪，但还没有手机通过局域网连上：请确认 iPhone 与 Mac 处于同一 Wi‑Fi（非访客网络、未开启 AP 隔离），并在 iPhone「设置 → dsh mobile → 本地网络」中允许访问。")
        case "lan_phone_failed":
            return L10n.t("手机最近一次经局域网连接失败") + (detail.map { "：\($0)" } ?? "") + L10n.t("。请确认在同一 Wi‑Fi、关闭路由器 AP 隔离/访客网络，并允许 dsh mobile 的「本地网络」权限。")
        case "lan_no_device":
            return L10n.t("还没有配对的手机：在桌面端「手机连接」点「生成配对码」并在 iPhone 上完成配对。")
        case "tailscale_disabled":
            return L10n.t("桌面端 Tailscale 自动通道已关闭（autoTailscale: false 且未配置 publicUrl）。")
        case "tailscale_detecting":
            return L10n.t("桌面端正在检测 Tailscale 状态与已开放的 HTTPS 端口，请稍后点「重新检测通道」。")
        case "tailscale_not_installed":
            return L10n.t("Mac 未检测到 Tailscale：请在 Mac 上安装并登录 Tailscale（或仅使用局域网直连）。")
        case "tailscale_offline":
            return L10n.t("Mac 上的 Tailscale 未连接") + (detail.map { "（\($0)）" } ?? "") + L10n.t("：请打开 Tailscale 并确认已登录，然后点「重新检测通道」。")
        case "tailscale_channel_error":
            return L10n.t("桌面端 Tailscale 通道未就绪") + (detail.map { "：\($0)" } ?? "") + L10n.t("。请确认 tailscale serve 正常后点「重新检测通道」。")
        case "tailscale_selfcheck_failed":
            return L10n.t("Mac 无法经 Tailscale 访问自己的网关") + (detail.map { "（\($0)）" } ?? "") + L10n.t("：请确认 Mac 的 Tailscale 在线，并点「重新检测通道」。")
        case "tailscale_waiting_phone":
            return L10n.t("桌面端 Tailscale 通道已就绪，但还没有手机经 Tailscale 连上：请在 iPhone 上打开 Tailscale 并登录同一 tailnet。")
        case "tailscale_phone_failed":
            return L10n.t("手机最近一次经 Tailscale 连接失败") + (detail.map { "：\($0)" } ?? "") + L10n.t("。请打开 iPhone 上的 Tailscale，确认已连接并与 Mac 登录同一 tailnet。")
        case "tailscale_no_device":
            return L10n.t("还没有配对的手机：在桌面端生成配对码并在 iPhone 上完成配对。")
        default:
            return nil
        }
    }

    /// Host-side problem codes worth keeping even when this phone's own probe succeeded.
    static let hostProblemCodes: Set<String> = [
        "lan_disabled", "lan_detecting", "lan_no_address", "lan_local_error", "lan_selfcheck_failed",
        "tailscale_disabled", "tailscale_detecting", "tailscale_not_installed",
        "tailscale_offline", "tailscale_channel_error", "tailscale_selfcheck_failed",
    ]

    static func texts(for info: ChannelInfo?, onlyCodes: Set<String>? = nil) -> [String] {
        guard let info else { return [] }
        let codes = info.hintCodes ?? []
        let fallback = info.hints ?? []
        var out: [String] = []
        for (i, code) in codes.enumerated() {
            if let onlyCodes, !onlyCodes.contains(code) { continue }
            var detail: String? = nil
            switch code {
            case "lan_local_error":
                detail = info.localError
            case "lan_selfcheck_failed":
                detail = info.selfCheck?.error ?? info.localError
            case "tailscale_offline", "tailscale_channel_error":
                detail = info.localError ?? info.tailscale?.backendState
            case "lan_phone_failed", "tailscale_phone_failed":
                let e = info.phoneReport?.error
                let h = info.phoneReport?.hint
                if let e, let h { detail = "\(e) · \(h)" } else { detail = e ?? h }
            default:
                break
            }
            let text = text(for: code, detail: detail) ?? (i < fallback.count ? fallback[i] : nil)
            if let text, !out.contains(text) { out.append(text) }
        }
        return out
    }
}
