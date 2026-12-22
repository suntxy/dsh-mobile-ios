import Foundation

// MARK: - Timeline view models

struct FileChip: Identifiable, Equatable {
    var path: String
    var title: String
    var additions: Int?
    var deletions: Int?
    var isImage: Bool

    var id: String { path }

    var badge: String? {
        guard let additions else { return nil }
        let del = deletions ?? 0
        if additions == 0 && del == 0 { return nil }
        if del > 0 { return "+\(additions) −\(del)" }
        return "+\(additions)"
    }
}

struct ToolItem: Identifiable, Equatable {
    enum Status: Equatable { case waitingApproval, running, done, failed, denied, cancelled }

    var id: String
    var seq: Int
    var callId: String?
    var name: String
    var command: String?
    var resultText: String?
    var resultId: String?
    var isError: Bool = false
    var exitCode: Int?
    var durationMs: Int?
    var files: [String] = []
    var truncated: Bool = false
    var approval: Approval?
    var resolved: ResolvedApproval?
    var autoAllowed: Bool = false

    var status: Status {
        if approval != nil { return .waitingApproval }
        if let r = resolved {
            if r.decision == "deny" { return .denied }
            if r.decision == "cancelled" || r.decision == "delegated" {
                if resultText == nil && resultId == nil { return .cancelled }
            }
        }
        if resultText == nil && resultId == nil { return .running }
        if isError || (exitCode ?? 0) != 0 { return .failed }
        return .done
    }

    /// True when the tool ran without any prompt because the session is in auto mode.
    var showAutoBadge: Bool {
        guard autoAllowed, approval == nil else { return false }
        if let r = resolved { return r.decision == "allow_session" }
        return true
    }

    var hasResult: Bool { resultId != nil || resultText != nil }

    var iconName: String {
        let n = name.lowercased()
        if n.contains("bash") || n.contains("shell") || n.contains("terminal") || n.contains("exec") { return "terminal" }
        if n.contains("write") || n.contains("edit") || n.contains("patch") { return "square.and.pencil" }
        if n.contains("read") || n.contains("file") { return "doc.text" }
        if n.contains("grep") || n.contains("search") || n.contains("find") { return "magnifyingglass" }
        if n.contains("web") || n.contains("fetch") || n.contains("http") { return "globe" }
        return "wrench.and.screwdriver"
    }
}

/// One compact entry inside a collapsed "key steps" group. Thinking, intermediate
/// assistant notes and completed tool calls are hidden behind these rows and only
/// their detail is shown after tapping the step.
enum TimelineStep: Identifiable, Equatable {
    case thinking(id: String, text: String, streaming: Bool)
    case tool(ToolItem)
    case note(id: String, text: String)

    var id: String {
        switch self {
        case .thinking(let id, _, _): return "step.thinking.\(id)"
        case .tool(let t): return "step.tool.\(t.id)"
        case .note(let id, _): return "step.note.\(id)"
        }
    }

    var isLive: Bool {
        switch self {
        case .thinking(_, _, let streaming): return streaming
        case .tool(let t): return t.status == .running || t.status == .waitingApproval
        case .note: return false
        }
    }

    var isFailed: Bool {
        switch self {
        case .tool(let t):
            switch t.status {
            case .failed, .denied: return true
            default: return false
            }
        default: return false
        }
    }
}

enum TimelineItem: Identifiable, Equatable {
    case user(id: String, text: String)
    case assistant(id: String, text: String, streaming: Bool)
    case thinking(id: String, text: String, streaming: Bool)
    case tool(ToolItem)
    case approval(Approval)
    case divider(id: String, text: String, tone: Tone)
    case files(id: String, chips: [FileChip])
    /// Completed-turn deliverables: the files this turn changed, with the host's line counts.
    case turnChanges(id: String, seq: Int, summary: WorkspaceChangesSummary)
    /// Collapsed group of intermediate process steps between user input and the final answer.
    case steps(id: String, steps: [TimelineStep])

    var id: String {
        switch self {
        case .user(let id, _): return "u-\(id)"
        case .assistant(let id, _, _): return "a-\(id)"
        case .thinking(let id, _, _): return "t-\(id)"
        case .tool(let item): return "tool-\(item.id)"
        case .approval(let a): return "approval-\(a.aid)"
        case .divider(let id, _, _): return "d-\(id)"
        case .files(let id, _): return "f-\(id)"
        case .turnChanges(let id, _, _): return "changes-\(id)"
        case .steps(let id, _): return "steps-\(id)"
        }
    }
}

enum SessionPhase: Equatable {
    case idle
    case running
    case waitingApproval
    case done
}

// MARK: - Builder

enum TimelineBuilder {
    static func build(events: [SessionEvent],
                      pending: [Approval],
                      resolved: [String: ResolvedApproval],
                      policy: String,
                      streamingText: String,
                      streamingReasoning: String,
                      streamActive: Bool,
                      diffMap: [String: DiffFileItem],
                      changes: [Int: WorkspaceChangesSummary] = [:]) -> [TimelineItem] {
        var items: [TimelineItem] = []
        var toolIndexByCallId: [String: Int] = [:]
        var usedAids = Set<String>()

        // Pending approvals indexed by callId; orphan ones are appended at the end.
        var pendingByCallId: [String: Approval] = [:]
        var pendingOrphans: [Approval] = []
        for a in pending {
            if let cid = a.callId, !cid.isEmpty { pendingByCallId[cid] = a }
            else { pendingOrphans.append(a) }
        }
        // Resolved decisions indexed by callId (latest wins).
        var resolvedByCallId: [String: ResolvedApproval] = [:]
        for (_, r) in resolved {
            if let cid = r.callId, !cid.isEmpty, let old = resolvedByCallId[cid] {
                if r.at >= old.at { resolvedByCallId[cid] = r }
            } else if let cid = r.callId, !cid.isEmpty {
                resolvedByCallId[cid] = r
            }
        }

        var fileOrder: [String] = []
        var filesByPath: [String: FileChip] = [:]
        // Used to keep a turn's deliverables before its "本轮完成" divider even when dsh's
        // fallback recorder appends workspace/changes right after turn/end.
        var lastTurnEndDividerIndex: Int?
        var lastTurnEndTurn: Int?

        for ev in events {
            let d = ev.data
            switch ev.type {
            case "user/message":
                if let text = visibleUserMessageText(d) {
                    items.append(.user(id: "\(ev.seq)", text: text))
                }

            case "assistant/message":
                let blocks = d?["message"]?["content"]?.array ?? []
                let reasoning = blocks.filter { $0["type"]?.string == "reasoning" }
                    .compactMap { $0["text"]?.string }.joined(separator: "\n\n")
                let text = blocks.filter { $0["type"]?.string == "text" }
                    .compactMap { $0["text"]?.string }.joined(separator: "\n\n")
                if !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    items.append(.thinking(id: "\(ev.seq)-r", text: reasoning, streaming: false))
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    items.append(.assistant(id: "\(ev.seq)", text: text, streaming: false))
                }

            case "tool/call":
                let callId = d?["callId"]?.string ?? d?["id"]?.string
                let name = d?["name"]?.string ?? "tool"
                let command = d?["command"]?.string ?? commandFromArguments(d?["arguments"]?.string)
                let key = callId ?? "seq\(ev.seq)"
                var item = ToolItem(id: key, seq: ev.seq, callId: callId, name: name, command: command)
                if let cid = callId {
                    if let a = pendingByCallId[cid] {
                        item.approval = a
                        usedAids.insert(a.aid)
                    } else if let r = resolvedByCallId[cid] {
                        item.resolved = r
                    }
                    if policy == "auto" {
                        item.autoAllowed = true
                    }
                    toolIndexByCallId[cid] = items.count
                } else if policy == "auto" {
                    item.autoAllowed = true
                }
                items.append(.tool(item))

            case "tool/result":
                let msg = d?["message"]
                let callId = msg?["toolCallId"]?.string
                let isError = (msg?["isError"]?.bool ?? false) || (d?["error"] != nil && !(d?["error"]?.isNull ?? true))
                let text = textOf(msg?["content"]) ?? (d?["error"]?["reason"]?.string ?? "")
                let meta = d?["meta"]
                let exitCode = meta?["exitCode"]?.int
                let durationMs = meta?["durationMs"]?.int
                let files = meta?["files"]?.array?.compactMap { $0.string } ?? []
                let rid = d?["resultId"]?.string ?? "r_\(ev.seq)"
                let truncated = d?["wsTruncated"]?.bool ?? false
                if let cid = callId, let idx = toolIndexByCallId[cid], case .tool(var t) = items[idx] {
                    t.resultText = text
                    t.resultId = rid
                    t.isError = isError
                    t.exitCode = exitCode
                    t.durationMs = durationMs
                    t.files = files
                    t.truncated = truncated
                    items[idx] = .tool(t)
                } else {
                    // Orphan tool result (no matching call event in this window).
                    var t = ToolItem(id: "orphan-\(ev.seq)", seq: ev.seq, callId: callId, name: d?["tool"]?.string ?? "tool", command: nil)
                    t.resultText = text
                    t.resultId = rid
                    t.isError = isError
                    t.exitCode = exitCode
                    t.durationMs = durationMs
                    t.files = files
                    t.truncated = truncated
                    items.append(.tool(t))
                }
                for f in files where filesByPath[f] == nil {
                    let diff = diffMap[f]
                    filesByPath[f] = FileChip(path: f, title: PathUtil.baseName(f), additions: diff?.additions, deletions: diff?.deletions, isImage: PathUtil.isImage(f))
                    fileOrder.append(f)
                }

            case "workspace/changes":
                // The event only names its turn; the host-side summary is fetched separately
                // and keyed by the announcing event's seq. Missing summary -> no card.
                if let summary = changes[ev.seq] {
                    let card = TimelineItem.turnChanges(id: "\(ev.seq)", seq: ev.seq, summary: summary)
                    if let divider = lastTurnEndDividerIndex, lastTurnEndTurn == summary.turn,
                       divider == items.count - 1 {
                        items.insert(card, at: divider)
                        lastTurnEndDividerIndex = divider + 1
                    } else {
                        items.append(card)
                    }
                }

            case "turn/end":
                let kind = d?["reason"]?["kind"]?.string ?? "completed"
                let turn = d?["turn"]?.int
                let label: String
                let tone: Tone
                switch kind {
                case "completed": label = turn.map { L10n.f("第 %@ 轮完成", "\($0)") } ?? L10n.t("本轮完成"); tone = .neutral
                case "cancelled": label = L10n.t("已停止"); tone = .amber
                case "error": label = L10n.t("出错结束") + ((d?["reason"]?["message"]?.string).map { "：\($0)" } ?? ""); tone = .red
                default: label = L10n.t("本轮结束"); tone = .neutral
                }
                items.append(.divider(id: "\(ev.seq)", text: label, tone: tone))
                lastTurnEndDividerIndex = items.count - 1
                lastTurnEndTurn = turn

            default:
                break
            }
        }

        // Live streaming tail.
        let trimmedReasoning = streamingReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedText = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedReasoning.isEmpty {
            items.append(.thinking(id: "live-r", text: streamingReasoning, streaming: streamActive || trimmedText.isEmpty))
        }
        if !trimmedText.isEmpty || streamActive {
            items.append(.assistant(id: "live", text: streamingText, streaming: true))
        }

        // Approvals that do not map to a rendered tool card (e.g. history window trimmed).
        for a in pendingOrphans {
            items.append(.approval(a))
        }
        for (_, a) in pendingByCallId where !usedAids.contains(a.aid) {
            // Also render approval whose tool/call event is outside the loaded window.
            if !pendingOrphans.contains(where: { $0.aid == a.aid }) {
                items.append(.approval(a))
            }
        }

        // Result file chips card.
        if !fileOrder.isEmpty {
            let chips = fileOrder.compactMap { filesByPath[$0] }
            items.append(.files(id: "files-\(fileOrder.count)-\(fileOrder.last ?? "")", chips: chips))
        }
        return collapseSteps(items)
    }

    // MARK: - key steps folding

    /// Mirror dsh's Workspace/chat process grouping: consecutive process content (thinking +
    /// tool calls) becomes one collapsible group, and an assistant reply ends that group.
    /// A turn with stage replies therefore shows several separate key-step groups; the final
    /// answer stays in the main flow while stage replies remain as collapsed notes inside
    /// their preceding group (the app's existing "only the final answer" presentation).
    /// Tools waiting for approval always stay visible so the inline approval card is
    /// immediately actionable.
    private static func collapseSteps(_ flat: [TimelineItem]) -> [TimelineItem] {
        var out: [TimelineItem] = []
        var pending: [TimelineStep] = []
        var groupStartId: String?

        func flush() {
            guard !pending.isEmpty else { return }
            let key = groupStartId ?? pending.first?.id ?? "steps"
            out.append(.steps(id: key, steps: pending))
            pending.removeAll()
            groupStartId = nil
        }
        func appendStep(_ step: TimelineStep) {
            if pending.isEmpty { groupStartId = "g-\(step.id)" }
            pending.append(step)
        }
        func isFinalAssistant(at index: Int) -> Bool {
            var j = index + 1
            while j < flat.count {
                switch flat[j] {
                case .user, .divider:
                    return true
                case .assistant:
                    return false
                default:
                    j += 1
                }
            }
            return true
        }

        for (idx, item) in flat.enumerated() {
            switch item {
            case .thinking(let id, let text, let streaming):
                appendStep(.thinking(id: id, text: text, streaming: streaming))
            case .tool(let t):
                if t.approval != nil || t.status == .waitingApproval {
                    flush()
                    out.append(item)
                } else {
                    appendStep(.tool(t))
                }
            case .assistant(let id, let text, let streaming):
                if isFinalAssistant(at: idx) {
                    flush()
                    out.append(item)
                } else {
                    // The reply is a group boundary in dsh: the note closes this group and
                    // following process content starts a new key-step group.
                    appendStep(.note(id: id, text: text))
                    flush()
                }
            case .user, .divider, .approval, .files, .steps, .turnChanges:
                flush()
                out.append(item)
            }
        }
        flush()
        return out
    }

    // MARK: - user message visibility

    /// `source.kind` values produced by a person talking to the agent. Everything else stored as
    /// `user/message` is harness-injected context (time/runtime context, skill catalog, PTC resets,
    /// model switches, background job/subagent notices, goal rounds…) and stays out of the window.
    private static let userMessageSourceKinds: Set<String> = ["user", "user-rpc", "user-question-reply"]

    private static let systemReminderRegex = try? NSRegularExpression(
        pattern: "<system-reminder\\b[^>]*>[\\s\\S]*?</system-reminder>",
        options: [.caseInsensitive]
    )

    static func stripSystemReminders(_ text: String) -> String {
        guard text.contains("system-reminder"), let regex = systemReminderRegex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let stripped = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Text to render as a user bubble for a `user/message` event, or nil for host-injected
    /// context / empty messages. Messages without a source kind are treated as user input.
    static func visibleUserMessageText(_ data: JSONValue?) -> String? {
        if let kind = data?["source"]?["kind"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !kind.isEmpty, !userMessageSourceKinds.contains(kind) {
            return nil
        }
        guard let raw = textOf(data?["content"]) else { return nil }
        let text = stripSystemReminders(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Whether an event can appear in the session timeline at all (used when ingesting pages so
    /// injected context never leaks into `events`, status or bubble counts).
    static func isRenderableEvent(_ ev: SessionEvent) -> Bool {
        if ev.type == "user/message" { return visibleUserMessageText(ev.data) != nil }
        return true
    }

    // MARK: - text helpers

    static func textOf(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        if let s = value.string { return s }
        if let arr = value.array {
            let parts: [String] = arr.compactMap { block in
                if let s = block.string { return s }
                if let text = block["text"]?.string { return text }
                return nil
            }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
        return nil
    }

    static func commandFromArguments(_ raw: String?) -> String? {
        guard let raw, let v = JSONValue.from(raw), let obj = v.object else { return nil }
        for key in ["command", "cmd", "script", "file_path", "path", "pattern", "query", "url"] {
            if let s = obj[key]?.string, !s.isEmpty { return String(s.prefix(300)) }
            if let arr = obj[key]?.array {
                let joined = arr.compactMap { $0.string }.joined(separator: " ")
                if !joined.isEmpty { return String(joined.prefix(300)) }
            }
        }
        return nil
    }
}
