import Foundation
import Combine
import UIKit
import UserNotifications

/// Local notifications for the moments a phone must not miss: an approval waiting on
/// the lock screen, an `ask_user_question` waiting for an answer, and a turn finishing
/// while the app is in the background.
///
/// APNs is intentionally not faked: this path works while the app is alive in the
/// background (WebSocket still connected). True wake-up after iOS suspends the app
/// needs a remote-push relay configured with an Apple key, which is a separate service.
@MainActor
final class DSHNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = DSHNotifications()

    static let approvalCategory = "DSH_APPROVAL"
    static let questionCategory = "DSH_QUESTION"
    static let allowAction = "DSH_APPROVAL_ALLOW"
    static let allowSessionAction = "DSH_APPROVAL_ALLOW_SESSION"
    static let denyAction = "DSH_APPROVAL_DENY"
    static let openQuestionAction = "DSH_QUESTION_OPEN"

    private var prepared = false
    private var approvalHandler: ((String, String, String) -> Void)?
    private var openSessionHandler: ((String) -> Void)?
    private var pendingApprovalActions: [(String, String, String)] = []
    private var pendingOpenSessions: [String] = []
    private var notifiedApprovalAids: Set<String> = []
    private var notifiedQuestionIds: Set<String> = []
    private var notifiedScheduleKeys: Set<String> = []
    private var notifiedCompletionIds: Set<String> = []
    private var testGranted = false

    /// UI-test-only delivery capture (`-uitest-notify-capture`). It records what would have
    /// been posted to UNUserNotificationCenter without touching the system center, so the
    /// enabled→task-completed→notification path can be asserted end-to-end in XCUITest.
    @Published private(set) var capturedForUITests: [String] = []
    var isCaptureMode: Bool {
        isTestMode && ProcessInfo.processInfo.arguments.contains("-uitest-notify-capture")
    }

    /// Mirrors the system notification permission so Settings can show whether the app's
    /// notifications are currently on and offer to open the system page when they are not.
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    /// `-uitest-static` never touches the system notification center or asks for permission.
    var isTestMode: Bool { ProcessInfo.processInfo.arguments.contains("-uitest-static") }

    var isAuthorized: Bool {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    var authorizationTitle: String { isAuthorized ? L10n.t("已开启") : L10n.t("未开启") }

    var authorizationDetail: String {
        switch authorizationStatus {
        case .authorized:
            return L10n.t("当前 App 通知已打开，任务提醒可以正常送达；提醒方式与声音可在系统设置中调整")
        case .provisional:
            return L10n.t("当前 App 通知为静默送达；点按下方按钮可在系统设置中打开横幅提醒")
        case .ephemeral:
            return L10n.t("当前 App 通知已临时打开，可以在系统设置中调整")
        case .denied:
            return L10n.t("当前 App 通知未打开；点按下方按钮前往系统设置打开通知")
        case .notDetermined:
            return L10n.t("当前 App 尚未打开通知；点按下方按钮打开通知权限")
        @unknown default:
            return L10n.t("当前 App 通知未打开；点按下方按钮前往系统设置打开通知")
        }
    }

    /// UI-test hooks: `-uitest-notify-denied` (default), `-uitest-notify-notdetermined`,
    /// `-uitest-notify-authorized`. Without a hook `-uitest-static` behaves as denied.
    private func applyTestAuthorization(_ status: UNAuthorizationStatus) {
        guard isTestMode else { return }
        if testGranted { authorizationStatus = .authorized; return }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uitest-notify-authorized") { authorizationStatus = .authorized }
        else if args.contains("-uitest-notify-notdetermined") { authorizationStatus = .notDetermined }
        else { authorizationStatus = status == .authorized ? .authorized : .denied }
    }

    /// Re-read the system permission; call on entering Settings and when returning from
    /// the system Settings app (scenePhase active).
    func refreshAuthorizationStatus() async {
        if isTestMode { applyTestAuthorization(.denied); return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    func prepare() {
        guard !prepared else { return }
        prepared = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let allow = UNNotificationAction(identifier: Self.allowAction, title: L10n.t("批准一次"), options: [.authenticationRequired])
        let allowSession = UNNotificationAction(identifier: Self.allowSessionAction, title: L10n.t("本次会话允许"), options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: Self.denyAction, title: L10n.t("拒绝"), options: [.destructive, .authenticationRequired])
        let approval = UNNotificationCategory(identifier: Self.approvalCategory, actions: [allow, allowSession, deny], intentIdentifiers: [], options: [])
        let openQuestion = UNNotificationAction(identifier: Self.openQuestionAction, title: L10n.t("去回答"), options: [.foreground])
        let question = UNNotificationCategory(identifier: Self.questionCategory, actions: [openQuestion], intentIdentifiers: [], options: [])
        center.setNotificationCategories([approval, question])
    }

    /// Called once after pairing/main boot. In the simulator UI-test mode this is a no-op.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        if isTestMode {
            refreshAuthorizationStatusSync()
            return isAuthorized
        }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var granted = false
        switch settings.authorizationStatus {
        case .notDetermined:
            granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        case .denied:
            granted = false
        default:
            granted = true
        }
        await refreshAuthorizationStatus()
        return isAuthorized || granted
    }

    private func refreshAuthorizationStatusSync() {
        guard isTestMode else { return }
        applyTestAuthorization(.denied)
    }

    /// From the Settings page: ask the system when undecided, otherwise open the app's
    /// page in iOS Settings where a denied notification switch can be turned on.
    @discardableResult
    func requestOrOpenSystemSettings() async -> Bool {
        if isAuthorized { return true }
        if authorizationStatus == .notDetermined, !isTestMode {
            return await requestAuthorizationIfNeeded()
        }
        if authorizationStatus == .notDetermined || authorizationStatus == .denied {
            openSystemSettings()
        }
        return isAuthorized
    }

    /// Open this app's notification page in system Settings (UI tests simulate the return
    /// with notifications granted so the settings UI can be asserted without leaving the app).
    func openSystemSettings() {
        if isTestMode {
            testGranted = true
            authorizationStatus = .authorized
            return
        }
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func bind(approvalHandler: @escaping (String, String, String) -> Void,
              openSessionHandler: @escaping (String) -> Void) {
        self.approvalHandler = approvalHandler
        self.openSessionHandler = openSessionHandler
        let actions = pendingApprovalActions
        pendingApprovalActions.removeAll()
        for (sid, aid, decision) in actions { approvalHandler(sid, aid, decision) }
        let sessions = pendingOpenSessions
        pendingOpenSessions.removeAll()
        for sid in sessions { openSessionHandler(sid) }
    }

    func notifyApproval(_ approval: Approval, sessionTitle: String) {
        guard AppSettings.shared.isNotificationEnabled(.taskConfirmation),
              !isTestMode, !notifiedApprovalAids.contains(approval.aid) else { return }
        notifiedApprovalAids.insert(approval.aid)
        let content = UNMutableNotificationContent()
        content.title = L10n.f("%@ · 需要审批", sessionTitle.isEmpty ? L10n.t("会话") : sessionTitle)
        content.body = approval.command ?? approval.reason ?? approval.tool
        content.sound = .default
        content.categoryIdentifier = Self.approvalCategory
        content.threadIdentifier = "dsh-approval-\(approval.sessionId)"
        content.userInfo = [
            "kind": "approval",
            "sessionId": approval.sessionId,
            "aid": approval.aid,
            "callId": approval.callId ?? "",
            "tool": approval.tool,
        ]
        deliver(content, id: "approval-\(approval.aid)")
    }

    func notifyQuestion(sessionId: String, questionId: String, sessionTitle: String, prompt: String) {
        guard AppSettings.shared.isNotificationEnabled(.taskConfirmation),
              !isTestMode, !notifiedQuestionIds.contains(questionId) else { return }
        notifiedQuestionIds.insert(questionId)
        let content = UNMutableNotificationContent()
        content.title = L10n.f("%@ · 等你回答", sessionTitle.isEmpty ? L10n.t("会话") : sessionTitle)
        content.body = prompt.isEmpty ? L10n.t("Agent 有一个问题需要你确认") : String(prompt.prefix(180))
        content.sound = .default
        content.categoryIdentifier = Self.questionCategory
        content.threadIdentifier = "dsh-question-\(sessionId)"
        content.userInfo = ["kind": "question", "sessionId": sessionId, "questionId": questionId]
        deliver(content, id: "question-\(questionId)")
    }

    func notifyTurnFinished(sessionId: String, sessionTitle: String, detail: String, completionId: String? = nil) {
        guard AppSettings.shared.isNotificationEnabled(.taskResult) else { return }
        if isTestMode {
            if isCaptureMode {
                if let completionId {
                    guard !notifiedCompletionIds.contains(completionId) else { return }
                    notifiedCompletionIds.insert(completionId)
                }
                let title = L10n.f("任务完成 · %@", sessionTitle.isEmpty ? L10n.t("会话") : sessionTitle)
                let body = detail.isEmpty ? L10n.t("模型已回复，点按查看结果") : String(detail.prefix(180))
                capturedForUITests.append("\(title)|\(body)|\(completionId ?? "")")
            }
            return
        }
        if let completionId {
            guard !notifiedCompletionIds.contains(completionId) else { return }
            notifiedCompletionIds.insert(completionId)
            if notifiedCompletionIds.count > 500 { notifiedCompletionIds.removeAll() }
        }
        // Task-result notifications are user-controlled: when enabled they are delivered even
        // while the app is active (a banner + sound, like a real push) and for sessions other
        // than the one on screen. Approvals/questions keep their in-app card-first behaviour.
        let content = UNMutableNotificationContent()
        content.title = L10n.f("任务完成 · %@", sessionTitle.isEmpty ? L10n.t("会话") : sessionTitle)
        content.body = detail.isEmpty ? L10n.t("模型已回复，点按查看结果") : String(detail.prefix(180))
        content.sound = .default
        content.threadIdentifier = "dsh-finish-\(sessionId)"
        content.userInfo = ["kind": "finished", "sessionId": sessionId]
        let identifier = completionId.map { "finished-\($0)" } ?? "finished-\(sessionId)-\(Int(Date().timeIntervalSince1970))"
        deliver(content, id: identifier)
    }

    /// A scheduled task was delivered by the host into its target session. The gateway's
    /// `scheduled_task` WS frame carries the schedule title + target session for deep-linking.
    func notifyScheduledTask(scheduleId: String, scheduleTitle: String, sessionId: String, deliveredAt: String) {
        guard AppSettings.shared.isNotificationEnabled(.scheduledTask), !isTestMode else { return }
        let key = "\(scheduleId)|\(deliveredAt)"
        guard !notifiedScheduleKeys.contains(key) else { return }
        notifiedScheduleKeys.insert(key)
        let content = UNMutableNotificationContent()
        let title = scheduleTitle.isEmpty ? L10n.t("定时任务") : scheduleTitle
        content.title = L10n.f("定时任务 · %@", title)
        content.body = L10n.t("已按计划触发，点按查看运行中的会话")
        content.sound = .default
        content.threadIdentifier = "dsh-schedule-\(scheduleId)"
        content.userInfo = [
            "kind": "scheduled",
            "sessionId": sessionId,
            "scheduleId": scheduleId,
            "deliveredAt": deliveredAt,
        ]
        deliver(content, id: "scheduled-\(scheduleId)-\(deliveredAt)")
    }

    private func deliver(_ content: UNNotificationContent, id: String) {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.15, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let kind = notification.request.content.userInfo["kind"] as? String ?? ""
        // Task-result notifications are user-controlled and must be visible even while the
        // app is in the foreground / on another screen (otherwise enabling them appears to do
        // nothing for a task that finishes while you are using the app).
        if kind == "finished" { return [.banner, .sound, .list] }
        // While the app is active the in-app approval card / question card is visible.
        if UIApplication.shared.applicationState == .active { return [] }
        return [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let sid = info["sessionId"] as? String ?? ""
        let kind = info["kind"] as? String ?? ""
        if kind == "approval" {
            let aid = info["aid"] as? String ?? ""
            var decision = ""
            switch response.actionIdentifier {
            case Self.allowAction: decision = "allow"
            case Self.allowSessionAction: decision = "allow_session"
            case Self.denyAction: decision = "deny"
            default: break
            }
            if !decision.isEmpty, !sid.isEmpty, !aid.isEmpty {
                if let approvalHandler {
                    approvalHandler(sid, aid, decision)
                } else {
                    pendingApprovalActions.append((sid, aid, decision))
                }
                return
            }
        }
        if !sid.isEmpty {
            if let openSessionHandler {
                openSessionHandler(sid)
            } else {
                pendingOpenSessions.append(sid)
            }
        }
    }
}
