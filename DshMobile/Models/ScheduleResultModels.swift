import Foundation

/// One saved delivery from a scheduled task (gateway aggregates host `schedule.history`).
/// `targetSessionId` is the session where the scheduled prompt actually ran, so tapping
/// a result opens the transcript of that run.
struct ScheduleResultItem: Codable, Equatable, Identifiable {
    var scheduleId: String
    var title: String?
    var kind: String?
    var status: String?
    var prompt: String?
    var scheduledAt: String?
    var deliveredAt: String?
    var targetSessionId: String?
    var messageId: String?

    var id: String { "\(scheduleId)|\(messageId ?? deliveredAt ?? "")" }
    var displayTitle: String {
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? L10n.t("定时任务") : t
    }
    var kindLabel: String {
        switch kind {
        case "daily": return L10n.t("每天")
        case "weekly": return L10n.t("每周")
        case "every": return L10n.t("固定间隔")
        case "cron": return L10n.t("Cron")
        case "at": return L10n.t("定时一次")
        case "after": return L10n.t("延时一次")
        case "rrule": return L10n.t("重复规则")
        default: return L10n.t("定时任务")
        }
    }
}

struct ScheduleResultsResponse: Codable, Equatable {
    var items: [ScheduleResultItem]?
    var total: Int?
    var shown: Int?
    var available: Bool?
    var truncated: Bool?
}
