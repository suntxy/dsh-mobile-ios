import Foundation

// Session data flow: list/detail loading, normalization, timeline event paging,
// composer actions, approvals, approval mode and session management.
extension AppState {
    // MARK: - loading

    func refreshAll() async {
        await refreshMe()
        await refreshSessions()
        await refreshMeta()
    }

    func refreshMe() async {
        do {
            let m = try await api.me()
            me = m
            hostInfo = m.host ?? hostInfo
            if let ch = m.channels { gatewayChannels = ch }
            if let s = session { session = normalizeIncoming(s, existing: s) }
        } catch let e as APIError where e.isUnauthorized {
            signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
        } catch { /* offline handled by stream state */ }
    }

    func refreshMeta() async {
        async let modelsTask: ModelCatalog? = try? api.models()
        async let workspacesTask: WorkspacesResponse? = try? api.workspaces()
        async let overviewTask: Overview? = try? api.overview()
        async let permissionTask: PermissionCatalog? = try? api.permissionPresets()
        let (m, w, o, pc) = await (modelsTask, workspacesTask, overviewTask, permissionTask)
        if let m { models = m }
        // A successful response is authoritative — including an empty list (the last
        // workspace was deleted on dsh, so its sessions now belong to 未分组).
        if let w, let list = w.workspaces { workspaces = list }
        if let o { overview = o; if o.hostName != nil || o.dshVersion != nil {
            var h = hostInfo ?? HostInfo()
            if let n = o.hostName, !n.isEmpty { h.name = n }
            if let v = o.dshVersion, !v.isEmpty { h.dshVersion = v }
            hostInfo = h
        } }
        if let pc { permissionCatalog = pc.options.isEmpty ? nil : pc }
        await refreshCommands()
    }

    func refreshCommands() async {
        // Commands/skills are resolved by the host per session; before the first session opens
        // the gateway returns an empty list, so re-fetch whenever a session becomes current.
        if let c = try? await api.commands(sessionId: sessionId) {
            commands = c.commands ?? []
            skills = c.skills ?? []
        }
    }

    func refreshSessions() async {
        // Several callers (boot, foreground, WS resync, debounce timer) can overlap; only the
        // latest generation owns the spinner flag so an older response cannot clear a newer load.
        sessionsRefreshGeneration &+= 1
        let generation = sessionsRefreshGeneration
        loadingSessions = true
        defer { if sessionsRefreshGeneration == generation { loadingSessions = false } }
        do {
            async let activeTask = api.sessions(q: "", archived: false)
            async let archivedTask = api.sessions(q: "", archived: true)
            let active = try await activeTask
            let all = try await archivedTask
            guard searchQuery.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            sessions = mergeList(active)
            archivedSessions = mergeList(all.filter { $0.isArchived })
            listError = nil
            if let sid = sessionId, let s = sessions.first(where: { $0.sessionId == sid }) {
                session = normalizeIncoming(s, existing: session)
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else if e.isTransport {
                if phase == .main, !conn.isOnline { listError = nil } else { listError = e.message }
            } else {
                listError = e.message
            }
        } catch {
            listError = error.localizedDescription
        }
    }

    func refreshSessionsSoon() {
        sessionsRefreshTask?.cancel()
        sessionsRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.refreshSessions()
        }
    }

    func search(_ query: String) async {
        searchQuery = query
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            await refreshSessions()
            return
        }
        do {
            let list = try await api.sessions(q: q)
            guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == q else { return }
            sessions = mergeList(list)
            listError = nil
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { listError = e.message }
        } catch {
            listError = error.localizedDescription
        }
    }

    // MARK: - session normalization / merging

    func normalizeIncoming(_ s: Session, existing: Session?) -> Session {
        var out = s
        if let existing {
            if out.canToggleAuto == nil { out.canToggleAuto = existing.canToggleAuto }
            if out.approvalPolicy == nil {
                out.approvalPolicy = existing.approvalPolicy
                out.policySource = existing.policySource
            }
        }
        if let me, (!me.followsHost || me.isReadOnly) {
            out.approvalPolicy = "ask"
            out.policySource = "forced-ask"
        }
        if out.canToggleAuto == nil, let me { out.canToggleAuto = me.canToggleAuto }
        return out
    }

    func mergeList(_ incoming: [Session]) -> [Session] {
        var known: [String: Session] = [:]
        for s in archivedSessions { known[s.sessionId] = s }
        for s in sessions { known[s.sessionId] = s }
        if let session { known[session.sessionId] = session }
        return sortSessionsForDisplay(incoming.map { normalizeIncoming($0, existing: known[$0.sessionId]) })
    }

    /// Pinned sessions lead their section; ties (and all unpinned rows) use recency.
    /// Ordering mirrors dsh's workspace tree (`sectionMembers`: blank, pinned, rest).
    func sortSessionsForDisplay(_ list: [Session]) -> [Session] {
        list.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.sessionId < b.sessionId
        }
    }

    func updateSessionEverywhere(_ s: Session) {
        if let idx = sessions.firstIndex(where: { $0.sessionId == s.sessionId }) { sessions[idx] = s }
        if let idx = archivedSessions.firstIndex(where: { $0.sessionId == s.sessionId }) { archivedSessions[idx] = s }
        if sessionId == s.sessionId { session = s }
    }

    func mergeSessionFrame(_ raw: Session) {
        let cur = (sessionId == raw.sessionId ? session : nil) ?? sessions.first(where: { $0.sessionId == raw.sessionId })
        let merged = normalizeIncoming(raw, existing: cur)
        if let idx = sessions.firstIndex(where: { $0.sessionId == raw.sessionId }) {
            if merged.isArchived { sessions.remove(at: idx) } else { sessions[idx] = merged }
        }
        if sessionId == raw.sessionId {
            var s = merged
            s.pendingApprovalCount = pendingApprovals.count
            s.pendingQuestionCount = pendingQuestions.filter { $0.sessionId == s.sessionId }.count
            session = s
            if let idx = sessions.firstIndex(where: { $0.sessionId == s.sessionId }) {
                sessions[idx] = s
            }
        }
    }

    // MARK: - sessions (open / close / load)

    func openSession(_ id: String) async {
        if let old = sessionId, old != id {
            wsSend(.object(["type": .string("unsubscribe"), "sessionId": .string(old)]))
        }
        if sessionId != id {
            events = []
            hasMoreEvents = false
            nextBeforeSeq = nil
            pendingApprovals = []
            resolved = [:]
            streamingText = ""
            streamingReasoning = ""
            streamActive = false
            diffMap = [:]
            diffsInfo = nil
            workspaceChanges = [:]
            timelineError = nil
        }
        sessionId = id
        mainTab = .chat
        missedCursor = nil
        session = sessions.first(where: { $0.sessionId == id }) ?? session
        if let s = session { session = normalizeIncoming(s, existing: s) }
        wsSend(.object(["type": .string("subscribe"), "sessionId": .string(id)]))
        await loadSession(mode: .replace)
        await refreshCommands()
    }

    func closeSession() {
        if let sid = sessionId {
            wsSend(.object(["type": .string("unsubscribe"), "sessionId": .string(sid)]))
        }
        sessionId = nil
        session = nil
        events = []
        hasMoreEvents = false
        nextBeforeSeq = nil
        pendingApprovals = []
        resolved = [:]
        diffMap = [:]
        diffsInfo = nil
        workspaceChanges = [:]
        streamingText = ""
        streamingReasoning = ""
        streamActive = false
        timelineError = nil
        mainTab = .chat
        refreshSessionsSoon()
    }

    enum LoadMode { case replace, merge }

    /// Number of whole user turns requested per history page.
    static let historyTurnsPerPage = 8

    func loadSession(mode: LoadMode) async {
        guard let sid = sessionId else { return }
        let started = Date().millisecondsSince1970
        if mode == .replace { loadingEvents = true }
        defer { if mode == .replace { loadingEvents = false } }
        do {
            let detail = try await api.sessionDetail(sid)
            guard sid == sessionId else { return }
            // Page by complete user turns, not raw events: tool-heavy turns can contain
            // hundreds of internal events and otherwise hide the user's question behind
            // "load older" pages that only add process details.
            let page = try await api.events(sid, limit: 200, turns: Self.historyTurnsPerPage)
            guard sid == sessionId else { return }
            applyEventsPage(page, replace: mode == .replace)
            let merged = normalizeIncoming(detail.session, existing: session)
            session = merged
            if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) { sessions[idx] = merged }
            let serverPending = detail.pendingApprovals ?? []
            if mode == .replace {
                pendingApprovals = serverPending.filter { !decisionsInFlight.contains($0.aid) }
                knownApprovalAids = Set(pendingApprovals.map { $0.aid })
            } else {
                let serverAids = Set(serverPending.map { $0.aid })
                let fresh = pendingApprovals.filter { !serverAids.contains($0.aid) && !resolved.keys.contains($0.aid) && ($0.createdAt ?? 0) > started }
                pendingApprovals = serverPending.filter { !decisionsInFlight.contains($0.aid) } + fresh
                knownApprovalAids = Set(pendingApprovals.map { $0.aid })
            }
            if var s = session, s.sessionId == sid { s.pendingApprovalCount = pendingApprovals.count; session = s }
            if let serverQuestions = detail.pendingQuestions {
                let ids = Set(serverQuestions.map { $0.qid })
                pendingQuestions = pendingQuestions.filter { $0.sessionId != sid || (!ids.contains($0.qid) && questionsInFlight.contains($0.qid)) } + serverQuestions
                syncPendingQuestionCounts()
            }
            timelineError = nil
            if (me?.permissions?.allowFiles ?? true), let d = try? await api.diffs(sid) {
                guard sid == sessionId else { return }
                diffsInfo = d
                var m: [String: DiffFileItem] = [:]
                for f in d.files { m[f.path] = f }
                diffMap = m
            }
            await loadWorkspaceChanges(sid)
            await refreshPermissionCatalog()
            await refreshQuestions(sid)
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return
            }
            guard sid == sessionId else { return }
            if mode == .replace { timelineError = errorText(e, action: L10n.t("加载会话")) }
        } catch {
            if sid == sessionId, mode == .replace { timelineError = error.localizedDescription }
        }
    }

    /// Fetch dsh's per-turn `workspace/changes` summaries for the loaded event window.
    /// The visible event only carries its turn; the host-side summary is keyed by its seq.
    func loadWorkspaceChanges(_ sid: String) async {
        guard let res = try? await api.workspaceChanges(sid) else { return }
        guard sid == sessionId else { return }
        // dsh keeps the latest announcement per turn (earlier ones are superseded).
        var latestByTurn: [Int: WorkspaceChangesSummary] = [:]
        for c in res.changes ?? [] where c.files.count > 0 || (c.total ?? 0) > 0 {
            if let old = latestByTurn[c.turn], old.seq > c.seq { continue }
            latestByTurn[c.turn] = c
        }
        var bySeq: [Int: WorkspaceChangesSummary] = [:]
        for c in latestByTurn.values { bySeq[c.seq] = c }
        workspaceChanges = bySeq
    }

    func applyEventsPage(_ page: EventsPage, replace: Bool) {
        let visible = page.events.filter(TimelineBuilder.isRenderableEvent)
        if replace {
            events = visible.sorted { $0.seq < $1.seq }
        } else {
            let existing = Set(events.map { $0.seq })
            let incoming = visible.filter { !existing.contains($0.seq) }
            if !incoming.isEmpty {
                events.append(contentsOf: incoming)
                events.sort { $0.seq < $1.seq }
            }
        }
        hasMoreEvents = (page.hasMore ?? false) && page.nextBeforeSeq != nil
        nextBeforeSeq = page.nextBeforeSeq
    }

    func loadOlderEvents() async {
        guard let sid = sessionId, let before = nextBeforeSeq, hasMoreEvents, !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await api.events(sid, beforeSeq: before, limit: 200, turns: Self.historyTurnsPerPage)
            guard sid == sessionId else { return }
            let existing = Set(events.map { $0.seq })
            let merged = events + page.events.filter { TimelineBuilder.isRenderableEvent($0) && !existing.contains($0.seq) }
            events = merged.sorted { $0.seq < $1.seq }
            hasMoreEvents = (page.hasMore ?? false) && page.nextBeforeSeq != nil
            nextBeforeSeq = page.nextBeforeSeq
            // Older turns can carry their own workspace/changes cards; refresh the per-turn
            // summaries so collapsed "本轮改动" rows are available after loading history.
            await loadWorkspaceChanges(sid)
        } catch {
            toast(L10n.f("加载更早历史失败：%@", "\(errorText(error, action: L10n.t("加载历史")))"), tone: .red)
        }
    }

    // MARK: - composer actions

    func send(text: String, attachments: [PendingAttachment] = []) async {
        guard let sid = sessionId else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        let wasRunning = session?.isRunning ?? false
        let mode = wasRunning ? AppSettings.shared.busyEnter.rawValue : "queue"
        sending = true
        defer { sending = false }
        do {
            let res = try await api.input(sid, text: trimmed, mode: mode, attachments: attachments)
            if let s = res.session {
                let merged = normalizeIncoming(s, existing: session)
                updateSessionEverywhere(merged)
                if sessionId == sid { session = merged }
            }
            if mode == "steer" {
                toast(L10n.t("已插话 · 模型会在当前步骤后收到"), tone: .accent)
            } else if wasRunning {
                toast(L10n.t("已排队 · 当前轮结束后发送"), tone: .accent)
            } else if var s = session, !s.isRunning {
                s.running = true
                session = s
                if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) { sessions[idx].running = true }
            }
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { toast(L10n.f("发送失败 · %@", "\(errorText(e, action: L10n.t("发送")))"), tone: .red) }
        } catch {
            toast(L10n.f("发送失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func stopTurn() async {
        guard let sid = sessionId else { return }
        do {
            _ = try await api.cancel(sid)
            toast(L10n.t("已请求停止"), tone: .amber)
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { toast(L10n.f("停止失败 · %@", "\(errorText(e, action: L10n.t("停止")))"), tone: .red) }
        } catch {
            toast(L10n.f("停止失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    // MARK: - approvals

    func decide(_ approval: Approval, decision: String) async {
        let sid = sessionId ?? approval.sessionId
        guard !decisionsInFlight.contains(approval.aid) else { return }
        decisionsInFlight.insert(approval.aid)
        defer { decisionsInFlight.remove(approval.aid) }
        do {
            let res = try await api.decide(sid, aid: approval.aid, decision: decision)
            let effDecision = res.decision ?? decision
            let r = ResolvedApproval(aid: approval.aid,
                                     sessionId: sid,
                                     callId: approval.callId,
                                     tool: approval.tool,
                                     decision: effDecision,
                                     outcome: res.outcome,
                                     by: res.by,
                                     alreadyDecided: res.alreadyDecided ?? false,
                                     at: Date().millisecondsSince1970)
            applyResolved(r, sid: sid)
            if let s = res.session {
                let merged = normalizeIncoming(s, existing: session)
                if sessionId == sid { session = merged }
                updateSessionEverywhere(merged)
            }
            if res.alreadyDecided == true {
                toast(L10n.t("该确认已处理过（幂等，未重复执行）"), tone: .neutral)
            } else {
                switch decision {
                case "allow": toast(L10n.t("已允许一次"), tone: .green)
                case "deny": toast(L10n.t("已拒绝"), tone: .red)
                case "allow_session": toast(L10n.t("已允许本次会话 · 后续工具不再逐次提醒"), tone: .amber)
                default: break
                }
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return
            }
            if e.code == "APPROVAL_NOT_FOUND" {
                pendingApprovals.removeAll { $0.aid == approval.aid }
                resolved[approval.aid] = ResolvedApproval(aid: approval.aid,
                                                          sessionId: sid,
                                                          callId: approval.callId,
                                                          tool: approval.tool,
                                                          decision: "cancelled",
                                                          outcome: "cancelled",
                                                          by: "host",
                                                          at: Date().millisecondsSince1970)
                if var s = session, s.sessionId == sid { s.pendingApprovalCount = pendingApprovals.count; session = s }
                toast(L10n.t("该确认已在桌面端处理或已过期"), tone: .amber)
            } else {
                toast(L10n.f("审批失败 · %@", "\(errorText(e, action: L10n.t("审批")))"), tone: .red)
            }
        } catch {
            toast(L10n.f("审批失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    /// Approval action coming from a lock-screen notification button. It may refer to a
    /// session that is not currently open (or the app may just have been woken by it), so
    /// it works from the sid/aid in the notification payload and resolves by host response.
    func decideFromNotification(sessionId sid: String, aid: String, decision: String) async {
        guard !sid.isEmpty, !aid.isEmpty, !decisionsInFlight.contains(aid) else { return }
        decisionsInFlight.insert(aid)
        defer { decisionsInFlight.remove(aid) }
        let known = pendingApprovals.first(where: { $0.aid == aid })
        let prior = resolved[aid]
        do {
            let res = try await api.decide(sid, aid: aid, decision: decision)
            let effDecision = res.decision ?? decision
            let r = ResolvedApproval(aid: aid,
                                     sessionId: sid,
                                     callId: prior?.callId ?? known?.callId,
                                     tool: prior?.tool ?? known?.tool,
                                     decision: effDecision,
                                     outcome: res.outcome,
                                     by: res.by,
                                     alreadyDecided: res.alreadyDecided ?? false,
                                     at: Date().millisecondsSince1970)
            applyResolved(r, sid: sid)
            if let s = res.session {
                let merged = normalizeIncoming(s, existing: sessionId == sid ? session : nil)
                if sessionId == sid { session = merged }
                updateSessionEverywhere(merged)
            }
            if res.alreadyDecided == true {
                toast(L10n.t("该确认已处理过（幂等，未重复执行）"), tone: .neutral)
            } else {
                switch decision {
                case "allow": toast(L10n.t("已允许一次"), tone: .green)
                case "deny": toast(L10n.t("已拒绝"), tone: .red)
                case "allow_session": toast(L10n.t("已允许本次会话 · 后续工具不再逐次提醒"), tone: .amber)
                default: break
                }
            }
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return
            }
            if e.code == "APPROVAL_NOT_FOUND" {
                pendingApprovals.removeAll { $0.aid == aid }
                resolved[aid] = ResolvedApproval(aid: aid, sessionId: sid, callId: prior?.callId ?? known?.callId,
                                                 tool: prior?.tool ?? known?.tool, decision: "cancelled", outcome: "cancelled",
                                                 by: "host", at: Date().millisecondsSince1970)
                if var s = session, s.sessionId == sid { s.pendingApprovalCount = pendingApprovals.count; session = s }
                toast(L10n.t("该确认已在桌面端处理或已过期"), tone: .amber)
            } else {
                toast(L10n.f("审批失败 · %@", "\(errorText(e, action: L10n.t("审批")))"), tone: .red)
            }
        } catch {
            toast(L10n.f("审批失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    // MARK: - permission presets (dsh /permission)

    /// Load dsh's live permission catalog (same options as the desktop composer selector).
    func refreshPermissionCatalog() async {
        guard let cat = try? await api.permissionPresets() else { return }
        permissionCatalog = cat.options.isEmpty ? nil : cat
    }

    /// Switch the current session to a dsh permission preset via the host's own
    /// `permissionPresets.setPreset` path (the phone equivalent of `/permission <preset>`).
    @discardableResult
    func setPermissionPreset(_ preset: String) async -> Bool {
        guard let sid = sessionId, !sid.isEmpty else { return false }
        guard canChangePermission else {
            toast(L10n.t("桌面端未允许切换权限"), tone: .amber)
            return false
        }
        guard !permissionBusy else { return false }
        permissionBusy = true
        defer { permissionBusy = false }
        do {
            let res = try await api.setPermissionPreset(sid, preset: preset)
            if let updated = res.session {
                let merged = normalizeIncoming(updated, existing: session)
                updateSessionEverywhere(merged)
            } else if var cur = session {
                cur.permissionPreset = res.currentValue ?? preset
                updateSessionEverywhere(cur)
            }
            let label = permissionLabel(for: res.currentValue ?? res.session?.permissionPreset ?? preset)
            toast(L10n.f("已切换权限 · %@", label), tone: .green)
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return false
            }
            switch e.code {
            case "PERMISSION_PRESET_FORBIDDEN":
                toast(L10n.t("切换失败 · 桌面端未允许切换权限"), tone: .red)
            case "PERMISSION_UNSUPPORTED":
                toast(L10n.t("切换失败 · 当前宿主不支持该权限预设"), tone: .red)
            default:
                toast(L10n.f("切换权限失败 · %@", errorText(e, action: L10n.t("切换权限"))), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("切换权限失败 · %@", error.localizedDescription), tone: .red)
            return false
        }
    }

    // MARK: - session management

    /// First screen after launch/pairing shows the most recent (non-archived) session content.
    func openLatestSessionIfNeeded() async {
        guard sessionId == nil, let latest = sessions.first(where: { !$0.isArchived }) else { return }
        await openSession(latest.sessionId)
    }

    /// Change the model used by the next turn of the current session via `POST /sessions/:id/model`.
    @discardableResult
    func setModel(provider: String, model: String, reasoningEffort: String? = nil) async -> Bool {
        guard let sid = sessionId, !sid.isEmpty else { return false }
        if isReadOnly || !(me?.permissions?.allowInput ?? true) {
            toast(L10n.t("只读模式 · 仅可查看"), tone: .amber)
            return false
        }
        guard !modelBusy else { return false }
        modelBusy = true
        defer { modelBusy = false }
        do {
            let res = try await api.setSessionModel(sid, provider: provider, model: model, reasoningEffort: reasoningEffort)
            let selected = res.selected ?? SessionModel(provider: provider, model: model, reasoningEffort: reasoningEffort)
            if let s = res.session {
                let merged = normalizeIncoming(s, existing: session)
                updateSessionEverywhere(merged)
                session = merged
            } else if var cur = session {
                cur.model = selected
                updateSessionEverywhere(cur)
                session = cur
            }
            store.lastModelKey = "\(provider)/\(model)"
            toast(L10n.f("已切换模型 · %@", modelDisplayName(provider: selected.provider, model: selected.model)), tone: .green)
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else {
                toast(L10n.f("切换模型失败 · %@", "\(errorText(e, action: L10n.t("切换模型")))"), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("切换模型失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }

    func createSessionAndOpen(text: String, workspaceId: String?, model: SessionModel?) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let res = try await api.createSession(text: trimmed, workspaceId: workspaceId, model: model)
            let s = normalizeIncoming(res.session, existing: nil)
            sessions.removeAll { $0.sessionId == s.sessionId }
            sessions.insert(s, at: 0)
            if let workspaceId, !workspaceId.isEmpty { store.lastWorkspaceId = workspaceId }
            if let model { store.lastModelKey = "\(model.provider)/\(model.model)" }
            await openSession(s.sessionId)
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else if e.code == "NO_WORKSPACE" {
                toast(L10n.t("主机上没有可用工作区 · 请先在桌面端打开一个项目"), tone: .red)
            } else {
                toast(L10n.f("新建会话失败 · %@", "\(errorText(e, action: L10n.t("新建会话")))"), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("新建会话失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }

    /// Pin/unpin through dsh's persisted registry-global pin set. The host exposes the
    /// result on `Session.pinned`; the list (recent + workspace drawer) leads pinned rows
    /// with a pin marker. Archived sessions are rejected by the host and keep no pin.
    @discardableResult
    func setSessionPinned(_ sid: String, pinned: Bool) async -> Bool {
        do {
            let res = try await api.pinSession(sid, pinned: pinned)
            let actual = res.pinned ?? pinned
            if var s = session(by: sid) {
                s.pinned = actual
                updateSessionEverywhere(s)
            }
            sessions = sortSessionsForDisplay(sessions)
            archivedSessions = sortSessionsForDisplay(archivedSessions)
            toast(actual ? L10n.t("已置顶") : L10n.t("已取消置顶"), tone: .green)
            await refreshSessions()
            return true
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else {
                toast(L10n.f("%@失败 · %@", "\(pinned ? L10n.t("置顶") : L10n.t("取消置顶"))", "\(errorText(e, action: pinned ? L10n.t("置顶") : L10n.t("取消置顶")))"), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("%@失败 · %@", "\(pinned ? L10n.t("置顶") : L10n.t("取消置顶"))", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }

    func renameSession(_ sid: String, title: String) async -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            toast(L10n.t("标题不能为空"), tone: .amber)
            return false
        }
        do {
            let s = try await api.renameSession(sid, title: t)
            let existing = session(by: sid)
            let merged = normalizeIncoming(s, existing: existing)
            updateSessionEverywhere(merged)
            if sessionId == sid { session = merged }
            toast(L10n.t("已重命名"), tone: .green)
            return true
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { toast(L10n.f("重命名失败 · %@", "\(errorText(e, action: L10n.t("重命名")))"), tone: .red) }
            return false
        } catch {
            toast(L10n.f("重命名失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }

    func archiveSession(_ sid: String, archived: Bool) async {
        let existing = session(by: sid)
        do {
            _ = try await api.archiveSession(sid, archived: archived)
            if archived {
                if let s = existing {
                    var m = s
                    m.archived = true
                    sessions.removeAll { $0.sessionId == sid }
                    archivedSessions.removeAll { $0.sessionId == sid }
                    archivedSessions.insert(m, at: 0)
                }
            } else if var s = existing {
                s.archived = false
                archivedSessions.removeAll { $0.sessionId == sid }
                sessions.removeAll { $0.sessionId == sid }
                sessions.insert(s, at: 0)
            }
            toast(archived ? L10n.t("已归档 · 可在「已归档」中恢复") : L10n.t("已恢复会话"), tone: .green)
            await refreshSessions()
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true) }
            else { toast(L10n.f("%@失败 · %@", "\(archived ? L10n.t("归档") : L10n.t("恢复"))", "\(errorText(e, action: archived ? L10n.t("归档") : L10n.t("恢复")))"), tone: .red) }
        } catch {
            toast(L10n.f("操作失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func loadArchived() async {
        if let list = try? await api.sessions(q: "", archived: true) {
            archivedSessions = mergeList(list.filter { $0.isArchived })
        }
    }
}
