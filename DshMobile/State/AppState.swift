import Foundation
import SwiftUI
import UIKit

struct OfflineReason: Equatable {
    enum Kind: Equatable { case unreachable, unauthorized, revoked }
    var kind: Kind
    var title: String
    var detail: String
    var host: String

    static func unreachable(_ detail: String, host: String, title: String = L10n.t("无法连接主机")) -> OfflineReason {
        OfflineReason(kind: .unreachable, title: title, detail: detail, host: host)
    }
}

struct PairPrefill: Equatable {
    let id = UUID()
    var host: String
    var code: String
}

struct HostProbe: Equatable {
    var ok: Bool
    var title: String
    var detail: String
}

/// Bottom banner tabs: 会话任务 / 定时任务 / 设置.
enum MainTab: String, CaseIterable, Identifiable {
    case chat
    case schedules
    case settings

    var id: String { rawValue }
    var label: String {
        switch self {
        case .chat: return L10n.t("会话任务")
        case .schedules: return L10n.t("定时任务")
        case .settings: return L10n.t("设置")
        }
    }
    var icon: String {
        switch self {
        case .chat: return "bubble.left.and.text.bubble.right.fill"
        case .schedules: return "calendar.badge.clock"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Full-screen destinations presented above Home / Timeline.
enum AppRoute: Identifiable, Equatable {
    case settings
    case result(String)      // rid in the current session
    case file(String)        // workspace-relative path, opened in FileViewer → 文件
    case changes             // FileViewer → 变更
    case jobs                // jobs & terminals

    var id: String {
        switch self {
        case .settings: return "settings"
        case .result(let rid): return "result:\(rid)"
        case .file(let path): return "file:\(path)"
        case .changes: return "changes"
        case .jobs: return "jobs"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    enum Phase: Equatable { case launching, pairing, main, offline }
    enum Conn: Equatable {
        case connecting
        case online(latencyMs: Int?)
        case reconnecting(Int)
        case offline(OfflineReason)

        var isOnline: Bool { if case .online = self { return true }; return false }
        var isReconnecting: Bool { if case .reconnecting = self { return true }; return false }
    }

    // MARK: - services

    let store = KeychainStore.shared
    let api = APIClient()
    let stream = StreamClient()

    // MARK: - global published state

    @Published var phase: Phase = .launching
    @Published var conn: Conn = .connecting
    /// True while the on-screen keyboard is up (driven by TimelineView's keyboard observers);
    /// the bottom banner hides so the timeline can use the full space above the keyboard.
    @Published var keyboardVisible = false
    /// Screen-space top edge of the on-screen keyboard from the latest frame notification.
    /// SwiftUI's built-in keyboard avoidance can miss resizes that arrive without a will-change
    /// frame (the pinyin candidate bar swapping to the emoji suggestion bar makes the keyboard
    /// ~80pt taller), so TimelineView pads the remaining overlap itself.
    @Published var keyboardTop: CGFloat = UIScreen.main.bounds.height
    @Published var offlineReason: OfflineReason?
    @Published var me: Me?
    @Published var hostInfo: HostInfo?
    @Published var sessions: [Session] = []
    @Published var archivedSessions: [Session] = []
    @Published var workspaces: [Workspace] = []
    @Published var models: ModelCatalog?
    @Published var overview: Overview?
    @Published var commands: [CommandItem] = []
    @Published var skills: [SkillItem] = []
    @Published var devices: [DeviceInfo] = []
    @Published var toast: ToastMessage?
    @Published var pairPrefill: PairPrefill?
    /// Candidate origins parsed from a `dshmobile://pair?...&endpoints=...` link.
    @Published var pairLinkEndpoints: [String] = []
    /// Host currently serving REST + WebSocket (LAN preferred, Tailscale fallback).
    @Published var activeHost: String = ""
    @Published var searchQuery: String = ""
    @Published var loadingSessions = false
    @Published var listError: String?
    @Published var route: AppRoute?
    @Published var routeStack: [AppRoute] = []
    /// Currently selected bottom tab.
    @Published var mainTab: MainTab = .chat
    /// Left-side groups & sessions drawer.
    @Published var showGroups = false
    /// Currently open secondary page inside Settings (persists across `settings.revision` rebuilds).
    @Published var settingsSubpage: String?

    // schedules (dsh-schedule service)
    @Published var schedules: [ScheduleEntry] = []
    @Published var loadingSchedules = false
    @Published var schedulesError: String?
    @Published var schedulesAvailable = true
    @Published var scheduleBusy: Set<String> = []
    @Published var modelBusy = false

    // pairing UI
    @Published var pairingBusy = false
    @Published var pairingError: String?
    @Published var hostProbe: HostProbe?
    @Published var probing = false

    // connection channels (LAN / Tailscale) — phone-side probes + gateway view (0.4.1)
    @Published var channelProbes: [ChannelKind: ChannelProbe] = [:]
    @Published var gatewayChannels: ChannelsPayload?
    @Published var channelCheckedAt: Date?
    @Published var channelProbing = false

    // MARK: - current session state

    @Published var sessionId: String?
    @Published var session: Session?
    @Published var events: [SessionEvent] = []
    @Published var hasMoreEvents = false
    @Published var nextBeforeSeq: Int?
    @Published var loadingEvents = false
    @Published var loadingOlder = false
    @Published var pendingApprovals: [Approval] = []
    @Published var resolved: [String: ResolvedApproval] = [:]
    @Published var diffMap: [String: DiffFileItem] = [:]
    @Published var diffsInfo: DiffsResponse?
    @Published var streamingText = ""
    @Published var streamingReasoning = ""
    @Published var streamActive = false
    @Published var decisionsInFlight: Set<String> = []
    @Published var modeBusy = false
    @Published var timelineError: String?
    @Published var sending = false

    // MARK: - private

    private var lastFrameSeq = 0
    private var missedCursor: Int?
    private var latencyMs: Int?
    private var knownApprovalAids = Set<String>()
    private var toastTask: Task<Void, Never>?
    private var bound = false
    private var sessionsRefreshTask: Task<Void, Never>?
    private var failoverInFlight = false
    private var channelProbeInFlight = false
    private var channelMonitorTask: Task<Void, Never>?

    // MARK: - derived

    var timeline: [TimelineItem] {
        let policy = effectivePolicy(for: session).policy
        return TimelineBuilder.build(events: events,
                                     pending: pendingApprovals,
                                     resolved: resolved,
                                     policy: policy,
                                     streamingText: streamingText,
                                     streamingReasoning: streamingReasoning,
                                     streamActive: streamActive,
                                     diffMap: diffMap)
    }

    var currentPolicy: String { effectivePolicy(for: session).policy }
    var canToggleMode: Bool { (me?.canToggleAuto ?? false) && (session?.canToggleAuto ?? true) }
    var isReadOnly: Bool { me?.isReadOnly ?? false }

    var statusLine: String {
        let auto = currentPolicy == "auto"
        if !pendingApprovals.isEmpty { return L10n.f("等待确认 · %@ 项", "\(pendingApprovals.count)") }
        if (session?.isRunning ?? false) || streamActive { return auto ? L10n.t("运行中 · 免确认") : L10n.t("运行中") }
        if events.isEmpty { return auto ? L10n.t("免确认") : L10n.t("空闲") }
        return auto ? L10n.t("已完成 · 免确认") : L10n.t("已完成")
    }

    var statusTone: Tone {
        if !pendingApprovals.isEmpty { return .amber }
        if (session?.isRunning ?? false) || streamActive { return .green }
        return .neutral
    }

    /// Resolves a provider/model id pair to the catalog's readable name, falling back to the id.
    func modelDisplayName(provider: String, model: String) -> String {
        if let g = models?.groups?.first(where: { $0.id == provider }),
           let m = g.models?.first(where: { $0.id == model }) {
            return m.displayName
        }
        return model
    }

    /// Effective model for the current session: the model recorded on the session first
    /// (`next`/`lastUsed` from the host), then the host catalog default.
    var currentModel: SessionModel? {
        if let m = session?.model, !m.model.isEmpty { return m }
        if let d = models?.default, !d.model.isEmpty { return d }
        return nil
    }

    var currentModelLabel: String {
        if let m = currentModel, !m.model.isEmpty { return modelDisplayName(provider: m.provider, model: m.model) }
        return L10n.t("默认模型")
    }

    /// Effective host shown in UI: the candidate that actually answered, or the saved one.
    var pairHost: String { activeHost.isEmpty ? store.host : activeHost }

    var connectionLabel: String {
        let h = pairHost.lowercased()
        guard !h.isEmpty else { return "" }
        if h.hasPrefix("http://127.") || h.hasPrefix("http://localhost") || h.hasPrefix("http://[::1]") { return L10n.t("本机回环") }
        if h.hasPrefix("http://") { return L10n.t("局域网直连") }
        if h.hasPrefix("https://") { return L10n.t("Tailscale 远程") }
        return L10n.t("远程主机")
    }

    func effectivePolicy(for s: Session?) -> (policy: String, source: String) {
        guard let s else { return ("ask", "host") }
        if let me, (!me.followsHost || me.isReadOnly) { return ("ask", "forced-ask") }
        if let p = s.approvalPolicy {
            return (p, s.policySource ?? "host")
        }
        return (s.hostAuto ? "auto" : "ask", "host")
    }

    func session(by id: String) -> Session? {
        if sessionId == id, let session { return session }
        if let s = sessions.first(where: { $0.sessionId == id }) { return s }
        return archivedSessions.first(where: { $0.sessionId == id })
    }

    // MARK: - stream binding

    private func bindStreamIfNeeded() {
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

    // MARK: - boot / offline / sign out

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

    private func applyActiveHost(_ host: String) {
        let h = APIClient.normalizeHost(host)
        activeHost = h
        if !h.isEmpty { store.host = h }
        api.update(host: h, token: store.token)
    }

    /// Probe candidates in priority order with a short per-candidate timeout and return the first
    /// host whose `/me` answers. A 401 aborts immediately (token revoked).
    private func probeBestCandidate(extra: [String] = []) async throws -> (host: String, me: Me) {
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
    private func startChannelMonitorIfNeeded() {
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

    private func stopChannelMonitor() {
        channelMonitorTask?.cancel()
        channelMonitorTask = nil
    }

    /// Group candidates per channel kind (bare host + `/dsh-mobile` variants), keeping the
    /// LAN → Tailscale → loopback priority order from `orderedCandidates()`.
    private static func channelHostsByKind(_ candidates: [String]) -> [(kind: ChannelKind, hosts: [String])] {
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

    private func channelFailureHint(kind: ChannelKind, message: String) -> String {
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
                "appVersion": .string("0.4.6"),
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
    private func failoverToBestCandidate() async {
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

    private func startStream(force: Bool = false) {
        guard let token = store.token, !store.host.isEmpty else { return }
        if !force, stream.state == .open || stream.state == .connecting { return }
        stream.start(host: store.host, token: token, since: lastFrameSeq > 0 ? lastFrameSeq : nil)
    }

    private func handleWSClosed(code: Int, reason: String) {
        if code == 4001 {
            signOut(message: L10n.t("设备已被桌面端吊销，请重新配对"), toPairing: true)
        } else if code == 401 {
            signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
        }
    }

    private func handleWSState(_ state: StreamClient.State) {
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

    private func handleWSOpen() {
        latencyMs = latencyMs ?? 0
        conn = .online(latencyMs: latencyMs)
        if phase == .launching || phase == .offline {
            phase = .main
        }
        startChannelMonitorIfNeeded()
        subscribeCurrent()
        Task { [weak self] in await self?.resyncAfterReconnect() }
    }

    private func subscribeCurrent() {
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

    func signOut(message: String?, toPairing: Bool = true) {
        stream.stop()
        store.clear()
        api.update(host: "", token: nil)
        pairLinkEndpoints = []
        resetAllState()
        phase = toPairing ? .pairing : .launching
        if let message { toast(message, tone: .red) }
    }

    func unpair() {
        signOut(message: L10n.t("已解除配对"), toPairing: true)
    }

    private func resetAllState() {
        stopChannelMonitor()
        channelProbeInFlight = false
        channelProbing = false
        channelProbes = [:]
        gatewayChannels = nil
        channelCheckedAt = nil
        me = nil
        hostInfo = nil
        sessions = []
        archivedSessions = []
        workspaces = []
        models = nil
        overview = nil
        commands = []
        skills = []
        devices = []
        sessionId = nil
        session = nil
        events = []
        hasMoreEvents = false
        nextBeforeSeq = nil
        pendingApprovals = []
        resolved = [:]
        knownApprovalAids = []
        diffMap = [:]
        diffsInfo = nil
        streamingText = ""
        streamingReasoning = ""
        streamActive = false
        decisionsInFlight = []
        lastFrameSeq = 0
        missedCursor = nil
        latencyMs = nil
        conn = .connecting
        offlineReason = nil
        activeHost = ""
        failoverInFlight = false
        pairingError = nil
        hostProbe = nil
        listError = nil
        timelineError = nil
        route = nil
        routeStack = []
        mainTab = .chat
        showGroups = false
        schedules = []
        loadingSchedules = false
        schedulesError = nil
        schedulesAvailable = true
        scheduleBusy = []
        modelBusy = false
    }

    // MARK: - routing / clipboard helpers

    func openRoute(_ r: AppRoute) {
        if let cur = route, cur != r { routeStack.append(cur) }
        route = r
    }

    func closeRoute() {
        if let prev = routeStack.popLast() {
            route = prev
        } else {
            route = nil
        }
    }

    /// Returns true when the error was a 401 (and the session was signed out).
    @discardableResult
    func handleUnauthorizedIfNeeded(_ error: Error) -> Bool {
        if let e = error as? APIError, e.isUnauthorized {
            signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            return true
        }
        return false
    }

    func copyToPasteboard(_ text: String, label: String = L10n.t("已复制")) {
        UIPasteboard.general.string = text
        toast(label, tone: .green)
    }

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
                store.savePairing(host: candidate, token: res.token, endpoints: merged)
                store.deviceName = finalName
                applyActiveHost(candidate)
                api.update(token: res.token)
                pairLinkEndpoints = []
                me = res.me
                hostInfo = res.host ?? res.me?.host
                gatewayChannels = res.me?.channels
                phase = .main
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

    // MARK: - toasts

    func toast(_ text: String, tone: Tone = .neutral) {
        let message = ToastMessage(text: text, tone: tone)
        withAnimation(.easeOut(duration: 0.2)) { toast = message }
        toastTask?.cancel()
        let nanos = UInt64((tone == .red ? 3.4 : 2.4) * 1_000_000_000)
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            if self.toast == message {
                withAnimation(.easeIn(duration: 0.2)) { self.toast = nil }
            }
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        withAnimation(.easeIn(duration: 0.15)) { toast = nil }
    }

    // MARK: - loading

    func refreshAll() async {
        await refreshMe()
        await refreshSessions()
        await refreshMeta()
    }

    func refreshMe() async {
        do {
            let m = try await api.me()
            me = m
            hostInfo = m.host ?? hostInfo
            if let ch = m.channels { gatewayChannels = ch }
            if let s = session { session = normalizeIncoming(s, existing: s) }
        } catch let e as APIError where e.isUnauthorized {
            signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
        } catch { /* offline handled by stream state */ }
    }

    func refreshMeta() async {
        async let modelsTask: ModelCatalog? = try? api.models()
        async let workspacesTask: WorkspacesResponse? = try? api.workspaces()
        async let overviewTask: Overview? = try? api.overview()
        let (m, w, o) = await (modelsTask, workspacesTask, overviewTask)
        if let m { models = m }
        if let w {
            let list = w.workspaces ?? []
            if !list.isEmpty || workspaces.isEmpty { workspaces = list }
        }
        if let o { overview = o; if o.hostName != nil || o.dshVersion != nil {
            var h = hostInfo ?? HostInfo()
            if let n = o.hostName, !n.isEmpty { h.name = n }
            if let v = o.dshVersion, !v.isEmpty { h.dshVersion = v }
            hostInfo = h
        } }
        await refreshCommands()
    }

    func refreshCommands() async {
        // Commands/skills are resolved by the host per session; before the first session opens
        // the gateway returns an empty list, so re-fetch whenever a session becomes current.
        if let c = try? await api.commands(sessionId: sessionId) {
            commands = c.commands ?? []
            skills = c.skills ?? []
        }
    }

    func refreshSessions() async {
        loadingSessions = true
        defer { loadingSessions = false }
        do {
            async let activeTask = api.sessions(q: "", archived: false)
            async let archivedTask = api.sessions(q: "", archived: true)
            let active = try await activeTask
            let all = try await archivedTask
            guard searchQuery.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            sessions = mergeList(active)
            archivedSessions = mergeList(all.filter { $0.isArchived })
            listError = nil
            if let sid = sessionId, let s = sessions.first(where: { $0.sessionId == sid }) {
                session = normalizeIncoming(s, existing: session)
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else if e.isTransport {
                if phase == .main, !conn.isOnline { listError = nil } else { listError = e.message }
            } else {
                listError = e.message
            }
        } catch {
            listError = error.localizedDescription
        }
    }

    private func refreshSessionsSoon() {
        sessionsRefreshTask?.cancel()
        sessionsRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.refreshSessions()
        }
    }

    func search(_ query: String) async {
        searchQuery = query
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            await refreshSessions()
            return
        }
        do {
            let list = try await api.sessions(q: q)
            guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == q else { return }
            sessions = mergeList(list)
            listError = nil
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { listError = e.message }
        } catch {
            listError = error.localizedDescription
        }
    }

    // MARK: - session normalization / merging

    private func normalizeIncoming(_ s: Session, existing: Session?) -> Session {
        var out = s
        if let existing {
            if out.canToggleAuto == nil { out.canToggleAuto = existing.canToggleAuto }
            if out.approvalPolicy == nil {
                out.approvalPolicy = existing.approvalPolicy
                out.policySource = existing.policySource
            }
        }
        if let me, (!me.followsHost || me.isReadOnly) {
            out.approvalPolicy = "ask"
            out.policySource = "forced-ask"
        }
        if out.canToggleAuto == nil, let me { out.canToggleAuto = me.canToggleAuto }
        return out
    }

    private func mergeList(_ incoming: [Session]) -> [Session] {
        var known: [String: Session] = [:]
        for s in archivedSessions { known[s.sessionId] = s }
        for s in sessions { known[s.sessionId] = s }
        if let session { known[session.sessionId] = session }
        return incoming.map { normalizeIncoming($0, existing: known[$0.sessionId]) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private func updateSessionEverywhere(_ s: Session) {
        if let idx = sessions.firstIndex(where: { $0.sessionId == s.sessionId }) { sessions[idx] = s }
        if let idx = archivedSessions.firstIndex(where: { $0.sessionId == s.sessionId }) { archivedSessions[idx] = s }
        if sessionId == s.sessionId { session = s }
    }

    private func mergeSessionFrame(_ raw: Session) {
        let cur = (sessionId == raw.sessionId ? session : nil) ?? sessions.first(where: { $0.sessionId == raw.sessionId })
        let merged = normalizeIncoming(raw, existing: cur)
        if let idx = sessions.firstIndex(where: { $0.sessionId == raw.sessionId }) {
            if merged.isArchived { sessions.remove(at: idx) } else { sessions[idx] = merged }
        }
        if sessionId == raw.sessionId {
            var s = merged
            s.pendingApprovalCount = pendingApprovals.count
            session = s
            if let idx = sessions.firstIndex(where: { $0.sessionId == s.sessionId }) {
                sessions[idx] = s
            }
        }
    }

    // MARK: - WebSocket frames

    private func wsSend(_ value: JSONValue) {
        stream.send(value)
    }

    private func handleFrame(_ v: JSONValue) {
        let type = v["type"]?.string ?? ""
        if type != "hello", let seq = v["seq"]?.int, seq > lastFrameSeq {
            lastFrameSeq = seq
            stream.updateSince(seq)
        }
        switch type {
        case "hello":
            if let h: HostInfo = v["host"]?.decode(HostInfo.self) { hostInfo = h }
        case "snapshot":
            guard let d = v["data"] else { break }
            if let m: Me = d["me"]?.decode(Me.self) {
                me = m
                hostInfo = m.host ?? hostInfo
                if let ch = m.channels { gatewayChannels = ch }
            }
            if let ss: [Session] = d["sessions"]?.decode([Session].self) {
                sessions = mergeList(ss)
                if let sid = sessionId, let s = sessions.first(where: { $0.sessionId == sid }) {
                    var cur = normalizeIncoming(s, existing: session)
                    cur.pendingApprovalCount = pendingApprovals.count
                    session = cur
                }
            }
            if let ws: [Workspace] = d["workspaces"]?.decode([Workspace].self), !ws.isEmpty {
                workspaces = ws
            }
            if let pending: [Approval] = d["pendingApprovals"]?.decode([Approval].self) {
                applySnapshotPending(pending)
            }
            refreshSessionsSoon()
        case "sessions":
            if let ss: [Session] = v["data"]?["sessions"]?.decode([Session].self) {
                sessions = mergeList(ss)
                if let sid = sessionId, let s = sessions.first(where: { $0.sessionId == sid }) {
                    var cur = normalizeIncoming(s, existing: session)
                    cur.pendingApprovalCount = pendingApprovals.count
                    session = cur
                }
            }
        case "session":
            if let s: Session = v["data"]?["session"]?.decode(Session.self) {
                mergeSessionFrame(s)
            }
        case "event":
            guard let sid = v["sessionId"]?.string, sid == sessionId else { break }
            if let ev: SessionEvent = v["data"]?["event"]?.decode(SessionEvent.self) { appendEvent(ev) }
        case "chunk":
            guard let sid = v["sessionId"]?.string, sid == sessionId, let frame = v["data"]?["frame"] else { break }
            handleChunkFrame(frame)
        case "approval":
            guard let sid = v["sessionId"]?.string, let a: Approval = v["data"]?["approval"]?.decode(Approval.self) else { break }
            handleApprovalFrame(a, sid: sid)
        case "approval_resolved":
            guard let d = v["data"] else { break }
            let aid = d["approval"]?["aid"]?.string ?? ""
            guard !aid.isEmpty else { break }
            let sid = d["approval"]?["sessionId"]?.string ?? v["sessionId"]?.string
            let r = ResolvedApproval(aid: aid,
                                     sessionId: sid,
                                     callId: d["approval"]?["callId"]?.string,
                                     tool: d["approval"]?["tool"]?.string,
                                     decision: d["decision"]?.string ?? "cancelled",
                                     outcome: d["outcome"]?.string,
                                     by: d["by"]?.string,
                                     at: Date().millisecondsSince1970)
            applyResolved(r, sid: sid)
        case "resync":
            let reason = v["data"]?["reason"]?.string ?? "gap"
            missedCursor = nil
            Task { [weak self] in
                guard let self else { return }
                if let sid = self.sessionId {
                    self.streamingText = ""
                    self.streamingReasoning = ""
                    self.streamActive = false
                    await self.loadSession(mode: .replace)
                    self.wsSend(.object(["type": .string("subscribe"), "sessionId": .string(sid)]))
                } else {
                    await self.refreshSessions()
                }
                _ = reason
            }
        case "error":
            let code = v["code"]?.string ?? ""
            let msg = v["message"]?.string ?? code
            if code == "TOO_MANY_SUBSCRIPTIONS" { break }
            toast(msg.isEmpty ? L10n.t("服务端返回错误") : msg, tone: .red)
        default:
            break
        }
    }

    private func applySnapshotPending(_ list: [Approval]) {
        var counts: [String: Int] = [:]
        for a in list { counts[a.sessionId, default: 0] += 1 }
        for i in sessions.indices {
            sessions[i].pendingApprovalCount = counts[sessions[i].sessionId] ?? 0
        }
        let wasKnown = knownApprovalAids
        knownApprovalAids = Set(list.map { $0.aid })
        _ = wasKnown
        if let sid = sessionId {
            // Snapshot is server truth; WS frames that arrived during the snapshot request
            // are preserved (they are newer than the snapshot's pending list).
            let serverAids = Set(list.map { $0.aid })
            let current = list.filter { $0.sessionId == sid }
            let extra = pendingApprovals.filter { $0.sessionId == sid && !serverAids.contains($0.aid) && (($0.createdAt ?? 0) > Date().millisecondsSince1970 - 2000) }
            pendingApprovals = current + extra.filter { a in !current.contains(where: { $0.aid == a.aid }) }
            if var s = session, s.sessionId == sid {
                s.pendingApprovalCount = pendingApprovals.count
                session = s
            }
        }
    }

    private static func isKnown(_ aid: String) -> Bool { false }

    private func handleApprovalFrame(_ a: Approval, sid: String) {
        if sid == sessionId {
            if !pendingApprovals.contains(where: { $0.aid == a.aid }) {
                pendingApprovals.append(a)
            }
            knownApprovalAids.insert(a.aid)
            if var s = session, s.sessionId == sid {
                s.pendingApprovalCount = pendingApprovals.count
                session = s
            }
            if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) {
                sessions[idx].pendingApprovalCount = pendingApprovals.count
            }
        } else {
            if !knownApprovalAids.contains(a.aid) {
                knownApprovalAids.insert(a.aid)
                if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) {
                    sessions[idx].pendingApprovalCount = (sessions[idx].pendingApprovalCount ?? 0) + 1
                }
            }
        }
    }

    private func applyResolved(_ r: ResolvedApproval, sid: String?) {
        let wasKnown = knownApprovalAids.remove(r.aid) != nil
        resolved[r.aid] = r
        pendingApprovals.removeAll { $0.aid == r.aid }
        let target = sid ?? r.sessionId
        if let target {
            if target == sessionId {
                if var s = session, s.sessionId == target {
                    s.pendingApprovalCount = pendingApprovals.count
                    session = s
                }
                if let idx = sessions.firstIndex(where: { $0.sessionId == target }) {
                    sessions[idx].pendingApprovalCount = pendingApprovals.count
                }
            } else if wasKnown, let idx = sessions.firstIndex(where: { $0.sessionId == target }) {
                sessions[idx].pendingApprovalCount = max(0, (sessions[idx].pendingApprovalCount ?? 0) - 1)
            }
        }
    }

    private func handleChunkFrame(_ frame: JSONValue) {
        let ftype = frame["type"]?.string ?? ""
        switch ftype {
        case "start":
            streamingText = ""
            streamingReasoning = ""
            streamActive = true
        case "chunk":
            guard let chunk = frame["chunk"] else { break }
            let ct = chunk["type"]?.string ?? ""
            switch ct {
            case "block-start":
                let blockType = chunk["blockType"]?.string ?? ""
                if blockType == "text" {
                    streamingText = ""
                    streamActive = true
                } else if blockType == "reasoning" {
                    streamingReasoning = ""
                }
            case "reasoning-delta":
                if let t = chunk["text"]?.string {
                    streamingReasoning += t
                    streamActive = true
                }
            case "text-delta":
                if let t = chunk["text"]?.string {
                    streamingText += t
                    streamActive = true
                }
            default:
                break
            }
        case "end":
            let kind = frame["outcome"]?["kind"]?.string ?? ""
            if kind == "abandoned" || kind == "error" {
                streamingText = ""
                streamingReasoning = ""
                streamActive = false
            } else if kind == "cancelled" {
                streamActive = false
            }
        default:
            break
        }
    }

    private func appendEvent(_ ev: SessionEvent) {
        guard TimelineBuilder.isRenderableEvent(ev) else { return }
        if events.contains(where: { $0.seq == ev.seq }) { return }
        events.append(ev)
        events.sort { $0.seq < $1.seq }
        switch ev.type {
        case "assistant/message":
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
        case "turn/end":
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
            if var s = session {
                s.running = false
                session = s
            }
            if let sid = sessionId, let idx = sessions.firstIndex(where: { $0.sessionId == sid }) {
                sessions[idx].running = false
            }
            refreshAfterTurnEndSoon()
        case "turn/start":
            if var s = session {
                if !s.isRunning {
                    s.running = true
                    session = s
                }
            }
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
        case "user/message":
            if var s = session, !s.isRunning {
                s.running = true
                session = s
            }
        case "tool/call":
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
        case "session/title":
            if let title = ev.data?["title"]?.string, var s = session {
                s.title = title
                session = s
            }
        default:
            break
        }
    }

    private func refreshAfterTurnEndSoon() {
        Task { [weak self] in
            guard let self else { return }
            await self.refreshAfterTurnEnd()
        }
    }

    private func refreshAfterTurnEnd() async {
        guard let sid = sessionId else { return }
        do {
            let detail = try await api.sessionDetail(sid)
            guard sid == sessionId else { return }
            let merged = normalizeIncoming(detail.session, existing: session)
            session = merged
            if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) { sessions[idx] = merged }
            pendingApprovals = (detail.pendingApprovals ?? []).filter { !decisionsInFlight.contains($0.aid) || true }
            if (me?.permissions?.allowFiles ?? true), let d = try? await api.diffs(sid) {
                guard sid == sessionId else { return }
                diffsInfo = d
                var m: [String: DiffFileItem] = [:]
                for f in d.files { m[f.path] = f }
                diffMap = m
            }
        } catch let e as APIError where e.isUnauthorized {
            signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
        } catch { /* ignore */ }
    }

    private func resyncAfterReconnect() async {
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

    // MARK: - sessions (open / close / load)

    func openSession(_ id: String) async {
        if let old = sessionId, old != id {
            wsSend(.object(["type": .string("unsubscribe"), "sessionId": .string(old)]))
        }
        if sessionId != id {
            events = []
            hasMoreEvents = false
            nextBeforeSeq = nil
            pendingApprovals = []
            resolved = [:]
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
            diffMap = [:]
            diffsInfo = nil
            timelineError = nil
        }
        sessionId = id
        mainTab = .chat
        missedCursor = nil
        session = sessions.first(where: { $0.sessionId == id }) ?? session
        if let s = session { session = normalizeIncoming(s, existing: s) }
        wsSend(.object(["type": .string("subscribe"), "sessionId": .string(id)]))
        await loadSession(mode: .replace)
        await refreshCommands()
    }

    func closeSession() {
        if let sid = sessionId {
            wsSend(.object(["type": .string("unsubscribe"), "sessionId": .string(sid)]))
        }
        sessionId = nil
        session = nil
        events = []
        hasMoreEvents = false
        nextBeforeSeq = nil
        pendingApprovals = []
        resolved = [:]
        diffMap = [:]
        diffsInfo = nil
        streamingText = ""
        streamingReasoning = ""
        streamActive = false
        timelineError = nil
        mainTab = .chat
        refreshSessionsSoon()
    }

    enum LoadMode { case replace, merge }

    func loadSession(mode: LoadMode) async {
        guard let sid = sessionId else { return }
        let started = Date().millisecondsSince1970
        if mode == .replace { loadingEvents = true }
        defer { if mode == .replace { loadingEvents = false } }
        do {
            let detail = try await api.sessionDetail(sid)
            guard sid == sessionId else { return }
            let page = try await api.events(sid, limit: mode == .replace ? 200 : 150)
            guard sid == sessionId else { return }
            applyEventsPage(page, replace: mode == .replace)
            let merged = normalizeIncoming(detail.session, existing: session)
            session = merged
            if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) { sessions[idx] = merged }
            let serverPending = detail.pendingApprovals ?? []
            if mode == .replace {
                pendingApprovals = serverPending.filter { !decisionsInFlight.contains($0.aid) }
                knownApprovalAids = Set(pendingApprovals.map { $0.aid })
            } else {
                let serverAids = Set(serverPending.map { $0.aid })
                let fresh = pendingApprovals.filter { !serverAids.contains($0.aid) && !resolved.keys.contains($0.aid) && ($0.createdAt ?? 0) > started }
                pendingApprovals = serverPending.filter { !decisionsInFlight.contains($0.aid) } + fresh
                knownApprovalAids = Set(pendingApprovals.map { $0.aid })
            }
            if var s = session, s.sessionId == sid { s.pendingApprovalCount = pendingApprovals.count; session = s }
            timelineError = nil
            if (me?.permissions?.allowFiles ?? true), let d = try? await api.diffs(sid) {
                guard sid == sessionId else { return }
                diffsInfo = d
                var m: [String: DiffFileItem] = [:]
                for f in d.files { m[f.path] = f }
                diffMap = m
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return
            }
            guard sid == sessionId else { return }
            if mode == .replace { timelineError = errorText(e, action: L10n.t("加载会话")) }
        } catch {
            if sid == sessionId, mode == .replace { timelineError = error.localizedDescription }
        }
    }

    private func applyEventsPage(_ page: EventsPage, replace: Bool) {
        let visible = page.events.filter(TimelineBuilder.isRenderableEvent)
        if replace {
            events = visible.sorted { $0.seq < $1.seq }
        } else {
            let existing = Set(events.map { $0.seq })
            let incoming = visible.filter { !existing.contains($0.seq) }
            if !incoming.isEmpty {
                events.append(contentsOf: incoming)
                events.sort { $0.seq < $1.seq }
            }
        }
        hasMoreEvents = page.hasMore ?? false
        nextBeforeSeq = page.nextBeforeSeq
    }

    func loadOlderEvents() async {
        guard let sid = sessionId, let before = nextBeforeSeq, hasMoreEvents, !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await api.events(sid, beforeSeq: before, limit: 200)
            guard sid == sessionId else { return }
            let existing = Set(events.map { $0.seq })
            let merged = events + page.events.filter { TimelineBuilder.isRenderableEvent($0) && !existing.contains($0.seq) }
            events = merged.sorted { $0.seq < $1.seq }
            hasMoreEvents = page.hasMore ?? false
            nextBeforeSeq = page.nextBeforeSeq
        } catch {
            toast(L10n.f("加载更早历史失败：%@", "\(errorText(error, action: L10n.t("加载历史")))"), tone: .red)
        }
    }

    // MARK: - composer actions

    func send(text: String) async {
        guard let sid = sessionId else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let wasRunning = session?.isRunning ?? false
        let mode = wasRunning ? "steer" : "queue"
        sending = true
        defer { sending = false }
        do {
            let res = try await api.input(sid, text: trimmed, mode: mode)
            if let s = res.session {
                let merged = normalizeIncoming(s, existing: session)
                updateSessionEverywhere(merged)
                if sessionId == sid { session = merged }
            }
            if mode == "steer" {
                toast(L10n.t("已插话 · 模型会在当前步骤后收到"), tone: .accent)
            } else if var s = session, !s.isRunning {
                s.running = true
                session = s
                if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) { sessions[idx].running = true }
            }
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { toast(L10n.f("发送失败 · %@", "\(errorText(e, action: L10n.t("发送")))"), tone: .red) }
        } catch {
            toast(L10n.f("发送失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func stopTurn() async {
        guard let sid = sessionId else { return }
        do {
            _ = try await api.cancel(sid)
            toast(L10n.t("已请求停止"), tone: .amber)
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { toast(L10n.f("停止失败 · %@", "\(errorText(e, action: L10n.t("停止")))"), tone: .red) }
        } catch {
            toast(L10n.f("停止失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    // MARK: - approvals

    func decide(_ approval: Approval, decision: String) async {
        let sid = sessionId ?? approval.sessionId
        guard !decisionsInFlight.contains(approval.aid) else { return }
        decisionsInFlight.insert(approval.aid)
        defer { decisionsInFlight.remove(approval.aid) }
        do {
            let res = try await api.decide(sid, aid: approval.aid, decision: decision)
            let effDecision = res.decision ?? decision
            let r = ResolvedApproval(aid: approval.aid,
                                     sessionId: sid,
                                     callId: approval.callId,
                                     tool: approval.tool,
                                     decision: effDecision,
                                     outcome: res.outcome,
                                     by: res.by,
                                     alreadyDecided: res.alreadyDecided ?? false,
                                     at: Date().millisecondsSince1970)
            applyResolved(r, sid: sid)
            if let s = res.session {
                let merged = normalizeIncoming(s, existing: session)
                if sessionId == sid { session = merged }
                updateSessionEverywhere(merged)
            }
            if res.alreadyDecided == true {
                toast(L10n.t("该确认已处理过（幂等，未重复执行）"), tone: .neutral)
            } else {
                switch decision {
                case "allow": toast(L10n.t("已允许一次"), tone: .green)
                case "deny": toast(L10n.t("已拒绝"), tone: .red)
                case "allow_session": toast(L10n.t("已允许本次会话 · 后续工具不再逐次提醒"), tone: .amber)
                default: break
                }
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return
            }
            if e.code == "APPROVAL_NOT_FOUND" {
                pendingApprovals.removeAll { $0.aid == approval.aid }
                resolved[approval.aid] = ResolvedApproval(aid: approval.aid,
                                                          sessionId: sid,
                                                          callId: approval.callId,
                                                          tool: approval.tool,
                                                          decision: "cancelled",
                                                          outcome: "cancelled",
                                                          by: "host",
                                                          at: Date().millisecondsSince1970)
                if var s = session, s.sessionId == sid { s.pendingApprovalCount = pendingApprovals.count; session = s }
                toast(L10n.t("该确认已在桌面端处理或已过期"), tone: .amber)
            } else {
                toast(L10n.f("审批失败 · %@", "\(errorText(e, action: L10n.t("审批")))"), tone: .red)
            }
        } catch {
            toast(L10n.f("审批失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    // MARK: - approval mode (v3)

    func toggleMode() async {
        guard let sid = sessionId, var s = session, !modeBusy else { return }
        guard canToggleMode else {
            toast(L10n.t("桌面端未允许切换免确认 · 仅可查看"), tone: .amber)
            return
        }
        let target = effectivePolicy(for: s).policy == "auto" ? "ask" : "auto"
        let prevPolicy = s.approvalPolicy
        let prevSource = s.policySource
        // Optimistic update; rolled back on failure.
        s.approvalPolicy = target
        s.policySource = "optimistic"
        session = s
        modeBusy = true
        defer { modeBusy = false }
        do {
            let res = try await api.setMode(sid, policy: target)
            if let updated = res.session {
                let merged = normalizeIncoming(updated, existing: s)
                if sessionId == sid { session = merged }
                updateSessionEverywhere(merged)
            }
            if target == "auto" {
                let waiting = pendingApprovals.count
                toast(waiting > 0 ? L10n.f("已切到免确认 · %@ 项待确认直接通过", "\(waiting)") : L10n.t("已切到免确认 · 后续工具直接运行，不再提醒"), tone: .green)
            } else {
                toast(L10n.t("已切到逐次确认 · 后续工具调用会先询问"), tone: .amber)
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return
            }
            rollbackMode(sid: sid, policy: prevPolicy, source: prevSource)
            switch e.code {
            case "MODE_TOGGLE_FORBIDDEN": toast(L10n.t("切换失败 · 桌面端未允许切换免确认"), tone: .red)
            case "MODE_UNSUPPORTED": toast(L10n.t("切换失败 · 当前会话不支持切换免确认"), tone: .red)
            default: toast(L10n.f("切换失败 · %@（已回滚）", "\(errorText(e, action: L10n.t("切换模式")))"), tone: .red)
            }
        } catch {
            rollbackMode(sid: sid, policy: prevPolicy, source: prevSource)
            toast(L10n.t("切换失败 · 网络异常（已回滚）"), tone: .red)
        }
    }

    private func rollbackMode(sid: String, policy: String?, source: String?) {
        if var cur = session, cur.sessionId == sid {
            cur.approvalPolicy = policy
            cur.policySource = source
            session = cur
        }
    }

    // MARK: - session management

    /// First screen after launch/pairing shows the most recent (non-archived) session content.
    private func openLatestSessionIfNeeded() async {
        guard sessionId == nil, let latest = sessions.first(where: { !$0.isArchived }) else { return }
        await openSession(latest.sessionId)
    }

    /// Change the model used by the next turn of the current session via `POST /sessions/:id/model`.
    @discardableResult
    func setModel(provider: String, model: String, reasoningEffort: String? = nil) async -> Bool {
        guard let sid = sessionId, !sid.isEmpty else { return false }
        if isReadOnly || !(me?.permissions?.allowInput ?? true) {
            toast(L10n.t("只读模式 · 仅可查看"), tone: .amber)
            return false
        }
        guard !modelBusy else { return false }
        modelBusy = true
        defer { modelBusy = false }
        do {
            let res = try await api.setSessionModel(sid, provider: provider, model: model, reasoningEffort: reasoningEffort)
            let selected = res.selected ?? SessionModel(provider: provider, model: model, reasoningEffort: reasoningEffort)
            if let s = res.session {
                let merged = normalizeIncoming(s, existing: session)
                updateSessionEverywhere(merged)
                session = merged
            } else if var cur = session {
                cur.model = selected
                updateSessionEverywhere(cur)
                session = cur
            }
            store.lastModelKey = "\(provider)/\(model)"
            toast(L10n.f("已切换模型 · %@", modelDisplayName(provider: selected.provider, model: selected.model)), tone: .green)
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else {
                toast(L10n.f("切换模型失败 · %@", "\(errorText(e, action: L10n.t("切换模型")))"), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("切换模型失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }

    // MARK: - schedules

    func refreshSchedules() async {
        loadingSchedules = true
        defer { loadingSchedules = false }
        do {
            let res = try await api.schedules()
            schedules = res.items
            schedulesAvailable = res.available ?? true
            schedulesError = nil
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else if e.isNotFound {
                schedulesAvailable = false
                schedulesError = L10n.t("当前网关不支持定时任务 · 请更新 dsh-mobile-gateway 插件")
            } else {
                schedulesError = errorText(e, action: L10n.t("加载定时任务"))
            }
        } catch {
            schedulesError = error.localizedDescription
        }
    }

    func isScheduleBusy(_ id: String) -> Bool { scheduleBusy.contains(id) }

    private func markScheduleBusy(_ id: String) { scheduleBusy.insert(id) }
    private func clearScheduleBusy(_ id: String) { scheduleBusy.remove(id) }

    func runSchedule(_ entry: ScheduleEntry) async {
        guard !scheduleBusy.contains(entry.id) else { return }
        markScheduleBusy(entry.id)
        defer { clearScheduleBusy(entry.id) }
        do {
            let res = try await api.runSchedule(entry.id)
            if let updated = res.schedule {
                if let idx = schedules.firstIndex(where: { $0.id == updated.id }) { schedules[idx] = updated }
            }
            toast(L10n.f("已立即运行 · %@", "\(entry.displayTitle)"), tone: .green)
            await refreshSchedules()
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true) }
            else { toast(L10n.f("运行失败 · %@", "\(errorText(e, action: L10n.t("立即运行")))"), tone: .red) }
        } catch {
            toast(L10n.f("运行失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func toggleSchedule(_ entry: ScheduleEntry) async {
        guard !entry.isEnded, !scheduleBusy.contains(entry.id) else { return }
        let next = !entry.isActive
        markScheduleBusy(entry.id)
        defer { clearScheduleBusy(entry.id) }
        do {
            let res = try await api.setScheduleActive(entry.id, active: next)
            if let updated = res.schedule {
                if let idx = schedules.firstIndex(where: { $0.id == updated.id }) { schedules[idx] = updated }
            } else if let idx = schedules.firstIndex(where: { $0.id == entry.id }) {
                schedules[idx].status = next ? "active" : "paused"
            }
            toast(next ? L10n.t("已恢复定时任务") : L10n.t("已暂停定时任务"), tone: .green)
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true) }
            else { toast(L10n.f("操作失败 · %@", "\(errorText(e, action: L10n.t("切换定时任务")))"), tone: .red) }
        } catch {
            toast(L10n.f("操作失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func deleteSchedule(_ entry: ScheduleEntry) async {
        guard !scheduleBusy.contains(entry.id) else { return }
        markScheduleBusy(entry.id)
        defer { clearScheduleBusy(entry.id) }
        do {
            _ = try await api.deleteSchedule(entry.id)
            schedules.removeAll { $0.id == entry.id }
            toast(L10n.t("已删除定时任务"), tone: .green)
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true) }
            else { toast(L10n.f("删除失败 · %@", "\(errorText(e, action: L10n.t("删除定时任务")))"), tone: .red) }
        } catch {
            toast(L10n.f("删除失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func createSessionAndOpen(text: String, workspaceId: String?, model: SessionModel?) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let res = try await api.createSession(text: trimmed, workspaceId: workspaceId, model: model)
            let s = normalizeIncoming(res.session, existing: nil)
            sessions.removeAll { $0.sessionId == s.sessionId }
            sessions.insert(s, at: 0)
            if let workspaceId, !workspaceId.isEmpty { store.lastWorkspaceId = workspaceId }
            if let model { store.lastModelKey = "\(model.provider)/\(model.model)" }
            await openSession(s.sessionId)
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else if e.code == "NO_WORKSPACE" {
                toast(L10n.t("主机上没有可用工作区 · 请先在桌面端打开一个项目"), tone: .red)
            } else {
                toast(L10n.f("新建会话失败 · %@", "\(errorText(e, action: L10n.t("新建会话")))"), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("新建会话失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }

    func renameSession(_ sid: String, title: String) async -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            toast(L10n.t("标题不能为空"), tone: .amber)
            return false
        }
        do {
            let s = try await api.renameSession(sid, title: t)
            let existing = session(by: sid)
            let merged = normalizeIncoming(s, existing: existing)
            updateSessionEverywhere(merged)
            if sessionId == sid { session = merged }
            toast(L10n.t("已重命名"), tone: .green)
            return true
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { toast(L10n.f("重命名失败 · %@", "\(errorText(e, action: L10n.t("重命名")))"), tone: .red) }
            return false
        } catch {
            toast(L10n.f("重命名失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }

    func archiveSession(_ sid: String, archived: Bool) async {
        let existing = session(by: sid)
        do {
            _ = try await api.archiveSession(sid, archived: archived)
            if archived {
                if let s = existing {
                    var m = s
                    m.archived = true
                    sessions.removeAll { $0.sessionId == sid }
                    archivedSessions.removeAll { $0.sessionId == sid }
                    archivedSessions.insert(m, at: 0)
                }
            } else if var s = existing {
                s.archived = false
                archivedSessions.removeAll { $0.sessionId == sid }
                sessions.removeAll { $0.sessionId == sid }
                sessions.insert(s, at: 0)
            }
            toast(archived ? L10n.t("已归档 · 可在「已归档」中恢复") : L10n.t("已恢复会话"), tone: .green)
            await refreshSessions()
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { toast(L10n.f("%@失败 · %@", "\(archived ? L10n.t("归档") : L10n.t("恢复"))", "\(errorText(e, action: archived ? L10n.t("归档") : L10n.t("恢复")))"), tone: .red) }
        } catch {
            toast(L10n.f("操作失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func loadArchived() async {
        if let list = try? await api.sessions(q: "", archived: true) {
            archivedSessions = mergeList(list.filter { $0.isArchived })
        }
    }

    // MARK: - devices / settings

    func refreshDevices() async {
        do {
            let res = try await api.devices()
            devices = res.devices
        } catch let e as APIError where e.isUnauthorized {
            signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
        } catch { /* ignore */ }
    }

    func renameThisDevice(_ name: String) async {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            toast(L10n.t("设备名称不能为空"), tone: .amber)
            return
        }
        do {
            let m = try await api.renameMe(name: clean)
            me = m
            store.deviceName = clean
            toast(L10n.t("设备名称已更新"), tone: .green)
            await refreshDevices()
        } catch let e as APIError {
            toast(L10n.f("改名失败 · %@", "\(errorText(e, action: L10n.t("改名")))"), tone: .red)
        } catch {
            toast(L10n.f("改名失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func revoke(_ device: DeviceInfo) async {
        do {
            _ = try await api.revokeDevice(deviceId: device.deviceId)
            toast(L10n.f("已吊销「%@」", "\(device.displayName)"), tone: .green)
            await refreshDevices()
        } catch let e as APIError {
            if e.code == "CANNOT_REVOKE_SELF" {
                toast(L10n.t("不能在设备列表中吊销当前设备，请用「解除配对」"), tone: .amber)
            } else {
                toast(L10n.f("吊销失败 · %@", "\(errorText(e, action: L10n.t("吊销")))"), tone: .red)
            }
        } catch {
            toast(L10n.f("吊销失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func refreshOverview() async {
        if let o = try? await api.overview() { overview = o }
    }

    // MARK: - error text

    func errorText(_ error: Error, action: String) -> String {
        guard let e = error as? APIError else { return error.localizedDescription }
        switch e.code {
        case "MODE_TOGGLE_FORBIDDEN": return L10n.t("桌面端未允许这台手机切换免确认模式")
        case "MODE_UNSUPPORTED": return L10n.t("当前会话不支持切换免确认模式")
        case "READ_ONLY": return L10n.f("只读模式已开启，不能%@", "\(action)")
        case "PERMISSION_DENIED": return L10n.f("设备权限不足，不能%@", "\(action)")
        case "PATH_FORBIDDEN": return L10n.t("路径不在允许的工作区范围内")
        case "PATH_NOT_FOUND": return L10n.t("文件或目录不存在")
        case "NOT_TEXT": return L10n.t("这是二进制文件，不能按文本打开")
        case "FILE_TOO_LARGE": return L10n.t("文件过大，请使用分享或原始文件查看")
        case "RESULT_NOT_FOUND": return L10n.t("结果不存在或已过期")
        case "SESSION_NOT_FOUND": return L10n.t("会话不存在或已被删除")
        case "APPROVAL_NOT_FOUND": return L10n.t("确认请求已被处理")
        case "NO_WORKSPACE": return L10n.t("主机上没有可用工作区")
        case "MODEL_UNAVAILABLE": return L10n.t("模型不可用")
        default: return e.message
        }
    }
}
