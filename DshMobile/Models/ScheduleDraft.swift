import Foundation

/// Editable form state for creating a host schedule or editing an existing one.
/// Maps to DSH `ScheduleCreateRequest` / `ScheduleEditRequest` (timing is a tagged union;
/// target is either a new session in a workspace or an existing session).
struct ScheduleDraft: Identifiable, Equatable {
    let id = UUID()
    var existingId: String?
    var title = ""
    var prompt = ""
    var kind = "daily" // daily | weekly | every | cron | at | after
    var timeText = "09:00"
    var weekdays: Set<Int> = [1]
    var minutesText = "60"
    var cronText = "0 9 * * *"
    var atText = ""
    var targetMode = "new" // new | session
    var sessionId: String?
    var workspaceId: String?
    var expectedUpdatedAt: String?

    static let kinds: [(id: String, label: String, icon: String)] = [
        ("daily", "每天", "sunrise.fill"),
        ("weekly", "每周", "calendar"),
        ("every", "固定间隔", "timer"),
        ("cron", "Cron", "gearshape.2.fill"),
        ("at", "定时一次", "calendar.badge.clock"),
        ("after", "延时一次", "hourglass"),
    ]

    init() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        atText = f.string(from: Date().addingTimeInterval(3600))
    }

    init(entry: ScheduleEntry, workspaces: [Workspace], currentSessionId: String?) {
        existingId = entry.id
        title = entry.title ?? ""
        prompt = entry.prompt ?? ""
        switch entry.kind {
        case "weekly": kind = "weekly"
        case "every": kind = "every"
        case "cron": kind = "cron"
        case "at": kind = "at"
        case "after": kind = "after"
        default: kind = "daily"
        }
        if let t = entry.time, !t.isEmpty { timeText = String(t.prefix(5)) }
        weekdays = Set(entry.weekdays ?? [1])
        if let s = entry.everySeconds { minutesText = String(max(1, s / 60)) }
        if let s = entry.afterSeconds { minutesText = String(max(1, s / 60)) }
        if let e = entry.expression, !e.isEmpty { cronText = e }
        if let at = entry.scheduledAt, !at.isEmpty, let date = Self.parseISO(at) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = .current
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            atText = f.string(from: date)
        }
        expectedUpdatedAt = entry.updatedAt
        if entry.target?.kind == "session", let sid = entry.target?.sessionId, !sid.isEmpty {
            targetMode = "session"
            sessionId = sid
        } else {
            targetMode = "new"
            let cwd = entry.target?.create?["cwd"]?.string
            if let cwd, let match = workspaces.first(where: { $0.path == cwd }) { workspaceId = match.workspaceId }
        }
        if workspaceId == nil { workspaceId = workspaces.first?.workspaceId }
        if sessionId == nil { sessionId = currentSessionId }
    }

    /// Local validation error message, or nil when the form can be submitted.
    func validationError(missingWorkspace: Bool) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L10n.t("请填写任务名称") }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L10n.t("请填写任务指令") }
        switch kind {
        case "daily", "weekly":
            let parts = timeText.split(separator: ":")
            if parts.count != 2 || Int(parts[0]) == nil || Int(parts[1]) == nil || Int(parts[0])! < 0 || Int(parts[0])! > 23 || Int(parts[1])! < 0 || Int(parts[1])! > 59 {
                return L10n.t("时间格式应为 HH:mm")
            }
            if kind == "weekly" && weekdays.isEmpty { return L10n.t("每周任务至少选择一天") }
        case "every", "after":
            if let m = Int(minutesText), m >= 1 { } else { return L10n.t("请输入大于 0 的分钟数") }
        case "cron":
            if cronText.split(whereSeparator: { $0 == " " || $0 == "\t" }).count != 5 {
                return L10n.t("Cron 需要 5 段表达式（分 时 日 月 周）")
            }
        case "at":
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            if f.date(from: atText) == nil { return L10n.t("时间格式应为 yyyy-MM-ddTHH:mm") }
        default: break
        }
        if targetMode == "new" && missingWorkspace { return L10n.t("请选择工作区") }
        if targetMode == "session" && (sessionId ?? "").isEmpty { return L10n.t("请选择要运行的会话") }
        return nil
    }

    func payload(workspaces: [Workspace], timeZone: String = TimeZone.current.identifier) -> JSONValue {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTime = timeText.count == 5 ? timeText + ":00" : timeText
        var timing: [String: JSONValue] = ["kind": .string(kind)]
        switch kind {
        case "daily":
            timing["daily"] = .object(["time": .string(normalizedTime), "time_zone": .string(timeZone)])
        case "weekly":
            timing["weekly"] = .object([
                "time": .string(normalizedTime),
                "time_zone": .string(timeZone),
                "weekdays": .array(weekdays.sorted().map { .number(Double($0)) }),
            ])
        case "every":
            let mins = max(1, Int(minutesText) ?? 60)
            timing["every_seconds"] = .number(Double(mins * 60))
        case "after":
            let mins = max(1, Int(minutesText) ?? 10)
            timing["after_seconds"] = .number(Double(mins * 60))
        case "cron":
            timing["cron"] = .object(["expression": .string(cronText.trimmingCharacters(in: .whitespaces)), "time_zone": .string(timeZone)])
        case "at":
            // DSH `AtInput` only accepts an RFC3339 timestamp with offset or the
            // {date, time, time_zone} form — a bare local datetime is rejected.
            let raw = atText.trimmingCharacters(in: .whitespaces)
            let parts = raw.split(separator: "T")
            if parts.count == 2 {
                let time = parts[1].count == 5 ? String(parts[1]) + ":00" : String(parts[1])
                timing["at"] = .object([
                    "date": .string(String(parts[0])),
                    "time": .string(time),
                    "time_zone": .string(timeZone),
                ])
            } else {
                timing["at"] = .string(raw)
            }
        default: break
        }
        var target: [String: JSONValue]
        if targetMode == "session", let sid = sessionId, !sid.isEmpty {
            target = ["kind": .string("session"), "sessionId": .string(sid)]
        } else {
            var create: [String: JSONValue] = [:]
            if let wid = workspaceId, let ws = workspaces.first(where: { $0.workspaceId == wid }) { create["cwd"] = .string(ws.path) }
            // dsh's default is new_once: first fire creates a session, later fires keep
            // that conversation going instead of spawning an unbounded number of sessions.
            target = ["kind": .string("new_once"), "create": .object(create)]
        }
        var obj: [String: JSONValue] = [
            "title": .string(trimmedTitle),
            "prompt": .string(trimmedPrompt),
            "timing": .object(timing),
            "target": .object(target),
        ]
        if let exp = expectedUpdatedAt, !exp.isEmpty { obj["expectedUpdatedAt"] = .string(exp) }
        return .object(obj)
    }

    private static func parseISO(_ raw: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: raw) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: raw)
    }
}
