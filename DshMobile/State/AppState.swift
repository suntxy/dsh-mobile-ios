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

/// Sub-pages inside the Schedules tab (top segmented bar): current tasks vs run history.
enum ScheduleSection: String {
    case tasks, results
    var label: String { self == .tasks ? L10n.t("任务") : L10n.t("结果") }
}

/// Full-screen destinations presented above Home / Timeline.
enum AppRoute: Identifiable, Equatable {
    case settings
    case result(String)      // rid in the current session
    case file(String)        // workspace-relative path, opened in FileViewer → 文件
    case changes             // FileViewer → 变更
    case results             // FileViewer → 结果与产物（全部产物）
    case jobs                // jobs & terminals

    var id: String {
        switch self {
        case .settings: return "settings"
        case .result(let rid): return "result:\(rid)"
        case .file(let path): return "file:\(path)"
        case .changes: return "changes"
        case .results: return "results"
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
    /// dsh's live permission-preset catalog (same options as its composer selector).
    @Published var permissionCatalog: PermissionCatalog?
    @Published var overview: Overview?
    @Published var commands: [CommandItem] = []
    @Published var skills: [SkillItem] = []
    @Published var devices: [DeviceInfo] = []
    @Published var toast: ToastMessage?
    @Published var scheduledNotice: ScheduledNotice?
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
    /// Direct full-screen image request (Photos-style). Presented above everything from
    /// RootView, so conversation images never pass through the file viewer first.
    @Published var photoPreview: PhotoPreviewRequest?
    /// Currently selected bottom tab.
    @Published var mainTab: MainTab = .chat
    @Published var scheduleSection: ScheduleSection = .tasks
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
    /// Remembered Macs (most recent first); survives transient disconnects and automatic sign-out.
    @Published var savedPairings: [PairingRecord] = KeychainStore.shared.pairingHistory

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
    @Published var pendingQuestions: [PendingQuestion] = []
    @Published var questionsInFlight: Set<String> = []
    @Published var scheduleResults: [ScheduleResultItem] = []
    @Published var scheduleResultsTotal = 0
    @Published var scheduleResultsAvailable = true
    @Published var loadingScheduleResults = false
    @Published var scheduleResultsError: String?
    @Published var plugins: [PluginBundle] = []
    @Published var pluginsAvailable: Bool?
    @Published var loadingPlugins = false
    @Published var pluginBusy: Set<String> = []
    @Published var pluginInstallBusy = false
    @Published var pluginsError: String?
    @Published var resolved: [String: ResolvedApproval] = [:]
    @Published var diffMap: [String: DiffFileItem] = [:]
    @Published var diffsInfo: DiffsResponse?
    /// Per-turn changed-file summaries (dsh workspace/changes), keyed by the announcing event seq.
    @Published var workspaceChanges: [Int: WorkspaceChangesSummary] = [:]
    @Published var streamingText = ""
    @Published var streamingReasoning = ""
    @Published var streamActive = false
    @Published var decisionsInFlight: Set<String> = []
    @Published var permissionBusy = false
    /// Gates host-default settings writes (permission preset / default model).
    @Published var defaultsBusy = false
    @Published var timelineError: String?
    @Published var sending = false

    // MARK: - internal bookkeeping
    //
    // Stored here (the only file allowed to declare AppState storage); mutated exclusively by
    // the `AppState+*` extensions. Views must treat these as read-only implementation details.

    var lastFrameSeq = 0
    var missedCursor: Int?
    var latencyMs: Int?
    var knownApprovalAids = Set<String>()
    var toastTask: Task<Void, Never>?
    var scheduledNoticeTask: Task<Void, Never>?
    var bound = false
    var sessionsRefreshTask: Task<Void, Never>?
    var sessionsRefreshGeneration = 0
    var failoverInFlight = false
    var channelProbeInFlight = false
    var channelMonitorTask: Task<Void, Never>?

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
                                     diffMap: diffMap,
                                     changes: workspaceChanges)
    }

    var currentPolicy: String { effectivePolicy(for: session).policy }
    /// The gateway's allowToggleAuto grant now covers the full dsh permission-preset selector.
    var canChangePermission: Bool { (me?.canToggleAuto ?? false) && (session?.canToggleAuto ?? true) }
    var isReadOnly: Bool { me?.isReadOnly ?? false }

    var statusLine: String {
        if !pendingApprovals.isEmpty { return L10n.f("等待确认 · %@ 项", "\(pendingApprovals.count)") }
        if (session?.isRunning ?? false) || streamActive { return L10n.t("运行中") }
        if events.isEmpty { return L10n.t("空闲") }
        return L10n.t("已完成")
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

    /// The session's current dsh permission preset machine value. A gateway that predates
    /// `/permission-presets` still sends `session.permissionPreset`, so labels keep working.
    var currentPermissionValue: String {
        session?.permissionPreset ?? permissionCatalog?.defaultPreset ?? ""
    }

    var currentPermissionOption: PermissionPresetOption? {
        permissionCatalog?.options.first { $0.value == currentPermissionValue }
    }

    /// Same label dsh's composer shows: product label for built-ins, host custom name otherwise.
    func permissionLabel(for value: String?) -> String {
        guard let value, !value.isEmpty else { return L10n.t("未知") }
        let option = permissionCatalog?.options.first { $0.value == value }
        return PermissionPresetDisplay.label(value: value, hostName: option?.name)
    }

    var currentPermissionLabel: String { permissionLabel(for: currentPermissionValue) }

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


    /// Automatic sign-out (401 / revoked WS / unreachable session): keep the current Mac in
    /// history, including its token, so the pairing screen can offer a one-tap reconnect later.
    func signOut(message: String?, toPairing: Bool = true) {
        store.rememberActivePairing(hostId: hostInfo?.hostId, hostName: hostInfo?.name,
                                    deviceId: me?.deviceId, deviceName: me?.deviceName)
        store.clearActivePairing()
        savedPairings = store.pairingHistory
        finishSignOut(message: message, toPairing: toPairing)
    }

    /// Explicit "Unpair": forget this Mac's token and history record, but keep other saved Macs.
    func unpair() {
        store.removeActivePairingRecord()
        savedPairings = store.pairingHistory
        finishSignOut(message: L10n.t("已解除配对"), toPairing: true)
    }

    /// Leave the offline screen for the pairing page without deleting the saved pairing.
    /// The saved Mac stays at the top of the pairing page and can be reconnected with one tap.
    func showPairingKeepingSaved() {
        stream.stop()
        api.update(host: store.host, token: store.token)
        pairLinkEndpoints = []
        resetAllState()
        savedPairings = store.pairingHistory
        phase = .pairing
    }

    /// Reconnect to a Mac from saved history — no new pairing code required.
    func reconnectSaved(_ record: PairingRecord) async {
        guard !pairingBusy else { return }
        pairingBusy = true
        pairingError = nil
        store.activatePairingRecord(record)
        savedPairings = store.pairingHistory
        api.update(host: store.host, token: store.token)
        await boot()
        pairingBusy = false
    }

    private func finishSignOut(message: String?, toPairing: Bool) {
        stream.stop()
        api.update(host: "", token: nil)
        pairLinkEndpoints = []
        resetAllState()
        phase = toPairing ? .pairing : .launching
        if let message { toast(message, tone: .red) }
    }

    /// Clears every piece of per-account state on sign-out/unpair so no stale session, toast,
    /// in-flight flag or loading spinner can leak into the next pairing.
    private func resetAllState() {
        stopChannelMonitor()
        sessionsRefreshTask?.cancel()
        sessionsRefreshTask = nil
        toastTask?.cancel()
        toastTask = nil
        toast = nil
        scheduledNoticeTask?.cancel()
        scheduledNoticeTask = nil
        scheduledNotice = nil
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
        permissionCatalog = nil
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
        pendingQuestions = []
        questionsInFlight = []
        scheduleResults = []
        scheduleResultsTotal = 0
        scheduleResultsAvailable = true
        loadingScheduleResults = false
        scheduleResultsError = nil
        plugins = []
        pluginsAvailable = nil
        loadingPlugins = false
        pluginBusy = []
        pluginInstallBusy = false
        pluginsError = nil
        resolved = [:]
        knownApprovalAids = []
        diffMap = [:]
        diffsInfo = nil
        workspaceChanges = [:]
        streamingText = ""
        streamingReasoning = ""
        streamActive = false
        decisionsInFlight = []
        loadingEvents = false
        loadingOlder = false
        sending = false
        permissionBusy = false
        defaultsBusy = false
        lastFrameSeq = 0
        missedCursor = nil
        latencyMs = nil
        conn = .connecting
        offlineReason = nil
        activeHost = ""
        failoverInFlight = false
        pairingBusy = false
        pairingError = nil
        hostProbe = nil
        probing = false
        pairPrefill = nil
        searchQuery = ""
        loadingSessions = false
        listError = nil
        timelineError = nil
        settingsSubpage = nil
        route = nil
        routeStack = []
        photoPreview = nil
        mainTab = .chat
        scheduleSection = .tasks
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

    /// Open a local image in the full-screen viewer immediately (no intermediate file page).
    func openPhotoPreview(path: String, title: String? = nil) {
        guard let sid = sessionId else {
            toast(L10n.t("会话已关闭"), tone: .amber)
            return
        }
        photoPreview = PhotoPreviewRequest(sessionId: sid, path: path, title: title)
    }

    func closePhotoPreview() {
        photoPreview = nil
    }

    // MARK: - edge swipe navigation

    /// Left-edge swipe to the right: leave the deepest visible page first
    /// (route → groups drawer → sub-page → session), then go to the previous main tab.
    func swipeBack() {
        if route != nil { closeRoute(); return }
        if showGroups { showGroups = false; return }
        switch mainTab {
        case .chat:
            if sessionId != nil { closeSession() }
        case .schedules:
            if scheduleSection == .results { scheduleSection = .tasks; return }
            mainTab = .chat
        case .settings:
            if settingsSubpage != nil { settingsSubpage = nil; return }
            mainTab = .schedules
        }
    }

    /// Right-edge swipe to the left: next main tab (chat → schedules → settings).
    /// Overlays, the groups drawer and Settings sub-pages stay where they are.
    func swipeForward() {
        guard route == nil, !showGroups else { return }
        switch mainTab {
        case .chat: mainTab = .schedules
        case .schedules: mainTab = .settings
        case .settings: break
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

    // MARK: - error text

    func errorText(_ error: Error, action: String) -> String {
        guard let e = error as? APIError else { return error.localizedDescription }
        switch e.code {
        case "MODE_TOGGLE_FORBIDDEN": return L10n.t("桌面端未允许这台手机切换权限预设")
        case "MODE_UNSUPPORTED": return L10n.t("当前会话不支持切换权限预设")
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
