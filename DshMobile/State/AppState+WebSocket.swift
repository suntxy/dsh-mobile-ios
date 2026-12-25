import Foundation

// WebSocket frame handling → state reducer: snapshots, session frames, events,
// streaming chunks, approvals and resync.
extension AppState {
    // MARK: - WebSocket frames

    func wsSend(_ value: JSONValue) {
        stream.send(value)
    }

    func handleFrame(_ v: JSONValue) {
        let type = v["type"]?.string ?? ""
        if type != "hello", let seq = v["seq"]?.int, seq > lastFrameSeq {
            lastFrameSeq = seq
            stream.updateSince(seq)
        }
        switch type {
        case "hello":
            if let h: HostInfo = v["host"]?.decode(HostInfo.self) { hostInfo = h }
        case "snapshot":
            guard let d = v["data"] else { break }
            if let m: Me = d["me"]?.decode(Me.self) {
                me = m
                hostInfo = m.host ?? hostInfo
                if let ch = m.channels { gatewayChannels = ch }
            }
            if let ss: [Session] = d["sessions"]?.decode([Session].self) {
                sessions = mergeList(ss)
                if let sid = sessionId, let s = sessions.first(where: { $0.sessionId == sid }) {
                    var cur = normalizeIncoming(s, existing: session)
                    cur.pendingApprovalCount = pendingApprovals.count
                    session = cur
                }
            }
            if let ws: [Workspace] = d["workspaces"]?.decode([Workspace].self) {
                workspaces = ws
            }
            if let pending: [Approval] = d["pendingApprovals"]?.decode([Approval].self) {
                applySnapshotPending(pending)
            }
            if let pq: [PendingQuestion] = d["pendingQuestions"]?.decode([PendingQuestion].self) {
                pendingQuestions = pq
                syncPendingQuestionCounts()
            }
            if let completions: [TaskCompletionNotice] = d["completions"]?.decode([TaskCompletionNotice].self) {
                ingestCompletionNotices(completions, bulk: true)
            }
            refreshSessionsSoon()
        case "sessions":
            if let ss: [Session] = v["data"]?["sessions"]?.decode([Session].self) {
                sessions = mergeList(ss)
                if let sid = sessionId, let s = sessions.first(where: { $0.sessionId == sid }) {
                    var cur = normalizeIncoming(s, existing: session)
                    cur.pendingApprovalCount = pendingApprovals.count
                    session = cur
                }
            }
        case "workspaces":
            // dsh attached/detached/reordered sessions or changed workspace order.
            // The gateway pushes the same authoritative view as GET /workspaces.
            if let ws: [Workspace] = v["data"]?["workspaces"]?.decode([Workspace].self) {
                workspaces = ws
            }
        case "session":
            if let s: Session = v["data"]?["session"]?.decode(Session.self) {
                mergeSessionFrame(s)
            }
        case "event":
            guard let sid = v["sessionId"]?.string, sid == sessionId else { break }
            if let ev: SessionEvent = v["data"]?["event"]?.decode(SessionEvent.self) { appendEvent(ev) }
        case "chunk":
            guard let sid = v["sessionId"]?.string, sid == sessionId, let frame = v["data"]?["frame"] else { break }
            handleChunkFrame(frame)
        case "approval":
            guard let sid = v["sessionId"]?.string, let a: Approval = v["data"]?["approval"]?.decode(Approval.self) else { break }
            handleApprovalFrame(a, sid: sid)
        case "approval_resolved":
            guard let d = v["data"] else { break }
            let aid = d["approval"]?["aid"]?.string ?? ""
            guard !aid.isEmpty else { break }
            let sid = d["approval"]?["sessionId"]?.string ?? v["sessionId"]?.string
            let r = ResolvedApproval(aid: aid,
                                     sessionId: sid,
                                     callId: d["approval"]?["callId"]?.string,
                                     tool: d["approval"]?["tool"]?.string,
                                     decision: d["decision"]?.string ?? "cancelled",
                                     outcome: d["outcome"]?.string,
                                     by: d["by"]?.string,
                                     at: Date().millisecondsSince1970)
            applyResolved(r, sid: sid)
        case "question":
            if let q: PendingQuestion = v["data"]?["question"]?.decode(PendingQuestion.self) {
                upsertQuestion(q)
            }
        case "question_resolved":
            if let qid = v["data"]?["question"]?["qid"]?.string {
                removeQuestion(qid)
            }
        case "task_finished":
            if let c: TaskCompletionNotice = v["data"]?["completion"]?.decode(TaskCompletionNotice.self) {
                ingestCompletionNotices([c], bulk: false)
            }
        case "scheduled_task":
            // A host schedule was delivered into its target session (gateway diffs the
            // schedule's lastDelivery). Notify by the user's "定时任务通知" preference;
            // in the foreground the in-app toast stands in for a banner.
            guard let d = v["data"], let sid = d["sessionId"]?.string, !sid.isEmpty else { break }
            let title = d["title"]?.string ?? ""
            let scheduleId = d["scheduleId"]?.string ?? ""
            let deliveredAt = d["deliveredAt"]?.string ?? ""
            DSHNotifications.shared.notifyScheduledTask(scheduleId: scheduleId, scheduleTitle: title, sessionId: sid, deliveredAt: deliveredAt)
            guard AppSettings.shared.isNotificationEnabled(.scheduledTask) else { break }
            let notice = ScheduledNotice(text: L10n.f("定时任务「%@」已触发", title.isEmpty ? L10n.t("定时任务") : title), sessionId: sid)
            scheduledNoticeTask?.cancel()
            scheduledNotice = notice
            scheduledNoticeTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_200_000_000)
                guard !Task.isCancelled, let self, self.scheduledNotice?.id == notice.id else { return }
                self.scheduledNotice = nil
            }
        case "plugins_changed":
            Task { [weak self] in await self?.refreshPlugins(silent: true) }
        case "resync":
            missedCursor = nil
            Task { [weak self] in
                guard let self else { return }
                if let sid = self.sessionId {
                    self.streamingText = ""
                    self.streamingReasoning = ""
                    self.streamActive = false
                    await self.loadSession(mode: .replace)
                    self.wsSend(.object(["type": .string("subscribe"), "sessionId": .string(sid)]))
                } else {
                    await self.refreshSessions()
                }
            }
        case "error":
            let code = v["code"]?.string ?? ""
            let msg = v["message"]?.string ?? code
            if code == "TOO_MANY_SUBSCRIPTIONS" { break }
            toast(msg.isEmpty ? L10n.t("服务端返回错误") : msg, tone: .red)
        default:
            break
        }
    }

    func applySnapshotPending(_ list: [Approval]) {
        var counts: [String: Int] = [:]
        for a in list { counts[a.sessionId, default: 0] += 1 }
        for i in sessions.indices {
            sessions[i].pendingApprovalCount = counts[sessions[i].sessionId] ?? 0
        }
        knownApprovalAids = Set(list.map { $0.aid })
        if let sid = sessionId {
            // Snapshot is server truth; WS frames that arrived during the snapshot request
            // are preserved (they are newer than the snapshot's pending list).
            let serverAids = Set(list.map { $0.aid })
            let current = list.filter { $0.sessionId == sid }
            let extra = pendingApprovals.filter { $0.sessionId == sid && !serverAids.contains($0.aid) && (($0.createdAt ?? 0) > Date().millisecondsSince1970 - 2000) }
            pendingApprovals = current + extra.filter { a in !current.contains(where: { $0.aid == a.aid }) }
            if var s = session, s.sessionId == sid {
                s.pendingApprovalCount = pendingApprovals.count
                session = s
            }
        }
    }

    func handleApprovalFrame(_ a: Approval, sid: String) {
        var isNew = false
        if sid == sessionId {
            if !pendingApprovals.contains(where: { $0.aid == a.aid }) {
                pendingApprovals.append(a)
                isNew = true
            }
            knownApprovalAids.insert(a.aid)
            if var s = session, s.sessionId == sid {
                s.pendingApprovalCount = pendingApprovals.count
                session = s
            }
            if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) {
                sessions[idx].pendingApprovalCount = pendingApprovals.count
            }
        } else {
            if !knownApprovalAids.contains(a.aid) {
                knownApprovalAids.insert(a.aid)
                isNew = true
                if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) {
                    sessions[idx].pendingApprovalCount = (sessions[idx].pendingApprovalCount ?? 0) + 1
                }
            }
        }
        if isNew {
            let title = sessions.first(where: { $0.sessionId == sid })?.title ?? session?.title ?? L10n.t("会话")
            DSHNotifications.shared.notifyApproval(a, sessionTitle: title)
        }
    }

    func applyResolved(_ r: ResolvedApproval, sid: String?) {
        let wasKnown = knownApprovalAids.remove(r.aid) != nil
        resolved[r.aid] = r
        pendingApprovals.removeAll { $0.aid == r.aid }
        let target = sid ?? r.sessionId
        if let target {
            if target == sessionId {
                if var s = session, s.sessionId == target {
                    s.pendingApprovalCount = pendingApprovals.count
                    session = s
                }
                if let idx = sessions.firstIndex(where: { $0.sessionId == target }) {
                    sessions[idx].pendingApprovalCount = pendingApprovals.count
                }
            } else if wasKnown, let idx = sessions.firstIndex(where: { $0.sessionId == target }) {
                sessions[idx].pendingApprovalCount = max(0, (sessions[idx].pendingApprovalCount ?? 0) - 1)
            }
        }
    }

    func handleChunkFrame(_ frame: JSONValue) {
        let ftype = frame["type"]?.string ?? ""
        switch ftype {
        case "start":
            streamingText = ""
            streamingReasoning = ""
            streamActive = true
        case "chunk":
            guard let chunk = frame["chunk"] else { break }
            let ct = chunk["type"]?.string ?? ""
            switch ct {
            case "block-start":
                let blockType = chunk["blockType"]?.string ?? ""
                if blockType == "text" {
                    streamingText = ""
                    streamActive = true
                } else if blockType == "reasoning" {
                    streamingReasoning = ""
                }
            case "reasoning-delta":
                if let t = chunk["text"]?.string {
                    streamingReasoning += t
                    streamActive = true
                }
            case "text-delta":
                if let t = chunk["text"]?.string {
                    streamingText += t
                    streamActive = true
                }
            default:
                break
            }
        case "end":
            let kind = frame["outcome"]?["kind"]?.string ?? ""
            if kind == "abandoned" || kind == "error" {
                streamingText = ""
                streamingReasoning = ""
                streamActive = false
            } else if kind == "cancelled" {
                streamActive = false
            }
        default:
            break
        }
    }

    func appendEvent(_ ev: SessionEvent) {
        guard TimelineBuilder.isRenderableEvent(ev) else { return }
        if events.contains(where: { $0.seq == ev.seq }) { return }
        events.append(ev)
        events.sort { $0.seq < $1.seq }
        switch ev.type {
        case "assistant/message":
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
        case "workspace/changes":
            // The event names its turn only; pull the host's summary for this seq.
            if let sid = sessionId { Task { await loadWorkspaceChanges(sid) } }
        case "turn/end":
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
            if var s = session {
                s.running = false
                session = s
            }
            if let sid = sessionId, let idx = sessions.firstIndex(where: { $0.sessionId == sid }) {
                sessions[idx].running = false
            }
            if let sid = sessionId {
                var detail = ""
                for item in timeline.reversed() {
                    if case .assistant(_, let text, _) = item { detail = text; break }
                }
                let reasonKind = ev.data?["reason"]?["kind"]?.string ?? "completed"
                if reasonKind == "completed" {
                    // Same stable id as the gateway's global task_finished frame: whichever
                    // arrives first notifies once, the other is deduped.
                    let notice = TaskCompletionNotice(
                        id: "\(sid):\(ev.seq)",
                        sessionId: sid,
                        sessionTitle: session?.title ?? L10n.t("会话"),
                        detail: detail,
                        at: ev.time ?? Date().millisecondsSince1970,
                        seq: ev.seq
                    )
                    ingestCompletionNotices([notice], bulk: false)
                }
            }
            refreshAfterTurnEndSoon()
        case "turn/start":
            if var s = session {
                if !s.isRunning {
                    s.running = true
                    session = s
                }
            }
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
        case "user/message":
            if var s = session, !s.isRunning {
                s.running = true
                session = s
            }
        case "tool/call":
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
        case "session/title":
            if let title = ev.data?["title"]?.string, var s = session {
                s.title = title
                session = s
            }
        default:
            break
        }
    }

    func refreshAfterTurnEndSoon() {
        Task { [weak self] in
            guard let self else { return }
            await self.refreshAfterTurnEnd()
        }
    }

    func refreshAfterTurnEnd() async {
        guard let sid = sessionId else { return }
        do {
            let detail = try await api.sessionDetail(sid)
            guard sid == sessionId else { return }
            let merged = normalizeIncoming(detail.session, existing: session)
            session = merged
            if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) { sessions[idx] = merged }
            pendingApprovals = (detail.pendingApprovals ?? []).filter { !decisionsInFlight.contains($0.aid) }
            if (me?.permissions?.allowFiles ?? true), let d = try? await api.diffs(sid) {
                guard sid == sessionId else { return }
                diffsInfo = d
                var m: [String: DiffFileItem] = [:]
                for f in d.files { m[f.path] = f }
                diffMap = m
            }
            await loadWorkspaceChanges(sid)
        } catch let e as APIError where e.isUnauthorized {
            signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
        } catch { /* ignore */ }
    }
}
