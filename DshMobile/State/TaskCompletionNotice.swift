import Foundation

/// Shared identifier for the `BGAppRefreshTask` and Info.plist permitted list.
enum NotificationRefreshConfig {
    static let identifier = "com.adriansunny.dshmobile.refresh"
}

/// One completed-turn notice from the gateway (`task_finished` frame, snapshot completions
/// or `GET /notifications/completions`). `id` is stable across live frame / reconnect /
/// background refresh (`<sessionId>:<turnEndSeq>`), which makes delivery dedupe safe.
struct TaskCompletionNotice: Codable, Equatable, Identifiable {
    var id: String
    var sessionId: String
    var sessionTitle: String?
    var detail: String?
    var at: Double?
    var seq: Int?
}

struct CompletionNoticesResponse: Codable, Equatable {
    var completions: [TaskCompletionNotice]?
}

/// Pure, persisted dedupe ledger for task-completion notifications.
///
/// - First **bulk** observation (initial snapshot / first background catch-up) is treated as
///   a baseline: existing historical completions are marked seen without notifying.
/// - After that, any unseen completion is delivered exactly once, whether it arrives from a
///   live `task_finished` frame, a reconnect snapshot, or a background refresh.
/// - A first **live** notice (no baseline yet) is delivered, so a completion that races the
///   first snapshot is not lost.
struct CompletionNoticeLedger: Equatable {
    static let maxSeen = 200
    static let initializedKey = "dsh.notifications.completion.initialized.v1"
    static let seenKey = "dsh.notifications.completion.seen.v1"

    var initialized: Bool = false
    private(set) var seen: [String] = []

    init(initialized: Bool = false, seen: [String] = []) {
        self.initialized = initialized
        self.seen = Array(seen.suffix(Self.maxSeen))
    }

    mutating func ingest(_ notices: [TaskCompletionNotice], bulk: Bool) -> [TaskCompletionNotice] {
        let sorted = notices.sorted {
            let a = $0.at ?? 0
            let b = $1.at ?? 0
            if a != b { return a < b }
            return $0.id < $1.id
        }
        if !initialized {
            if bulk {
                for notice in sorted where !seen.contains(notice.id) { seen.append(notice.id) }
                initialized = true
                trim()
                return []
            }
            initialized = true
        }
        var fresh: [TaskCompletionNotice] = []
        for notice in sorted where !seen.contains(notice.id) {
            seen.append(notice.id)
            fresh.append(notice)
        }
        trim()
        return fresh
    }

    private mutating func trim() {
        if seen.count > Self.maxSeen { seen = Array(seen.suffix(Self.maxSeen)) }
    }

    static func load(defaults: UserDefaults = .standard) -> CompletionNoticeLedger {
        CompletionNoticeLedger(
            initialized: defaults.bool(forKey: initializedKey),
            seen: defaults.stringArray(forKey: seenKey) ?? []
        )
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(initialized, forKey: Self.initializedKey)
        defaults.set(seen, forKey: Self.seenKey)
    }
}
