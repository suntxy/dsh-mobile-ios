import Foundation

// MARK: - Host / identity

struct HostInfo: Codable, Equatable {
    var name: String?
    var hostId: String?
    var dshVersion: String?
    var platform: String?
    var mock: Bool?

    var displayName: String { name ?? "dsh host" }
    var isMock: Bool { mock ?? false }
}

struct Permissions: Codable, Equatable {
    var allowInput: Bool?
    var allowApprove: Bool?
    var allowFiles: Bool?
    var readOnly: Bool?
    var allowTerminal: Bool?
    var followHost: Bool?
    var allowToggleAuto: Bool?
}

struct Features: Codable, Equatable {
    var stream: Bool?
    var approvals: Bool?
    var approvalMode: Bool?
    var modeToggle: Bool?
    var results: Bool?
    var files: Bool?
    var diffs: Bool?
    var export: Bool?
    var commands: Bool?
    var skills: Bool?
    var search: Bool?
    var rename: Bool?
    var archive: Bool?
    var workspaces: Bool?
    var models: Bool?
    var jobs: Bool?
    var terminals: Bool?
    var schedules: Bool?
    var uiProxy: Bool?
    var mobileWeb: Bool?
    var qr: Bool?

    var hasModeToggle: Bool { modeToggle ?? false }
}

struct Me: Codable, Equatable {
    var deviceId: String
    var deviceName: String?
    var name: String?
    var permissions: Permissions?
    var storedPermissions: Permissions?
    var readOnly: Bool?
    var followHost: Bool?
    var allowToggleAuto: Bool?
    var canToggleAuto: Bool?
    var pairedAt: Double?
    var lastSeenAt: Double?
    var host: HostInfo?
    var gatewayVersion: String?
    var apiVersion: Int?
    var features: Features?
    var featureList: [String]?
    /// Host + phone channel connectivity (LAN / Tailscale) reported by gateway 0.4.1+.
    var channels: ChannelsPayload?

    var displayName: String { deviceName ?? name ?? "iPhone" }
    var isReadOnly: Bool { readOnly ?? permissions?.readOnly ?? false }
    var followsHost: Bool { followHost ?? true }
    var canToggle: Bool { canToggleAuto ?? false }

    /// Raw permissions dictionary for dynamic display.
    var permissionRows: [(key: String, label: String, value: Bool)] {
        let p = permissions ?? Permissions()
        return [
            ("allowInput", L10n.t("发送指令 / 新建会话"), p.allowInput ?? false),
            ("allowApprove", L10n.t("审批工具调用"), p.allowApprove ?? false),
            ("allowFiles", L10n.t("查看结果文件"), p.allowFiles ?? false),
            ("allowTerminal", L10n.t("查看任务与终端"), p.allowTerminal ?? false),
            ("followHost", L10n.t("权限策略跟随桌面端"), p.followHost ?? true),
            ("allowToggleAuto", L10n.t("允许切换权限预设"), p.allowToggleAuto ?? false),
            ("readOnly", L10n.t("只读模式"), p.readOnly ?? false),
        ]
    }
}

struct HealthResponse: Codable, Equatable {
    var ok: Bool?
    var name: String?
    var gatewayVersion: String?
    var apiVersion: Int?
    var uptimeSec: Int?
    var host: HostInfo?
    var features: Features?
    var featureList: [String]?
}

/// One ordered connection candidate returned by the gateway: LAN direct, Tailscale sub-path,
/// or loopback (simulator / local debugging).
struct EndpointCandidate: Codable, Equatable, Hashable {
    var kind: String?
    var origin: String
    var priority: Int?
    var label: String?
    var plaintext: Bool?
    var simulatorOnly: Bool?
}

struct PairResult: Codable, Equatable {
    var deviceId: String
    var deviceName: String?
    var token: String
    var me: Me?
    var host: HostInfo?
    var apiVersion: Int?
    var gatewayVersion: String?
    var endpoints: [EndpointCandidate]?
    var primaryOrigin: String?
    var lanOrigin: String?
    var publicOrigin: String?
}

struct DeviceInfo: Codable, Identifiable, Equatable {
    var deviceId: String
    var name: String?
    var createdAt: Double?
    var lastSeenAt: Double?
    var online: Bool?
    var connections: Int?
    var channel: String?
    var permissions: Permissions?
    var effectivePermissions: Permissions?
    var selfFlag: Bool?

    var id: String { deviceId }
    var displayName: String { name ?? L10n.t("设备") }
    var isSelf: Bool { selfFlag ?? false }

    enum CodingKeys: String, CodingKey {
        case deviceId, name, createdAt, lastSeenAt, online, connections, channel, permissions, effectivePermissions
        case selfFlag = "self"
    }
}

struct DevicesResponse: Codable, Equatable {
    var devices: [DeviceInfo]
    var selfDeviceId: String?
}

// MARK: - Sessions

struct SessionModel: Codable, Equatable {
    var provider: String
    var model: String
    var reasoningEffort: String?

    var shortName: String { model }
    var label: String { model }
}

struct Session: Codable, Identifiable, Equatable {
    var sessionId: String
    var title: String
    var updatedAt: Double
    var createdAt: Double?
    var running: Bool?
    var blank: Bool?
    var cwd: String?
    var workspaceId: String?
    var parentSessionId: String?
    var origin: String?
    var permissionPreset: String?
    var hostApprovalPolicy: String?
    var approvalPolicy: String?
    var policySource: String?
    var pendingApprovalCount: Int?
    var pendingQuestionCount: Int?
    var canToggleAuto: Bool?
    var model: SessionModel?
    var archived: Bool?
    /// Registry-global pin set on the dsh host; pinned sessions lead the recent list
    /// and their workspace group (most recently pinned first on the host).
    var pinned: Bool?
    var lastMessagePreview: String?
    var snippet: String?

    var id: String { sessionId }
    var isRunning: Bool { running ?? false }
    var isArchived: Bool { archived ?? false }
    var isPinned: Bool { pinned ?? false }
    var policyIsAuto: Bool { approvalPolicy == "auto" }
    var canToggle: Bool { canToggleAuto ?? false }
    var pendingCount: Int { (pendingApprovalCount ?? 0) + (pendingQuestionCount ?? 0) }
    /// True when the only thing standing between the run and progress is a human answer
    /// (ask_user_question / plan review), so UI can say "等待回答" instead of generic 待确认.
    var pendingQuestionOnly: Bool { (pendingQuestionCount ?? 0) > 0 && (pendingApprovalCount ?? 0) == 0 }
    var hostAuto: Bool { hostApprovalPolicy == "auto" }

    /// Whether the tool card should claim "auto-allowed, no prompt".
    var effectiveAuto: Bool { policyIsAuto }
}

struct SessionDetail: Codable, Equatable {
    var session: Session
    var pendingApprovals: [Approval]?
    var pendingQuestions: [PendingQuestion]?
}

struct EventsPage: Codable, Equatable {
    var sessionId: String?
    var events: [SessionEvent]
    var hasMore: Bool?
    var nextBeforeSeq: Int?
    var cursor: Int?
    var total: Int?
}

struct SessionEvent: Codable, Identifiable, Equatable {
    var seq: Int
    var type: String
    var time: Double?
    var data: JSONValue?

    var id: Int { seq }
}

struct CreateSessionResponse: Codable, Equatable {
    var session: Session
    var created: Bool?
    var accepted: Bool?
}

struct InputResponse: Codable, Equatable {
    var accepted: Bool?
    var session: Session?
}

struct ModeResponse: Codable, Equatable {
    var ok: Bool?
    var policy: String?
    var policySource: String?
    var session: Session?
}

struct DecideResponse: Codable, Equatable {
    var aid: String?
    var sessionId: String?
    var decision: String?
    var outcome: String?
    var by: String?
    var alreadyDecided: Bool?
    var session: Session?
}

struct RenameResponse: Codable, Equatable {
    var session: Session?
}

struct SimpleOkResponse: Codable, Equatable {
    var ok: Bool?
    var archived: Bool?
    var pinned: Bool?
    var accepted: Bool?
    var revoked: Int?
}

// MARK: - Approvals

struct Approval: Codable, Identifiable, Equatable {
    var aid: String
    var sessionId: String
    var tool: String
    var callId: String?
    var command: String?
    var risk: String?
    var reason: String?
    var policy: String?
    var createdAt: Double?
    var expiresAt: Double?

    var id: String { aid }
}

struct ResolvedApproval: Equatable {
    var aid: String
    var sessionId: String?
    var callId: String?
    var tool: String?
    var decision: String
    var outcome: String?
    var by: String?
    var alreadyDecided: Bool = false
    var at: Double = 0

    var label: String {
        switch decision {
        case "allow": return L10n.t("已允许一次")
        case "deny": return L10n.t("已拒绝")
        case "allow_session": return L10n.t("本次会话允许")
        case "cancelled": return L10n.t("已取消")
        case "delegated": return L10n.t("已交由桌面端处理")
        default: return decision
        }
    }
    var isDeny: Bool { decision == "deny" || decision == "cancelled" }
}

// MARK: - Workspaces / models / commands

struct Workspace: Codable, Identifiable, Equatable {
    var workspaceId: String
    var path: String
    var title: String?
    var updatedAt: Double?
    /// dsh's authoritative membership ledger (gateway 0.4.8+). `nil` only means
    /// the gateway predates the ledger field; membership is never inferred from cwd.
    var sessionIds: [String]?

    var id: String { workspaceId }
    var displayTitle: String { title ?? (path as NSString).lastPathComponent }
}

struct WorkspacesResponse: Codable, Equatable {
    var workspaces: [Workspace]?
    var recent: [Workspace]?
}

struct ModelReasoningEffort: Codable, Equatable, Identifiable {
    var id: String
    var name: String?
    var description: String?
}

/// Reasoning capability advertised by the host catalog. The real dsh host sends an object
/// `{ efforts: [...], defaultEffort: "high" }`; older fixtures used a plain boolean.
struct ModelReasoning: Codable, Equatable {
    var efforts: [ModelReasoningEffort]?
    var defaultEffort: String?
}

/// Host catalog badge (`{ text: "1214", tone: "info" }`); older fixtures used a plain string.
struct ModelBadge: Codable, Equatable {
    var text: String?
    var tone: String?
}

struct ModelInfo: Codable, Identifiable, Equatable {
    var id: String
    var name: String?
    var description: String?
    var reasoning: ModelReasoning?
    var badge: ModelBadge?

    enum CodingKeys: String, CodingKey {
        case id, name, description, reasoning, badge
    }

    init(id: String, name: String? = nil, description: String? = nil, reasoning: ModelReasoning? = nil, badge: ModelBadge? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.reasoning = reasoning
        self.badge = badge
    }

    /// Tolerant decoding: a single mismatched field used to fail the whole `/models`
    /// response and leave the model picker empty on real hosts.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? nil
        if let obj = (try? c.decodeIfPresent(ModelReasoning.self, forKey: .reasoning)) ?? nil {
            reasoning = obj
        } else if let flag = (try? c.decodeIfPresent(Bool.self, forKey: .reasoning)) ?? nil {
            reasoning = flag ? ModelReasoning(efforts: nil, defaultEffort: nil) : nil
        } else {
            reasoning = nil
        }
        if let obj = (try? c.decodeIfPresent(ModelBadge.self, forKey: .badge)) ?? nil {
            badge = obj
        } else if let text = (try? c.decodeIfPresent(String.self, forKey: .badge)) ?? nil {
            badge = ModelBadge(text: text, tone: nil)
        } else {
            badge = nil
        }
    }

    var displayName: String {
        if let n = name, !n.isEmpty { return n }
        return id
    }

    var badgeText: String? {
        if let t = badge?.text, !t.isEmpty { return t }
        return nil
    }
}

struct ModelGroup: Codable, Identifiable, Equatable {
    var id: String
    var name: String?
    var models: [ModelInfo]?
}

struct ModelCatalog: Codable, Equatable {
    var groups: [ModelGroup]?
    var `default`: SessionModel?
}

struct CommandItem: Codable, Identifiable, Equatable {
    var name: String
    var description: String?
    var argHint: String?
    var source: String?

    var id: String { name }
    var display: String { "/" + name }
    var usage: String { argHint.map { $0.isEmpty ? "/\(name)" : "/\(name) \($0)" } ?? "/\(name)" }
}

struct SkillItem: Codable, Identifiable, Equatable {
    var name: String
    var description: String?

    var id: String { name }
}

struct CommandsResponse: Codable, Equatable {
    var commands: [CommandItem]?
    var skills: [SkillItem]?
    var sessionId: String?
}

struct ConnectorInfo: Codable, Identifiable, Equatable {
    var id: String
    var name: String?
    var status: String?
}

struct Overview: Codable, Equatable {
    var hostName: String?
    var dshVersion: String?
    var gatewayVersion: String?
    var apiVersion: Int?
    var pluginsCount: Int?
    var connectors: [ConnectorInfo]?
    var model: SessionModel?
    var featureList: [String]?
}

// MARK: - Results / files

struct ResultSummary: Codable, Identifiable, Equatable {
    var rid: String
    var kind: String?
    var title: String?
    var tool: String?
    var path: String?
    var mime: String?
    var size: Int?
    var exitCode: Int?
    var durationMs: Int?
    var isError: Bool?
    var createdSeq: Int?
    var time: Double?

    var id: String { rid }
    var displayTitle: String { title ?? tool ?? rid }
}

struct ResultsResponse: Codable, Equatable {
    var results: [ResultSummary]
}

struct ArtifactsResponse: Codable, Equatable {
    var artifacts: [ResultSummary]
}

struct TextLine: Codable, Identifiable, Equatable {
    var n: Int
    var text: String
    var id: Int { n }
}

struct TextPage: Codable, Equatable {
    var lines: [TextLine]
    var offset: Int
    var nextOffset: Int
    var totalLines: Int
    var eof: Bool
    var totalBytes: Int?
}

struct ResultContent: Codable, Equatable {
    var rid: String
    var kind: String?
    var title: String?
    var tool: String?
    var command: String?
    var mime: String?
    var exitCode: Int?
    var durationMs: Int?
    var isError: Bool?
    var createdSeq: Int?
    var size: Int?
    var page: TextPage
}

struct FileNode: Codable, Identifiable, Equatable {
    var name: String
    var path: String
    var type: String
    var size: Int?
    var mime: String?
    var symlink: Bool?
    var blocked: Bool?

    var id: String { path }
    var isDir: Bool { type == "dir" }
}

struct FileTree: Codable, Equatable {
    var path: String
    var name: String
    var entries: [FileNode]
    var truncated: Bool?
}

struct FileContent: Codable, Equatable {
    var path: String
    var name: String
    var mime: String
    var kind: String
    var size: Int
    var mtimeMs: Double?
    var etag: String?
    var binary: Bool
    var page: TextPage
}

struct RawFileInfo: Codable, Equatable {
    var path: String
    var name: String
    var size: Int
    var mime: String?
    var isImage: Bool?
    var mtimeMs: Double?
    var etag: String?
}

struct FileStatResponse: Codable, Equatable {
    var file: RawFileInfo
}

struct DiffFileItem: Codable, Identifiable, Equatable {
    var path: String
    var status: String
    var additions: Int
    var deletions: Int

    var id: String { path }
    var statusLetter: String {
        switch status {
        case "added": return "A"
        case "deleted": return "D"
        case "renamed": return "R"
        case "modified": return "M"
        default: return "?"
        }
    }
}

struct DiffsResponse: Codable, Equatable {
    var git: Bool
    var root: String?
    var files: [DiffFileItem]
    var patch: String
    var truncated: Bool?
}

struct FileDiff: Codable, Equatable {
    var path: String
    var status: String?
    var patch: String
    var git: Bool?
    var truncated: Bool?
    var additions: Int?
    var deletions: Int?
}

// MARK: - Schedules (dsh-schedule)

struct ScheduleTarget: Codable, Equatable {
    var kind: String?
    var sessionId: String?
    var create: JSONValue?
}

/// One entry from `GET /schedules` (dsh-schedule `ScheduleCatalogEntry`).
struct ScheduleEntry: Codable, Identifiable, Equatable {
    var id: String
    var kind: String?
    var title: String?
    var prompt: String?
    var scheduledAt: String?
    var status: String?
    var target: ScheduleTarget?
    var involvedSessionIds: [String]?
    var createdAt: String?
    var updatedAt: String?
    var executionActive: Bool?
    // Rule-specific fields from the stored schedule record.
    var time: String?
    var timeZone: String?
    var weekdays: [Int]?
    var expression: String?
    var everySeconds: Int?
    var afterSeconds: Int?

    var displayTitle: String {
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? L10n.t("未命名任务") : t
    }
    var isActive: Bool { (status ?? "active") == "active" }
    var isPaused: Bool { status == "paused" }
    var isEnded: Bool { status == "ended" }

    var statusLabel: String {
        switch status {
        case "active": return L10n.t("启用中")
        case "paused": return L10n.t("已暂停")
        case "ended": return L10n.t("已结束")
        default: return status ?? "—"
        }
    }
    var statusTone: Tone {
        switch status {
        case "active": return .green
        case "paused": return .amber
        default: return .neutral
        }
    }
    var kindLabel: String {
        switch kind {
        case "after": return L10n.t("延时一次")
        case "at": return L10n.t("定时一次")
        case "every": return L10n.t("固定间隔")
        case "daily": return L10n.t("每天")
        case "weekly": return L10n.t("每周")
        case "cron": return L10n.t("Cron")
        case "rrule": return L10n.t("重复规则")
        default: return kind ?? L10n.t("计划")
        }
    }
    var scheduleRuleText: String {
        switch kind {
        case "every":
            if let s = everySeconds {
                if s >= 3600 && s % 3600 == 0 { return L10n.f("每 %@ 小时", "\(s / 3600)") }
                if s >= 60 { return L10n.f("每 %@ 分钟", "\(max(1, s / 60))") }
                return L10n.f("每 %@ 秒", "\(s)")
            }
        case "daily":
            if let t = time { return L10n.f("每天 %@", "\(String(t.prefix(5)))") }
        case "weekly":
            if let t = time {
                let days = (weekdays ?? []).map { w -> String in
                    let names = [L10n.t("周一"), L10n.t("周二"), L10n.t("周三"), L10n.t("周四"), L10n.t("周五"), L10n.t("周六"), L10n.t("周日")]
                    return (w >= 1 && w <= 7) ? names[w - 1] : "\(w)"
                }.joined(separator: "、")
                return days.isEmpty ? L10n.f("每周 %@", "\(String(t.prefix(5)))") : L10n.f("%@ %@", "\(days)", "\(String(t.prefix(5)))")
            }
        case "cron":
            if let e = expression, !e.isEmpty { return "cron \(e)" }
        case "after":
            if let s = afterSeconds, s >= 60 { return L10n.f("%@ 分钟后一次", "\(s / 60)") }
            if let s = afterSeconds { return L10n.f("%@ 秒后一次", "\(s)") }
        case "at":
            return L10n.t("指定时间一次")
        default:
            break
        }
        return kindLabel
    }
    var targetLabel: String {
        guard let target else { return L10n.t("新会话") }
        switch target.kind {
        case "session":
            if let sid = target.sessionId, !sid.isEmpty { return L10n.t("指定会话") + " · " + String(sid.prefix(10)) }
            return L10n.t("指定会话")
        case "new_once": return L10n.t("首次新建会话")
        default: return L10n.t("每次新建会话")
        }
    }
}

struct ScheduleListResponse: Codable, Equatable {
    var items: [ScheduleEntry]
    var shown: Int?
    var total: Int?
    var available: Bool?
}

struct ScheduleActionResponse: Codable, Equatable {
    var ok: Bool?
    var schedule: ScheduleEntry?
}

struct SessionModelResponse: Codable, Equatable {
    var selected: SessionModel?
    var session: Session?
}

/// Response of the whitelisted host-default writes (`POST /settings/default-*`).
struct DefaultPermissionResponse: Codable, Equatable {
    var ok: Bool?
    var defaultPreset: String?
}

struct DefaultModelResponse: Codable, Equatable {
    var ok: Bool?
    var model: SessionModel?
}

// MARK: - Error envelope

struct ErrorEnvelope: Codable {
    struct Inner: Codable {
        var code: String?
        var message: String?
        var details: JSONValue?
    }
    var error: Inner?
}

struct EmptyResponse: Codable {}
