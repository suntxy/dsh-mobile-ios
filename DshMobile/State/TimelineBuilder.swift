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

/// One provider-routed model request retry attempt (`llm/retry` + `llm/retry-started`).
struct ModelRetryStep: Identifiable, Equatable {
    var retryId: String
    var seq: Int
    var at: Double?
    var turn: Int?
    var retry: Int
    var maxRetries: Int?
    var mode: String?
    var delayMs: Int?
    var failureMessage: String?
    var failureCode: String?
    var started: Bool = false
    var cancelled: Bool = false

    var id: String { "\(retryId)-\(retry)" }

    /// `always` retry policies have no finite maximum.
    var maximumLabel: String {
        guard mode != "always", let maxRetries else { return "∞" }
        return "\(maxRetries)"
    }
}

/// Lifecycle of one compact process segment shown above a turn's final answer.
enum ProcessPhase: String, Equatable {
    case running, completed, cancelled, error
}

/// All intermediate process content for a turn (or a split segment before pending approval /
/// interleaved input), presented as dsh's compact status + timing + at most three key steps.
struct ProcessRun: Equatable {
    var steps: [TimelineStep]
    var startedAt: Double?
    var endedAt: Double?
    var phase: ProcessPhase
    var turn: Int?

    var isLive: Bool { phase == .running }

    /// Elapsed wall time in milliseconds. Running segments tick against `now`; ended segments
    /// use the turn/process end timestamp.
    func elapsedMs(now: Double? = nil) -> Double? {
        guard let startedAt else { return nil }
        if let endedAt { return max(0, endedAt - startedAt) }
        guard let now else { return nil }
        return max(0, now - startedAt)
    }
}

/// One compact entry inside a collapsed "key steps" group. Thinking, intermediate
/// assistant notes and completed tool calls are hidden behind these rows and only
/// their detail is shown after tapping the step.
enum TimelineStep: Identifiable, Equatable {
    case thinking(id: String, text: String, streaming: Bool)
    case tool(ToolItem)
    case note(id: String, text: String)
    case retry(ModelRetryStep)

    var id: String {
        switch self {
        case .thinking(let id, _, _): return "step.thinking.\(id)"
        case .tool(let t): return "step.tool.\(t.id)"
        case .note(let id, _): return "step.note.\(id)"
        case .retry(let r): return "step.retry.\(r.id)"
        }
    }

    var isLive: Bool {
        switch self {
        case .thinking(_, _, let streaming): return streaming
        case .tool(let t): return t.status == .running || t.status == .waitingApproval
        case .retry: return false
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
    case retry(ModelRetryStep)
    case approval(Approval)
    case divider(id: String, text: String, tone: Tone)
    case files(id: String, chips: [FileChip])
    /// Completed-turn deliverables: the files this turn changed, with the host's line counts.
    case turnChanges(id: String, seq: Int, summary: WorkspaceChangesSummary)
    /// Compact process status/timing + up to three key steps between user input and the final answer.
    case process(id: String, run: ProcessRun)

    var id: String {
        switch self {
        case .user(let id, _): return "u-\(id)"
        case .assistant(let id, _, _): return "a-\(id)"
        case .thinking(let id, _, _): return "t-\(id)"
        case .tool(let item): return "tool-\(item.id)"
        case .retry(let r): return "retry-\(r.id)"
        case .approval(let a): return "approval-\(a.aid)"
        case .divider(let id, _, _): return "d-\(id)"
        case .files(let id, _): return "f-\(id)"
        case .turnChanges(let id, _, _): return "changes-\(id)"
        case .process(let id, _): return "process-\(id)"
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

/// Event clock/turn index accumulated while building, used to put dsh-style elapsed
/// time on each compact process strip without teaching every view about raw events.
private struct BuildTiming {
    var eventTime: [Int: Double] = [:]
    var eventTurn: [Int: Int] = [:]
    var turnStart: [Int: Double] = [:]
    var turnEnd: [Int: Double] = [:]
    var turnPhase: [Int: ProcessPhase] = [:]
    var lastEventTime: Double?
    var lastUserTime: Double?
    var currentTurn: Int?
}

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
        var retryIndexByKey: [String: Int] = [:]
        var timing = BuildTiming()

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
            if let time = ev.time {
                timing.eventTime[ev.seq] = time
                timing.lastEventTime = time
            }
            if ev.type == "turn/start" {
                let turn = d?["turn"]?.int ?? ((timing.currentTurn ?? 0) + 1)
                timing.currentTurn = turn
                if let time = ev.time { timing.turnStart[turn] = timing.lastUserTime ?? time } else if let last = timing.lastUserTime { timing.turnStart[turn] = last }
            } else if let turn = d?["turn"]?.int {
                timing.currentTurn = turn
            }
            if ev.type == "user/message", let time = ev.time { timing.lastUserTime = time }
            if let turn = timing.currentTurn { timing.eventTurn[ev.seq] = turn }
            if let turn = d?["turn"]?.int, timing.turnStart[turn] == nil, ev.type != "turn/end" {
                timing.turnStart[turn] = timing.lastUserTime ?? timing.lastEventTime
            }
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
                // An assistant step that also issues tool calls can never be the turn's final
                // answer. Mark it as a stage reply right away so the live transcript never
                // flashes the intro text as a full assistant bubble before the final answer.
                let hasToolCall = blocks.contains { $0["type"]?.string == "tool-call" }
                if !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    items.append(.thinking(id: "\(ev.seq)-r", text: reasoning, streaming: false))
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    items.append(.assistant(id: hasToolCall ? "\(ev.seq)-stage" : "\(ev.seq)",
                                            text: text, streaming: false))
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

            case "llm/retry":
                guard let retryId = d?["retryId"]?.string, !retryId.isEmpty,
                      let retry = d?["retry"]?.int else { break }
                let key = "\(retryId)#\(retry)"
                let existing = retryIndexByKey[key].flatMap { idx -> ModelRetryStep? in
                    if case .retry(let old) = items[idx] { return old }
                    return nil
                }
                var r = existing ?? ModelRetryStep(retryId: retryId, seq: ev.seq, at: ev.time, turn: d?["turn"]?.int, retry: retry)
                r.seq = ev.seq
                r.at = ev.time
                r.turn = d?["turn"]?.int ?? timing.currentTurn
                r.maxRetries = d?["maxRetries"]?.int
                r.mode = d?["mode"]?.string
                r.delayMs = d?["delayMs"]?.int
                r.failureMessage = d?["failure"]?["message"]?.string ?? d?["failure"]?["code"]?.string
                r.failureCode = d?["failure"]?["code"]?.string
                if let idx = retryIndexByKey[key] {
                    items[idx] = .retry(r)
                } else {
                    retryIndexByKey[key] = items.count
                    items.append(.retry(r))
                }

            case "llm/retry-started":
                guard let retryId = d?["retryId"]?.string, let retry = d?["retry"]?.int else { break }
                if let idx = retryIndexByKey["\(retryId)#\(retry)"], case .retry(var r) = items[idx] {
                    r.started = true
                    items[idx] = .retry(r)
                }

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
                if let time = ev.time { timing.turnEnd[turn ?? timing.currentTurn ?? 0] = time }
                if let turn {
                    timing.turnPhase[turn] = kind == "error" ? .error
                        : (kind == "cancelled" || kind == "aborted" || kind == "interrupted") ? .cancelled
                        : .completed
                }
                // dsh does not put a "turn completed" rule between normal turns: the compact
                // process strip above the final answer already carries completion + timing.
                // Only stops/failures keep an explicit inline notice.
                if kind != "completed" {
                    let label: String
                    let tone: Tone
                    switch kind {
                    case "cancelled", "aborted", "interrupted": label = L10n.t("已停止"); tone = .amber
                    case "error": label = L10n.t("出错结束") + ((d?["reason"]?["message"]?.string).map { "：\($0)" } ?? ""); tone = .red
                    case "max-tokens": label = L10n.t("达到最大输出长度"); tone = .amber
                    default: label = L10n.t("本轮结束"); tone = .neutral
                    }
                    items.append(.divider(id: "\(ev.seq)", text: label, tone: tone))
                    lastTurnEndDividerIndex = items.count - 1
                    lastTurnEndTurn = turn
                }

            default:
                break
            }
        }

        // A scheduled retry whose turn closed before it started never hit the provider.
        for (idx, item) in items.enumerated() {
            guard case .retry(var r) = item else { continue }
            if !r.started, let turn = r.turn, timing.turnEnd[turn] != nil {
                r.cancelled = true
                items[idx] = .retry(r)
            }
        }

        // Live streaming tail.
        let trimmedReasoning = streamingReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedText = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Once a tool call/retry is the latest process boundary, no final answer can be
        // streaming yet. Any streaming buffer still present is stale interim text (late text
        // deltas / reconnect replay): it is already represented inside the process and must
        // not flash as a live assistant bubble. After a tool result, only a buffer identical
        // to the just-committed interim text/thinking is stale; genuine final streaming differs.
        let isProcessBoundary: (TimelineItem) -> Bool = { item in
            switch item {
            case .tool, .assistant, .retry: return true
            default: return false
            }
        }
        let boundary = items.last(where: isProcessBoundary)
        var suppressText = false
        var suppressReasoning = false
        if let boundary {
            switch boundary {
            case .tool(let t):
                if t.status == .running || t.status == .waitingApproval {
                    suppressText = true
                    suppressReasoning = true
                } else {
                    if let a = items.last(where: { if case .assistant = $0 { return true }; return false }),
                       case .assistant(_, let committed, _) = a {
                        suppressText = !trimmedText.isEmpty
                            && committed.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedText
                    }
                    if let th = items.last(where: { if case .thinking = $0 { return true }; return false }),
                       case .thinking(_, let committed, _) = th {
                        suppressReasoning = !trimmedReasoning.isEmpty
                            && committed.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedReasoning
                    }
                }
            case .retry:
                suppressText = true
                suppressReasoning = true
            default:
                break
            }
        }
        if !trimmedReasoning.isEmpty && !suppressReasoning {
            items.append(.thinking(id: "live-r", text: streamingReasoning, streaming: streamActive || trimmedText.isEmpty))
        }
        if !trimmedText.isEmpty && !suppressText {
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
        var collapsed = collapseSteps(items, timing: timing, streamActive: streamActive)
        // Before the first token (or while a tool prepares), show dsh's light running state
        // with elapsed time instead of an empty assistant bubble.
        if streamActive, trimmedText.isEmpty, trimmedReasoning.isEmpty {
            let hasLiveProcess = collapsed.contains { item in
                if case .process(_, let run) = item { return run.isLive }
                return false
            }
            if !hasLiveProcess {
                let turn = timing.currentTurn
                let startedAt = turn.flatMap { timing.turnStart[$0] } ?? timing.lastUserTime ?? timing.lastEventTime
                collapsed.append(.process(id: "live", run: ProcessRun(
                    steps: [], startedAt: startedAt, endedAt: nil, phase: .running, turn: turn)))
            }
        }
        return collapsed
    }

    // MARK: - compact process folding

    /// Collapse every intermediate item of one turn into a single compact process record:
    /// status/timing plus up to three key-step categories. Stage replies become `.note`
    /// entries inside the process sheet instead of independent groups in the main flow;
    /// only the final answer stays as a full assistant bubble. Pending approvals remain
    /// native inline cards so they are immediately actionable.
    private static func collapseSteps(_ flat: [TimelineItem],
                                      timing: BuildTiming,
                                      streamActive: Bool) -> [TimelineItem] {
        var out: [TimelineItem] = []
        var pending: [TimelineStep] = []
        var pendingTurn: Int?
        var pendingStartedAt: Double?
        var lastStepEndAt: Double?

        func stepInfo(_ step: TimelineStep) -> (seq: Int?, time: Double?, end: Double?, turn: Int?) {
            switch step {
            case .thinking(let id, _, _):
                if id == "live-r" {
                    return (nil, timing.lastEventTime, nil, timing.currentTurn)
                }
                let seq = Int(id.split(separator: "-").first.map(String.init) ?? id)
                let at = seq.flatMap { timing.eventTime[$0] }
                return (seq, at, at, seq.flatMap { timing.eventTurn[$0] })
            case .tool(let t):
                let at = timing.eventTime[t.seq]
                let end = at.flatMap { start in t.durationMs.map { start + Double($0) } }
                return (t.seq, at, end, timing.eventTurn[t.seq] ?? timing.currentTurn)
            case .note(let id, _):
                let seq = Int(id)
                let at = seq.flatMap { timing.eventTime[$0] }
                return (seq, at, at, seq.flatMap { timing.eventTurn[$0] })
            case .retry(let r):
                let at = r.at ?? timing.eventTime[r.seq]
                return (r.seq, at, at, r.turn ?? timing.eventTurn[r.seq] ?? timing.currentTurn)
            }
        }

        func hasLiveStep() -> Bool {
            pending.contains { step in
                switch step {
                case .tool(let t):
                    return t.status == .running || t.status == .waitingApproval
                case .thinking(_, _, let streaming):
                    return streaming
                case .retry(let r):
                    return !r.cancelled && !r.started
                case .note:
                    return false
                }
            }
        }

        func appendStep(_ step: TimelineStep) {
            let info = stepInfo(step)
            if pending.isEmpty {
                pendingTurn = info.turn ?? timing.currentTurn
                pendingStartedAt = pendingTurn.flatMap { timing.turnStart[$0] }
                    ?? info.time ?? timing.lastUserTime ?? timing.lastEventTime
                lastStepEndAt = info.end ?? info.time
            } else if let end = info.end ?? info.time {
                lastStepEndAt = max(lastStepEndAt ?? end, end)
            }
            pending.append(step)
        }

        func clearPending() {
            pending.removeAll()
            pendingTurn = nil
            pendingStartedAt = nil
            lastStepEndAt = nil
        }

        /// Emit one compact process record. `phase == .running` leaves `endedAt` nil so the
        /// view ticks; settled phases use the explicit boundary, turn end, or last step end.
        func flush(phase: ProcessPhase? = nil, endedAt: Double? = nil) {
            guard !pending.isEmpty else { clearPending(); return }
            let turn = pendingTurn
            let resolvedPhase = phase ?? turn.flatMap { timing.turnPhase[$0] } ?? .completed
            var resolvedEnd: Double?
            if resolvedPhase != .running {
                resolvedEnd = endedAt ?? turn.flatMap { timing.turnEnd[$0] }
                    ?? lastStepEndAt ?? timing.lastEventTime
            }
            let run = ProcessRun(steps: pending, startedAt: pendingStartedAt,
                                 endedAt: resolvedEnd, phase: resolvedPhase, turn: turn)
            out.append(.process(id: "g-\(pending[0].id)", run: run))
            clearPending()
        }

        func isFinalAssistant(at index: Int) -> Bool {
            var j = index + 1
            while j < flat.count {
                switch flat[j] {
                case .user, .divider:
                    return true
                case .assistant(let id, _, _):
                    // A stage reply always remains process content; keep scanning for a later
                    // real answer. Any non-stage assistant marks the current one as non-final.
                    if id.hasSuffix("-stage") { j += 1; continue }
                    return false
                case .tool, .retry:
                    // Text that precedes a tool call/retry in the same turn is an interim
                    // assistant step, never the final answer — even while that tool is still
                    // running and no later assistant message exists yet.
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
                    // Keep the actionable approval card inline; preceding work closes as a
                    // settled compact strip before it.
                    flush(phase: .completed, endedAt: lastStepEndAt ?? timing.eventTime[t.seq] ?? timing.lastEventTime)
                    out.append(item)
                } else {
                    appendStep(.tool(t))
                }

            case .retry(let r):
                appendStep(.retry(r))

            case .assistant(let id, let text, let streaming):
                // Stage replies (marked -stage when they also carry tool calls) never become
                // the main answer, even when they are the newest assistant while still live.
                guard !id.hasSuffix("-stage"), isFinalAssistant(at: idx) else {
                    // Stage replies are process content in dsh: keep them inside this turn's
                    // compact process (reachable in the sheet) and never split the strip.
                    appendStep(.note(id: id, text: text))
                    continue
                }
                let at = id == "live" ? timing.lastEventTime : Int(id).flatMap { timing.eventTime[$0] }
                let turn = pendingTurn ?? timing.currentTurn
                if let turn, let turnEnd = timing.turnEnd[turn] {
                    if !pending.isEmpty {
                        flush(phase: timing.turnPhase[turn] ?? .completed, endedAt: turnEnd)
                    }
                } else if streaming || streamActive {
                    // The answer is still streaming / the turn has not ended: keep the
                    // process clock running; the view shows "正在生成回答" when no step is live.
                    if !pending.isEmpty { flush(phase: .running) }
                } else {
                    if !pending.isEmpty {
                        flush(phase: hasLiveStep() ? .running : .completed,
                              endedAt: at ?? lastStepEndAt ?? timing.lastEventTime)
                    }
                }
                out.append(item)

            case .user:
                if !pending.isEmpty {
                    // A queued/steered input can arrive mid-turn. Keep the preceding process
                    // segment live until the turn actually ends instead of claiming "已完成"
                    // while the agent is still working; the next rebuild settles it with the
                    // real turn end time.
                    let turn = pendingTurn ?? timing.currentTurn
                    if let turn, let turnEnd = timing.turnEnd[turn] {
                        flush(phase: timing.turnPhase[turn] ?? .completed, endedAt: turnEnd)
                    } else if streamActive || hasLiveStep() {
                        flush(phase: .running)
                    } else {
                        flush(phase: .completed, endedAt: lastStepEndAt ?? timing.lastEventTime)
                    }
                }
                out.append(item)

            case .divider:
                if !pending.isEmpty {
                    let turn = pendingTurn ?? timing.currentTurn
                    if let turn, let turnEnd = timing.turnEnd[turn] {
                        flush(phase: timing.turnPhase[turn] ?? .completed, endedAt: turnEnd)
                    } else {
                        flush(phase: .completed, endedAt: lastStepEndAt ?? timing.lastEventTime)
                    }
                }
                out.append(item)

            case .approval, .files, .process, .turnChanges:
                if !pending.isEmpty {
                    flush(phase: .completed, endedAt: lastStepEndAt ?? timing.lastEventTime)
                }
                out.append(item)
            }
        }

        if !pending.isEmpty {
            let turn = pendingTurn
            if let turn, let turnEnd = timing.turnEnd[turn] {
                flush(phase: timing.turnPhase[turn] ?? .completed, endedAt: turnEnd)
            } else if streamActive {
                flush(phase: .running)
            } else {
                flush(phase: hasLiveStep() ? .running : .completed,
                      endedAt: lastStepEndAt ?? timing.lastEventTime)
            }
        }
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
