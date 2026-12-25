import Foundation

// ask_user_question / plan-review interactive cards: the gateway sends a `question` WS
// frame (or pendingQuestions in session detail / snapshot); the phone answers all
// questions in one POST and the host turn resumes with the returned answer object.
extension AppState {
    var currentQuestion: PendingQuestion? {
        pendingQuestions.first(where: { $0.sessionId == sessionId })
    }

    func refreshQuestions(_ sid: String) async {
        guard let res = try? await api.questions(sid), sid == sessionId else { return }
        let server = res.questions ?? []
        let serverIds = Set(server.map { $0.qid })
        let other = pendingQuestions.filter { $0.sessionId != sid }
        let local = pendingQuestions.filter { $0.sessionId == sid && !serverIds.contains($0.qid) && questionsInFlight.contains($0.qid) }
        pendingQuestions = other + server + local
        syncPendingQuestionCounts()
    }

    /// Mirror pending questions into every Session row so Home / drawer / banners can show
    /// "等待回答" even when the question arrived while its session was not open.
    func syncPendingQuestionCounts() {
        var counts: [String: Int] = [:]
        for q in pendingQuestions { counts[q.sessionId, default: 0] += 1 }
        if var cur = session {
            cur.pendingQuestionCount = counts[cur.sessionId, default: 0]
            session = cur
        }
        for i in sessions.indices {
            sessions[i].pendingQuestionCount = counts[sessions[i].sessionId, default: 0]
        }
        for i in archivedSessions.indices {
            archivedSessions[i].pendingQuestionCount = counts[archivedSessions[i].sessionId, default: 0]
        }
    }

    func upsertQuestion(_ q: PendingQuestion, notify: Bool = true) {
        let existed = pendingQuestions.contains(where: { $0.qid == q.qid })
        if !existed {
            pendingQuestions.append(q)
            if notify {
                let title = sessions.first(where: { $0.sessionId == q.sessionId })?.title ?? session?.title ?? L10n.t("会话")
                DSHNotifications.shared.notifyQuestion(sessionId: q.sessionId, questionId: q.qid, sessionTitle: title, prompt: q.firstPrompt)
            }
        } else if let idx = pendingQuestions.firstIndex(where: { $0.qid == q.qid }) {
            pendingQuestions[idx] = q
        }
        syncPendingQuestionCounts()
    }

    func removeQuestion(_ qid: String) {
        pendingQuestions.removeAll { $0.qid == qid }
        questionsInFlight.remove(qid)
        syncPendingQuestionCounts()
    }

    @discardableResult
    func submitQuestionAnswer(_ pending: PendingQuestion, answers: [QuestionAnswer]) async -> Bool {
        let sid = pending.sessionId
        let qid = pending.qid
        guard !questionsInFlight.contains(qid) else { return false }
        questionsInFlight.insert(qid)
        defer { questionsInFlight.remove(qid) }
        do {
            _ = try await api.answerQuestion(sid, qid: qid, answers: answers)
            removeQuestion(qid)
            toast(L10n.t("已回答，Agent 会继续执行"), tone: .green)
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else if e.code == "QUESTION_NOT_FOUND" {
                removeQuestion(qid)
                toast(L10n.t("该问题已在桌面端回答或已过期"), tone: .amber)
            } else {
                toast(L10n.f("回答失败 · %@", "\(errorText(e, action: L10n.t("回答问题")))"), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("回答失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }
}
