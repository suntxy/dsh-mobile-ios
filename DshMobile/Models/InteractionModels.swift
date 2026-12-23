import Foundation

struct UserQuestionOption: Codable, Equatable, Identifiable {
    var label: String
    var description: String?
    var id: String { label }
}

struct UserQuestionItem: Codable, Equatable, Identifiable {
    var id: String
    var question: String
    var header: String?
    var detail: String?
    var options: [UserQuestionOption]?
    var multiSelect: Bool?
    var intent: JSONValue?

    var isPlanReview: Bool {
        if let kind = intent?["kind"]?.string, kind == "plan-review" { return true }
        return id == "plan-review"
    }
}

/// Pending ask_user_question / plan-review request sent by the gateway (`question` frame or
/// `pendingQuestions` in the snapshot). The phone answers all `questions` in one request.
struct PendingQuestion: Codable, Equatable, Identifiable {
    var qid: String
    var sessionId: String
    var callId: String?
    var questions: [UserQuestionItem]
    var state: String?
    var createdAt: Double?

    var id: String { qid }
    var isPlanReview: Bool { questions.contains(where: { $0.isPlanReview }) }
    var headline: String { isPlanReview ? L10n.t("计划待确认") : L10n.t("Agent 需要你确认") }
    var firstPrompt: String { questions.first?.question ?? L10n.t("需要你回答一个问题") }
}

struct QuestionsResponse: Codable, Equatable {
    var questions: [PendingQuestion]?
}

struct QuestionAnswer: Equatable {
    var id: String
    var selected: [String]
    var custom: String?
}
