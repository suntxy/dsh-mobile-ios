import Foundation
import SwiftUI
import UIKit

// Connection lifecycle: stream binding, candidate probing, LAN/Tailscale channel
// monitoring, boot/retry/failover and WebSocket state transitions.
extension AppState {
    // MARK: - stream binding

    func bindStreamIfNeeded() {
        guard !bound else { return }
        bound = true
        stream.onFrame = { [weak self] v in
            guard let self else { return }
            MainActor.assumeIsolated { self.handleFrame(v) }
        }
        stream.onOpen = { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated { self.handleWSOpen() }
        }
        stream.onState = { [weak self] s in
            guard let self else { return }
            MainActor.assumeIsolated { self.handleWSState(s) }
        }
        stream.onLatency = { [weak self] ms in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.latencyMs = ms
                if case .online = self.conn { self.conn = .online(latencyMs: ms) }
            }
        }
        stream.onClosed = { [weak self] code, reason in
            guard let self else { return }
            MainActor.assumeIsolated { self.handleWSClosed(code: code, reason: reason) }
        }
    }

    // MARK: - candidate probing / failover

    /// Lower rank = preferred: plaintext LAN first, HTTPS Tailscale second, loopback last.
    static func candidateRank(_ host: String) -> Int {
        let h = host.lowercased()
        if h.hasPrefix("http://127.") || h.hasPrefix("http://localhost") || h.hasPrefix("http://[::1]") { return 3 }
        if h.hasPrefix("http://") { return 0 }
        if h.hasPrefix("https://") { return 1 }
        return 2
    }

    /// Normalize, de-duplicate, and order candidates (LAN -> Tailscale -> loopback), preserving
    /// relative order inside the same rank.
    static func normalizeCandidates(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var indexed: [(String, Int, Int)] = []
        for item in raw {
            let n = APIClient.normalizeHost(item)
            guard !n.isEmpty, URL(string: n) != nil else { continue }
            guard seen.insert(n).inserted else { continue }
            indexed.append((n, candidateRank(n), indexed.count))
        }
        return indexed.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2 }.map { $0.0 }
    }

    static func probeTimeout(_ host: String) -> TimeInterval {
        let h = host.lowercased()
        if h.hasPrefix("http://127.") || h.hasPrefix("http://localhost") || h.hasPrefix("http://[::1]") { return 1.2 }
        if h.hasPrefix("http://") { return 2.2 }
        return 4.0
    }

    /// All saved/link candidates expanded with the `/dsh-mobile` sub-path variants for bare hosts.
    func orderedCandidates(extra: [String] = []) -> [String] {
        var raw: [String] = []
        raw.append(contentsOf: store.endpoints)
        if !store.host.isEmpty { raw.append(store.host) }
        raw.append(contentsOf: extra)
        var expanded: [String] = []
        for item in raw {
            let normalized = APIClient.normalizeHost(item)
            guard !normalized.isEmpty else { continue }
            expanded.append(contentsOf: AppState.hostCandidates(normalized))
        }
        return AppState.normalizeCandidates(expanded)
    }

    func applyActiveHost(_ host: String) {
        let h = APIClient.normalizeHost(host)
        activeHost = h
        if !h.isEmpty { store.host = h }
        api.update(host: h, token: store.token)
    }

    /// Keep the linked Mac in the Keychain history after a successful handshake. This also
    /// backfills a history record for installs that paired before history existed.
    func rememberCurrentPairing() {
        store.rememberActivePairing(hostId: me?.host?.hostId, hostName: me?.host?.name,
                                    deviceId: me?.deviceId, deviceName: me?.deviceName)
        savedPairings = store.pairingHistory
    }

    /// Probe candidates in priority order with a short per-candidate timeout and return the first
    /// host whose `/me` answers. A 401 aborts immediately (token revoked).
    func probeBestCandidate(extra: [String] = []) async throws -> (host: String, me: Me) {
        guard let token = store.token, !token.isEmpty else {
            throw APIError.unauthorized(L10n.t("设备未配对或令牌已失效"))
        }
        let candidates = orderedCandidates(extra: extra)
        let fallbackHost = store.host
        var lastError: Error = APIError.transport(L10n.t("没有可用的主机地址（请重新配对）"))
        for candidate in candidates {
            api.update(host: candidate, token: token)
            do {
                let m = try await api.me(timeout: AppState.probeTimeout(candidate))
                return (candidate, m)
            } catch let e as APIError {
                lastError = e
                if e.isUnauthorized { throw e }
            } catch {
                lastError = error
            }
        }
        if !fallbackHost.isEmpty { api.update(host: fallbackHost, token: token) }
        throw lastError
    }

    // MARK: - channel probing / auto switch (LAN ⇄ Tailscale)

    static let channelMonitorIntervalNs: UInt64 = 12_000_000_000

    /// Foreground monitor: probes LAN / Tailscale every 12s and hot-switches to the best reachable
    /// channel (back to LAN when home again, to Tailscale when leaving home). Disabled under
    /// `-uitest-static` so XCUITest stays deterministic.
    func startChannelMonitorIfNeeded() {
        guard channelMonitorTask == nil, AppMotion.enabled else { return }
        let interval = AppState.channelMonitorIntervalNs
        channelMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self else { break }
                guard self.phase == .main, self.store.hasCredentials else { continue }
                await self.probeChannelsAndMaybeSwitch()
            }
        }
    }

    func stopChannelMonitor() {
        channelMonitorTask?.cancel()
        channelMonitorTask = nil
    }

    /// Group candidates per channel kind (bare host + `/dsh-mobile` variants), keeping the
    /// LAN → Tailscale → loopback priority order from `orderedCandidates()`.
    static func channelHostsByKind(_ candidates: [String]) -> [(kind: ChannelKind, hosts: [String])] {
        var order: [ChannelKind] = []
        var map: [ChannelKind: [String]] = [:]
        for c in candidates {
            let k = ChannelKind.of(host: c)
            guard k == .lan || k == .tailscale || k == .loopback else { continue }
            if map[k] == nil { order.append(k); map[k] = [] }
            map[k]?.append(c)
        }
        return order.map { (kind: $0, hosts: map[$0] ?? []) }
    }

    func channelFailureHint(kind: ChannelKind, message: String) -> String {
        switch kind {
        case .lan:
            if message.contains("超时") || message.contains("无法连接") || message.contains("拒绝") || message.contains("找不到主机") {
                return L10n.t("请确认 iPhone 与 Mac 连接同一个 Wi‑Fi（非访客网络、未开启 AP 隔离），Mac 未休眠，并在 iPhone「设置 → dsh mobile → 本地网络」中允许访问。")
            }
            if message.contains("明文") || message.contains("ATS") {
                return L10n.t("系统阻止了局域网明文连接，请检查 dsh mobile 的网络权限。")
            }
            if message.contains("解析") || message.contains("无效") {
                return L10n.t("局域网地址无效：请在桌面端「手机连接」点「重新检测通道」刷新局域网地址。")
            }
            return L10n.t("请确认 iPhone 与 Mac 处于同一 Wi‑Fi，并在桌面端「手机连接」点「重新检测通道」。")
        case .tailscale:
            if message.contains("DNS") || message.contains("找不到主机") || message.contains("超时") || message.contains("无法连接") {
                return L10n.t("请打开 iPhone 上的 Tailscale 并确认已连接（与 Mac 登录同一 tailnet），并保持 Mac 上的 Tailscale 在线。")
            }
            if message.contains("证书") || message.contains("TLS") {
                return L10n.t("Tailscale HTTPS 证书校验失败：请确认访问地址是 Mac 的 MagicDNS 域名，并已开启 tailscale serve。")
            }
            return L10n.t("请确认 iPhone 与 Mac 登录同一 tailnet，并在桌面端「手机连接」点「重新检测通道」。")
        case .loopback, .other:
            return L10n.t("请确认 Mac 上的 DeepSeek Harness 网关正在运行（桌面端「手机连接」显示已启动）。")
        }
    }

    /// Probe LAN / Tailscale / loopback candidates from the phone and upload the result to the
    /// gateway. When the active host is not the best reachable one, switch in place
    /// (Tailscale → LAN when back home, LAN → Tailscale when leaving home).
    func probeChannelsAndMaybeSwitch(manual: Bool = false) async {
        guard store.hasCredentials, phase == .main, let token = store.token, !token.isEmpty else { return }
        guard !channelProbeInFlight, !failoverInFlight else { return }
        channelProbeInFlight = true
        channelProbing = true
        defer {
            channelProbeInFlight = false
            channelProbing = false
        }
        let groups = AppState.channelHostsByKind(orderedCandidates())
        guard !groups.isEmpty else { return }

        let now = Date()
        var results = channelProbes
        for g in groups {
            var p = results[g.kind] ?? ChannelProbe(kind: g.kind)
            p.kind = g.kind
            p.host = g.hosts.first ?? p.host
            p.phase = .checking
            p.checkedAt = now
            p.active = ChannelKind.of(host: activeHost) == g.kind
            results[g.kind] = p
        }
        channelProbes = results

        struct ChannelSuccess {
            let kind: ChannelKind
            let host: String
            let me: Me
            let latencyMs: Int
        }
        var successes: [ChannelSuccess] = []
        var switched = false

        for g in groups {
            let started = Date()
            var lastError: APIError?
            var ok: ChannelSuccess?
            for host in g.hosts {
                do {
                    let m = try await api.me(host: host, timeout: AppState.probeTimeout(host))
                    let ms = max(1, Int(Date().timeIntervalSince(started) * 1000))
                    ok = ChannelSuccess(kind: g.kind, host: host, me: m, latencyMs: ms)
                    break
                } catch let e as APIError {
                    if e.isUnauthorized {
                        signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                        return
                    }
                    lastError = e
                    // The host answered but not with the gateway API (e.g. bare Tailscale host
                    // serving dsh web) → try the next sub-path variant. Transport errors mean the
                    // host itself is unreachable, so skip the remaining variants.
                    if e.isTransport { break }
                } catch {
                    lastError = APIError.transport(error.localizedDescription)
                    break
                }
            }
            var p = results[g.kind] ?? ChannelProbe(kind: g.kind)
            p.kind = g.kind
            p.checkedAt = Date()
            p.active = ChannelKind.of(host: activeHost) == g.kind
            if let ok {
                p.host = ok.host
                p.phase = .ok
                p.latencyMs = ok.latencyMs
                p.error = nil
                p.hint = nil
                successes.append(ok)
            } else {
                let failHost: String
                if g.kind == .tailscale {
                    failHost = g.hosts.last(where: { $0.contains("/dsh-mobile") }) ?? g.hosts.first ?? p.host
                } else {
                    failHost = g.hosts.first ?? p.host
                }
                let msg = lastError?.message ?? L10n.t("无法连接")
                p.host = failHost
                p.phase = .failed
                p.latencyMs = nil
                p.error = msg
                p.hint = channelFailureHint(kind: g.kind, message: msg)
            }
            results[g.kind] = p
            channelProbes = results
        }

        channelCheckedAt = Date()

        // Best reachable channel: groups are already ordered LAN → Tailscale → loopback.
        if let best = successes.first {
            let newKind = best.kind
            let oldKind = ChannelKind.of(host: activeHost)
            let oldHost = activeHost
            if best.host != activeHost || oldKind != newKind {
                applyActiveHost(best.host)
                me = best.me
                hostInfo = best.me.host ?? hostInfo
                if let ch = best.me.channels { gatewayChannels = ch }
                if missedCursor == nil, lastFrameSeq > 0 { missedCursor = lastFrameSeq }
                startStream(force: true)
                switched = true
                if AppMotion.enabled {
                    switch (oldKind, newKind) {
                    case (.tailscale, .lan): toast(L10n.t("已自动切回局域网直连"), tone: .green)
                    case (.lan, .tailscale): toast(L10n.t("局域网不可用 · 已自动切换到 Tailscale 远程"), tone: .amber)
                    case (_, .lan): toast(oldHost.isEmpty ? L10n.t("已连接局域网直连") : L10n.t("已自动切换到局域网直连"), tone: .green)
                    case (_, .tailscale): toast(oldHost.isEmpty ? L10n.t("已连接 Tailscale 远程") : L10n.t("已自动切换到 Tailscale 远程"), tone: .amber)
                    case (_, .loopback): if !oldHost.isEmpty { toast(L10n.t("已自动切换到本机回环"), tone: .neutral) }
                    default: break
                    }
                }
                await refreshMe()
                await refreshSessions()
                if sessionId != nil { await loadSession(mode: .merge) }
            }
        }

        // Upload probe results so the desktop panel / gateway status reflect this phone's view.
        if !successes.isEmpty {
            let probeList: [JSONValue] = groups.compactMap { g in
                guard let p = results[g.kind] else { return nil }
                var obj: [String: JSONValue] = [
                    "kind": .string(g.kind.rawValue),
                    "ok": .bool(p.phase == .ok),
                    "origin": .string(p.host),
                    "checkedAt": .number((p.checkedAt ?? Date()).millisecondsSince1970),
                ]
                if let ms = p.latencyMs { obj["latencyMs"] = .number(Double(ms)) }
                if let e = p.error { obj["error"] = .string(e) }
                if let h = p.hint { obj["hint"] = .string(h) }
                return .object(obj)
            }
            let activeKind = ChannelKind.of(host: activeHost)
            let body: JSONValue = .object([
                "current": .string(activeKind.rawValue),
                "appVersion": .string("0.4.27"),
                "platform": .string("iOS"),
                "probes": .array(probeList),
            ])
            if let res = try? await api.reportChannels(body: body) {
                if let ch = res.channels { gatewayChannels = ch }
            }
        }

        if manual, !switched, AppMotion.enabled {
            let failed = groups.filter { results[$0.kind]?.phase == .failed }.map { $0.kind.label }
            if failed.isEmpty {
                toast(L10n.t("通道检测完成 · 连接正常"), tone: .green)
            } else {
                toast(L10n.f("通道检测完成 · %@无法连接", "\(failed.joined(separator: "、"))"), tone: .amber)
            }
        }
    }

    func boot() async {
        bindStreamIfNeeded()
        guard store.hasCredentials else {
            // Re-read history here: `-uitest-reset` (and any other reset) may have cleared the
            // Keychain after AppState initialized its snapshot.
            savedPairings = store.pairingHistory
            phase = .pairing
            return
        }
        phase = .launching
        do {
            let (host, m) = try await probeBestCandidate()
            applyActiveHost(host)
            me = m
            hostInfo = m.host
            gatewayChannels = m.channels
            rememberCurrentPairing()
            phase = .main
            startStream()
            startChannelMonitorIfNeeded()
            await refreshAll()
            await openLatestSessionIfNeeded()
            if AppMotion.enabled {
                Task { [weak self] in await self?.probeChannelsAndMaybeSwitch() }
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else {
                offlineReason = OfflineReason.unreachable(e.message, host: store.host)
                phase = .offline
            }
        } catch {
            offlineReason = OfflineReason.unreachable(error.localizedDescription, host: store.host)
            phase = .offline
        }
    }

    func retryConnection() async {
        if phase == .offline || phase == .pairing || phase == .launching {
            await boot()
            return
        }
        guard store.hasCredentials else {
            signOut(message: nil, toPairing: true)
            return
        }
        conn = .connecting
        do {
            let (host, m) = try await probeBestCandidate()
            applyActiveHost(host)
            me = m
            hostInfo = m.host ?? hostInfo
            if let ch = m.channels { gatewayChannels = ch }
            rememberCurrentPairing()
            if missedCursor == nil, lastFrameSeq > 0 { missedCursor = lastFrameSeq }
            startStream(force: true)
            await refreshAll()
            startChannelMonitorIfNeeded()
            if AppMotion.enabled {
                Task { [weak self] in await self?.probeChannelsAndMaybeSwitch() }
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else {
                conn = .offline(OfflineReason.unreachable(e.message, host: store.host, title: L10n.t("连接已断开")))
            }
        } catch {
            conn = .offline(OfflineReason.unreachable(error.localizedDescription, host: store.host, title: L10n.t("连接已断开")))
        }
    }

    /// Called when the WebSocket is stuck reconnecting: probe all candidates (LAN -> Tailscale ->
    /// loopback) and restart REST + WebSocket on whichever one answers first.
    func failoverToBestCandidate() async {
        guard !failoverInFlight, !channelProbeInFlight, store.hasCredentials, (store.token ?? "").isEmpty == false else { return }
        guard phase == .main || phase == .offline else { return }
        failoverInFlight = true
        defer { failoverInFlight = false }
        do {
            let (host, m) = try await probeBestCandidate()
            applyActiveHost(host)
            me = m
            hostInfo = m.host ?? hostInfo
            if let ch = m.channels { gatewayChannels = ch }
            rememberCurrentPairing()
            if missedCursor == nil, lastFrameSeq > 0 { missedCursor = lastFrameSeq }
            failoverInFlight = false
            startStream(force: true)
            await refreshMe()
            await refreshSessions()
            if sessionId != nil { await loadSession(mode: .merge) }
            Task { [weak self] in await self?.probeChannelsAndMaybeSwitch() }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else {
                conn = .offline(OfflineReason.unreachable(e.message, host: store.host, title: L10n.t("连接已断开")))
            }
        } catch {
            conn = .offline(OfflineReason.unreachable(error.localizedDescription, host: store.host, title: L10n.t("连接已断开")))
        }
    }

    func startStream(force: Bool = false) {
        guard let token = store.token, !store.host.isEmpty else { return }
        if !force, stream.state == .open || stream.state == .connecting { return }
        stream.start(host: store.host, token: token, since: lastFrameSeq > 0 ? lastFrameSeq : nil)
    }

    func handleWSClosed(code: Int, reason: String) {
        if code == 4001 {
            signOut(message: L10n.t("设备已被桌面端吊销，请重新配对"), toPairing: true)
        } else if code == 401 {
            signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
        }
    }

    func handleWSState(_ state: StreamClient.State) {
        switch state {
        case .connecting:
            if !conn.isOnline { conn = .connecting }
        case .reconnecting(let n):
            if missedCursor == nil, lastFrameSeq > 0 { missedCursor = lastFrameSeq }
            // Stay in `.reconnecting` (capsule shows it) so the main UI is not replaced by the
            // offline screen while we probe LAN/Tailscale candidates in the background.
            conn = .reconnecting(n)
            if n == 2 || n % 6 == 0 {
                Task { [weak self] in await self?.failoverToBestCandidate() }
            }
        case .open:
            break
        case .stopped, .idle:
            break
        }
    }

    func handleWSOpen() {
        latencyMs = latencyMs ?? 0
        conn = .online(latencyMs: latencyMs)
        if phase == .launching || phase == .offline {
            phase = .main
        }
        startChannelMonitorIfNeeded()
        subscribeCurrent()
        Task { [weak self] in await self?.resyncAfterReconnect() }
    }

    func subscribeCurrent() {
        guard let sid = sessionId else {
            missedCursor = nil
            return
        }
        if let cursor = missedCursor {
            missedCursor = nil
            wsSend(.object(["type": .string("subscribe"), "sessionId": .string(sid), "since": .number(Double(cursor))]))
        } else {
            wsSend(.object(["type": .string("subscribe"), "sessionId": .string(sid)]))
        }
    }

    func resyncAfterReconnect() async {
        await refreshMe()
        await refreshSessions()
        if sessionId != nil {
            await loadSession(mode: .merge)
        }
    }

    // MARK: - foreground

    func onForeground() async {
        guard store.hasCredentials else { return }
        guard phase == .main || phase == .offline else { return }
        if phase == .offline {
            await retryConnection()
            return
        }
        startChannelMonitorIfNeeded()
        api.update(host: store.host, token: store.token)
        if stream.state != .open {
            if missedCursor == nil, lastFrameSeq > 0 { missedCursor = lastFrameSeq }
            stream.start(host: store.host, token: store.token ?? "", since: lastFrameSeq > 0 ? lastFrameSeq : nil)
            Task { [weak self] in await self?.failoverToBestCandidate() }
        }
        await probeChannelsAndMaybeSwitch()
        await refreshMe()
        await refreshSessions()
        if sessionId != nil {
            await loadSession(mode: .replace)
            subscribeCurrent()
        }
    }
}
