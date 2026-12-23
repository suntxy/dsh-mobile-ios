import Foundation

/// Activity categories dsh uses to title a process group.
/// The tool-name classification follows `dsh-client-ui-chat/conversation-nodes/process-activity.ts`.
enum StepActivityKind: String, CaseIterable {
    case read, readImage, search, write, edit, commands, code
    case webSearch, webFetch, subagents, plan, questions, tools, context
    /// Model-request retries are not a tool category in dsh, but the phone surface lists
    /// them beside command/file work so a retry is visible as one of the three key steps.
    case retry

    var activeLabel: String {
        switch self {
        case .read: return L10n.t("正在读取文件")
        case .readImage: return L10n.t("正在读取图片")
        case .search: return L10n.t("正在搜索代码")
        case .write: return L10n.t("正在写入文件")
        case .edit: return L10n.t("正在编辑文件")
        case .commands: return L10n.t("正在运行命令")
        case .code: return L10n.t("正在运行代码")
        case .webSearch: return L10n.t("正在搜索网页")
        case .webFetch: return L10n.t("正在访问网页")
        case .subagents: return L10n.t("正在协调子智能体")
        case .plan: return L10n.t("正在更新计划")
        case .questions: return L10n.t("等待你的操作")
        case .tools: return L10n.t("正在调用工具")
        case .context: return L10n.t("正在分析请求")
        case .retry: return L10n.t("正在重试模型请求")
        }
    }

    var doneLabel: String {
        switch self {
        case .read: return L10n.t("已读取文件")
        case .readImage: return L10n.t("已读取图片")
        case .search: return L10n.t("已搜索代码")
        case .write: return L10n.t("已写入文件")
        case .edit: return L10n.t("修改了文件")
        case .commands: return L10n.t("执行了命令")
        case .code: return L10n.t("运行了代码")
        case .webSearch: return L10n.t("已搜索网页")
        case .webFetch: return L10n.t("已访问网页")
        case .subagents: return L10n.t("已协调子智能体")
        case .plan: return L10n.t("更新了计划")
        case .questions: return L10n.t("向用户提出了问题")
        case .tools: return L10n.t("已调用工具")
        case .context: return L10n.t("已注入上下文")
        case .retry: return L10n.t("已重试模型请求")
        }
    }

    var iconName: String {
        switch self {
        case .read: return "doc.text"
        case .readImage: return "photo"
        case .search: return "magnifyingglass"
        case .write, .edit: return "square.and.pencil"
        case .commands: return "terminal"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .webSearch, .webFetch: return "globe"
        case .subagents: return "person.2"
        case .plan: return "checklist"
        case .questions: return "questionmark.circle"
        case .tools: return "wrench.and.screwdriver"
        case .context: return "text.badge.plus"
        case .retry: return "arrow.clockwise"
        }
    }
}

struct StepActivityCount: Equatable {
    var kind: StepActivityKind
    var count: Int
}

/// Pure, testable derivation of dsh's process-group title (`processTitle` / `thinkingTitle`).
enum StepGroupSummary {
    /// Tool-name → dsh activity category. The first matching rule wins, exactly like dsh.
    static func kind(forToolName name: String) -> StepActivityKind {
        let n = name
        if n == "read" { return .read }
        if n == "read_image" { return .readImage }
        if n == "grep" || n == "glob" || n.hasSuffix("_inspect") { return .search }
        if n == "write" || n == "write_file" { return .write }
        if n == "edit" || n == "apply_patch" || n == "edit_file" || n == "str_replace_editor" { return .edit }
        if ["bash", "pwsh", "exec_command", "write_stdin"].contains(n) || n.hasPrefix("terminal_") { return .commands }
        if n == "run_code" || n == "cua_run_code" { return .code }
        if n == "web_search" { return .webSearch }
        if n == "web_fetch" { return .webFetch }
        if n == "subagent" || n.hasPrefix("subagent_") { return .subagents }
        if ["todo_write", "create_goal", "update_goal", "get_goal"].contains(n) { return .plan }
        if n == "ask_user_question" || n == "request_user_input" { return .questions }
        return .tools
    }

    /// Ranked tool categories for a group (count desc; ties keep first occurrence order).
    /// Duplicate callIds only count once, as dsh's activity summary does.
    static func counts(for steps: [TimelineStep]) -> [StepActivityCount] {
        var order: [StepActivityKind] = []
        var totals: [StepActivityKind: Int] = [:]
        var seen = Set<String>()
        for step in steps {
            let key: String
            let activity: StepActivityKind
            switch step {
            case .tool(let t):
                key = t.callId?.isEmpty == false ? t.callId! : t.id
                activity = StepGroupSummary.kind(forToolName: t.name)
            case .retry(let r):
                key = r.id
                activity = .retry
            default:
                continue
            }
            guard seen.insert(key).inserted else { continue }
            if totals[activity] == nil { order.append(activity) }
            totals[activity, default: 0] += 1
        }
        var ranked = order.enumerated().map { (index: $0.offset, count: StepActivityCount(kind: $0.element, count: totals[$0.element] ?? 0)) }
        ranked.sort { a, b in
            if a.count.count != b.count.count { return a.count.count > b.count.count }
            return a.index < b.index
        }
        return ranked.map(\.count)
    }

    /// dsh's completed summary: top three categories without counts, e.g.
    /// 「已读取文件并执行了命令」 / 「已读取文件，执行了命令，修改了文件」 / 「…等」.
    static func completedTitle(counts: [StepActivityCount]) -> String {
        let top = Array(counts.prefix(3))
        guard let first = top.first else { return L10n.t("已完成分析") }
        let labels = top.map { $0.kind.doneLabel }
        if labels.count == 1 { return labels[0] }
        if L10n.isEnglish {
            let rest = labels.dropFirst().map { label -> String in
                guard let ch = label.first else { return label }
                return ch.lowercased() + label.dropFirst()
            }
            if labels.count == 2 { return "\(labels[0]) and \(rest[0])" }
            let joined = ([labels[0]] + rest).joined(separator: ", ")
            return counts.count > 3 ? "\(joined), etc." : joined
        }
        if labels.count == 2 {
            var second = labels[1]
            if labels[0].hasPrefix("已"), second.hasPrefix("已") { second.removeFirst() }
            return "\(labels[0])并\(second)"
        }
        let joined = labels.joined(separator: L10n.t("，"))
        return counts.count > 3 ? joined + L10n.t("等") : joined
    }

    static func completedTitle(for steps: [TimelineStep]) -> String {
        completedTitle(counts: counts(for: steps))
    }

    /// Live title only, or nil when no step is currently running/streaming. This is what the
    /// compact strip shows while the turn is still open; the view falls back to “generating
    /// the answer” when the process itself has already settled.
    static func liveTitle(for steps: [TimelineStep]) -> String? {
        if let running = steps.reversed().compactMap({ step -> StepActivityKind? in
            guard case .tool(let t) = step else { return nil }
            return (t.status == .running || t.status == .waitingApproval) ? kind(forToolName: t.name) : nil
        }).first {
            return running.activeLabel
        }
        // A pending/in-flight model retry is its own live state; once any following step
        // exists it joins the settled activity counts like dsh's retry row.
        if let last = steps.last, case .retry(let r) = last, !r.cancelled {
            return r.started ? L10n.t("正在重试模型请求") : L10n.t("等待重试模型请求")
        }
        let counts = counts(for: steps)
        if steps.contains(where: { $0.isLive }) {
            if counts.contains(where: { $0.kind != .context }) {
                return L10n.f("%@，正在思考下一步", completedTitle(counts: counts))
            }
            return L10n.t("正在分析请求")
        }
        return nil
    }

    /// Title for a group, live or settled: running tool's activity, otherwise the completed
    /// summary + “thinking…” while a step is still running/streaming.
    static func title(for steps: [TimelineStep]) -> String {
        liveTitle(for: steps) ?? completedTitle(counts: counts(for: steps))
    }

    /// Category whose icon leads the group header.
    static func leadingKind(for steps: [TimelineStep]) -> StepActivityKind {
        counts(for: steps).first?.kind ?? .context
    }
}
