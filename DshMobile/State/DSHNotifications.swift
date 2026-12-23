import Foundation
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
final class DSHNotifications: NSObject, UNUserNotificationCenterDelegate {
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

    /// `-uitest-static` never touches the system notification center or asks for permission.
    var isTestMode: Bool { ProcessInfo.processInfo.arguments.contains("-uitest-static") }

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
        guard !isTestMode else { return false }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        case .denied:
            return false
        default:
            return true
        }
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
        guard !isTestMode, !notifiedApprovalAids.contains(approval.aid) else { return }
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
        guard !isTestMode, !notifiedQuestionIds.contains(questionId) else { return }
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

    func notifyTurnFinished(sessionId: String, sessionTitle: String, detail: String) {
        guard !isTestMode else { return }
        // Foreground users already see the result; only notify when they left the app.
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = L10n.f("任务完成 · %@", sessionTitle.isEmpty ? L10n.t("会话") : sessionTitle)
        content.body = detail.isEmpty ? L10n.t("模型已回复，点按查看结果") : String(detail.prefix(180))
        content.sound = .default
        content.threadIdentifier = "dsh-finish-\(sessionId)"
        content.userInfo = ["kind": "finished", "sessionId": sessionId]
        deliver(content, id: "finished-\(sessionId)-\(Int(Date().timeIntervalSince1970))")
    }

    private func deliver(_ content: UNNotificationContent, id: String) {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.15, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // While the app is active the in-app approval card / question card / result is visible.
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
