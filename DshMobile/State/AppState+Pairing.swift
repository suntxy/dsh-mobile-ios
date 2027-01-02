import Foundation
import SwiftUI
import UIKit

// Pairing flow: host probing, QR/deep-link handoff and pair completion.
extension AppState {
    // MARK: - pairing

    func defaultDeviceName() -> String {
        let name = UIDevice.current.name
        return name.isEmpty ? "iPhone" : name
    }

    /// Tailscale 自动通道会把网关挂在已开放 HTTPS 端口的子路径下（默认 `/dsh-mobile`）。
    /// 当用户只填了裸主机（没有路径）时，先试根路径，失败后再自动尝试 `/dsh-mobile`。
    static func hostCandidates(_ normalizedHost: String) -> [String] {
        var list = [normalizedHost]
        if let comps = URLComponents(string: normalizedHost), comps.path.isEmpty || comps.path == "/" {
            list.append(normalizedHost + "/dsh-mobile")
        }
        return list
    }

    func probeHost(_ raw: String) async {
        let host = APIClient.normalizeHost(raw)
        guard !host.isEmpty, URL(string: host) != nil else {
            hostProbe = HostProbe(ok: false, title: L10n.t("主机地址无效"), detail: L10n.t("示例：http://192.168.31.110:30800（局域网）、https://你的-mac.tailxxxx.ts.net/dsh-mobile（Tailscale）或 http://127.0.0.1:30800（模拟器）"))
            return
        }
        probing = true
        defer { probing = false }
        var lastError: Error?
        for candidate in AppState.hostCandidates(host) {
            do {
                let h = try await api.health(host: candidate)
                let name = h.host?.displayName ?? L10n.t("主机")
                let ver = h.gatewayVersion ?? "?"
                let mock = (h.host?.isMock ?? false) ? " · MOCK" : ""
                let auto = candidate == host ? "" : L10n.f("已自动识别子路径 %@ · ", "\(candidate.replacingOccurrences(of: host, with: ""))")
                hostProbe = HostProbe(ok: true, title: L10n.f("通道正常 · %@", "\(name)"), detail: L10n.f("%@网关 v%@ · API v%@ · 功能位 %@ 项%@", "\(auto)", "\(ver)", "\(h.apiVersion ?? 1)", "\(h.featureList?.count ?? 0)", "\(mock)"))
                return
            } catch let e as APIError {
                lastError = e
            } catch {
                lastError = error
            }
        }
        if let e = lastError as? APIError {
            hostProbe = HostProbe(ok: false, title: L10n.t("无法连接主机"), detail: e.message)
        } else {
            hostProbe = HostProbe(ok: false, title: L10n.t("无法连接主机"), detail: lastError?.localizedDescription ?? L10n.t("未知错误"))
        }
    }

    func pair(host rawHost: String, code rawCode: String, deviceName: String) async {
        guard !pairingBusy else { return }
        pairingBusy = true
        pairingError = nil
        defer { pairingBusy = false }
        let host = APIClient.normalizeHost(rawHost)
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, URL(string: host) != nil else {
            pairingError = L10n.t("请输入正确的主机地址（局域网 http://192.168.x.x:30800、Tailscale https://…/dsh-mobile，或模拟器 http://127.0.0.1:30800）")
            return
        }
        guard code.count == 6 else {
            pairingError = L10n.t("请输入桌面端显示的 6 位配对码")
            return
        }
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? defaultDeviceName() : name
        let linkEndpoints = AppState.normalizeCandidates(pairLinkEndpoints)
        // Try the entered host first, then any extra candidates carried by the pair link.
        var attempts: [String] = []
        for raw in [host] + AppState.hostCandidates(host) + linkEndpoints {
            let n = APIClient.normalizeHost(raw)
            if !n.isEmpty, !attempts.contains(n) { attempts.append(n) }
        }
        var lastError: Error?
        for candidate in attempts {
            do {
                let res = try await api.pairComplete(host: candidate, code: code, deviceName: finalName, timeout: AppState.probeTimeout(candidate))
                let serverEndpoints = res.endpoints?.map { $0.origin } ?? []
                let merged = AppState.normalizeCandidates(serverEndpoints + linkEndpoints + AppState.hostCandidates(candidate) + [candidate, host])
                let responseHost = res.host ?? res.me?.host
                store.savePairing(host: candidate, token: res.token, endpoints: merged,
                                  hostId: responseHost?.hostId, hostName: responseHost?.name,
                                  deviceId: res.deviceId, deviceName: finalName)
                store.deviceName = finalName
                savedPairings = store.pairingHistory
                applyActiveHost(candidate)
                api.update(token: res.token)
                pairLinkEndpoints = []
                me = res.me
                hostInfo = responseHost
                gatewayChannels = res.me?.channels
                phase = .main
                Task { await DSHNotifications.shared.requestAuthorizationIfNeeded() }
                startStream(force: true)
                startChannelMonitorIfNeeded()
                await refreshAll()
                await openLatestSessionIfNeeded()
                toast(L10n.f("配对成功 · 已连接 %@（%@）", "\(res.host?.displayName ?? L10n.t("主机"))", "\(connectionLabel)"), tone: .green)
                if AppMotion.enabled {
                    Task { [weak self] in await self?.probeChannelsAndMaybeSwitch() }
                }
                return
            } catch let e as APIError {
                lastError = e
                // 网关给出了明确的配对业务错误时，不再尝试其它候选
                if e.code == "PAIR_CODE_INVALID" || e.code == "PAIR_LOCKED" { break }
            } catch {
                lastError = error
            }
        }
        if let e = lastError as? APIError {
            switch e.code {
            case "PAIR_CODE_INVALID": pairingError = L10n.t("配对码错误或已过期，请在桌面端重新生成")
            case "PAIR_LOCKED": pairingError = L10n.t("尝试次数过多，配对已锁定 10 分钟")
            default: pairingError = e.isTransport ? L10n.f("主机不可达：%@", "\(e.message)") : e.message
            }
        } else {
            pairingError = L10n.f("配对失败：%@", "\(lastError?.localizedDescription ?? L10n.t("未知错误"))")
        }
    }

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "dshmobile" else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var host = comps?.queryItems?.first(where: { $0.name == "host" })?.value ?? ""
        let code = comps?.queryItems?.first(where: { $0.name == "code" })?.value ?? ""
        let endpointsRaw = comps?.queryItems?.first(where: { $0.name == "endpoints" })?.value ?? ""
        let linkEndpoints = endpointsRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if host.isEmpty { host = store.host }
        host = host.removingPercentEncoding ?? host
        pairLinkEndpoints = AppState.normalizeCandidates(linkEndpoints)
        let prefill = PairPrefill(host: host, code: code)
        if phase == .main {
            toast(L10n.t("已配对 · 如需更换主机请先在设置中解除配对"), tone: .amber)
            return
        }
        pairPrefill = prefill
        pairingError = nil
        phase = .pairing
    }
}
