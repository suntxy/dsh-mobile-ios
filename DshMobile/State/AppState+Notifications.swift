import Foundation
import BackgroundTasks
import UIKit

// Task-completion notifications: live global frames, reconnect catch-up and background refresh.
// The gateway records every completed turn (including turns in sessions the phone is not
// currently viewing) and keeps a small replayable feed. The phone persists a dedupe ledger so
// the same completion is delivered exactly once whether it arrives via WebSocket, snapshot,
// or BGAppRefresh.
extension AppState {
    /// Ingest completion notices. `bulk` is used for snapshots / background catch-up: on the
    /// very first observation it establishes a baseline (old history is marked seen without
    /// notifying). Later batches deliver only unseen notices.
    func ingestCompletionNotices(_ notices: [TaskCompletionNotice], bulk: Bool) {
        var ledger = CompletionNoticeLedger.load()
        let fresh = ledger.ingest(notices, bulk: bulk)
        ledger.save()
        for notice in fresh {
            let cachedTitle = notice.sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallbackTitle = sessions.first(where: { $0.sessionId == notice.sessionId })?.title
                ?? (session?.sessionId == notice.sessionId ? session?.title : nil)
                ?? L10n.t("会话")
            let title = cachedTitle.isEmpty ? fallbackTitle : cachedTitle
            DSHNotifications.shared.notifyTurnFinished(
                sessionId: notice.sessionId,
                sessionTitle: title,
                detail: (notice.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                completionId: notice.id
            )
        }
    }

    /// Background refresh: refresh session running flags, then ingest the gateway completion
    /// feed (which is independent of the current subscription and survives WS suspension).
    func performBackgroundNotificationRefresh() async {
        guard phase == .main else { return }
        await refreshSessions()
        await checkCompletionNoticesForBackground()
        scheduleBackgroundNotificationRefreshIfNeeded()
    }

    /// Foreground/reconnect catch-up: called when the app becomes active. Snapshots already
    /// carry completions; this REST call covers a missed snapshot or a gateway whose WS was
    /// disconnected while the app was suspended. Dedupe makes it safe to call often.
    func checkCompletionNoticesForBackground() async {
        guard phase == .main else { return }
        do {
            let res = try await api.completionNotices()
            ingestCompletionNotices(res.completions ?? [], bulk: true)
        } catch {
            // Best effort; the next foreground / background wake retries.
        }
    }

    /// Ask iOS for an opportunistic background app refresh. The system decides the exact
    /// wake time; this is the no-APNs path for delivering completion notifications while
    /// the app is suspended. Called on entering background and rescheduled after each wake.
    func scheduleBackgroundNotificationRefreshIfNeeded() {
        guard !DSHNotifications.shared.isTestMode else { return }
        guard AppSettings.shared.isNotificationEnabled(.taskResult) else { return }
        let hasWork = sessions.contains { $0.isRunning || $0.pendingCount > 0 }
            || (session?.isRunning ?? false)
            || !pendingQuestions.isEmpty
            || !pendingApprovals.isEmpty
        guard hasWork else { return }
        let request = BGAppRefreshTaskRequest(identifier: NotificationRefreshConfig.identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 20)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Simulator / disabled Background App Refresh / duplicate pending request: harmless.
        }
    }
}


/// Keeps the app (and its WebSocket) alive for the system's short background grace window
/// right after the user leaves the app. Tasks that finish in that window still deliver the
/// normal `task_finished` → local notification path; longer tasks are covered by the
/// opportunistic `BGAppRefresh` catch-up above. This is best-effort — iOS still suspends
/// the app after the grace window, and true wake-up from a suspended/killed app needs APNs.
@MainActor
final class NotificationBackgroundGrace {
    static let shared = NotificationBackgroundGrace()
    private var task: UIBackgroundTaskIdentifier = .invalid

    func begin(expire: @escaping @MainActor () -> Void) {
        end()
        task = UIApplication.shared.beginBackgroundTask(withName: "dsh-completion-notifications") { [weak self] in
            MainActor.assumeIsolated {
                self?.end()
                expire()
            }
        }
    }

    func end() {
        guard task != .invalid else { return }
        let current = task
        task = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}
