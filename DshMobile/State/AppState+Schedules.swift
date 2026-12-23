import Foundation

// Scheduled tasks (dsh-schedule service).
extension AppState {
    // MARK: - schedules

    func refreshSchedules() async {
        loadingSchedules = true
        defer { loadingSchedules = false }
        do {
            let res = try await api.schedules()
            schedules = res.items
            schedulesAvailable = res.available ?? true
            schedulesError = nil
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else if e.isNotFound {
                schedulesAvailable = false
                schedulesError = L10n.t("当前网关不支持定时任务 · 请更新 dsh-mobile-gateway 插件")
            } else {
                schedulesError = errorText(e, action: L10n.t("加载定时任务"))
            }
        } catch {
            schedulesError = error.localizedDescription
        }
    }

    func isScheduleBusy(_ id: String) -> Bool { scheduleBusy.contains(id) }

    /// Historical deliveries across all scheduled tasks (Results tab), newest first.
    func refreshScheduleResults() async {
        guard !loadingScheduleResults else { return }
        loadingScheduleResults = true
        defer { loadingScheduleResults = false }
        do {
            let res = try await api.scheduleResults()
            scheduleResults = res.items ?? []
            scheduleResultsTotal = res.total ?? scheduleResults.count
            scheduleResultsAvailable = res.available ?? true
            scheduleResultsError = nil
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else if e.isNotFound {
                scheduleResultsAvailable = false
                scheduleResults = []
                scheduleResultsError = L10n.t("当前网关不支持查看定时任务结果 · 请更新 dsh-mobile-gateway 插件")
            } else {
                scheduleResultsError = errorText(e, action: L10n.t("加载定时任务结果"))
            }
        } catch {
            scheduleResultsError = error.localizedDescription
        }
    }

    func markScheduleBusy(_ id: String) { scheduleBusy.insert(id) }
    func clearScheduleBusy(_ id: String) { scheduleBusy.remove(id) }

    func runSchedule(_ entry: ScheduleEntry) async {
        guard !scheduleBusy.contains(entry.id) else { return }
        markScheduleBusy(entry.id)
        defer { clearScheduleBusy(entry.id) }
        do {
            let res = try await api.runSchedule(entry.id)
            if let updated = res.schedule {
                if let idx = schedules.firstIndex(where: { $0.id == updated.id }) { schedules[idx] = updated }
            }
            toast(L10n.f("已立即运行 · %@", "\(entry.displayTitle)"), tone: .green)
            await refreshSchedules()
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true) }
            else { toast(L10n.f("运行失败 · %@", "\(errorText(e, action: L10n.t("立即运行")))"), tone: .red) }
        } catch {
            toast(L10n.f("运行失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func toggleSchedule(_ entry: ScheduleEntry) async {
        guard !entry.isEnded, !scheduleBusy.contains(entry.id) else { return }
        let next = !entry.isActive
        markScheduleBusy(entry.id)
        defer { clearScheduleBusy(entry.id) }
        do {
            let res = try await api.setScheduleActive(entry.id, active: next)
            if let updated = res.schedule {
                if let idx = schedules.firstIndex(where: { $0.id == updated.id }) { schedules[idx] = updated }
            } else if let idx = schedules.firstIndex(where: { $0.id == entry.id }) {
                schedules[idx].status = next ? "active" : "paused"
            }
            toast(next ? L10n.t("已恢复定时任务") : L10n.t("已暂停定时任务"), tone: .green)
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true) }
            else { toast(L10n.f("操作失败 · %@", "\(errorText(e, action: L10n.t("切换定时任务")))"), tone: .red) }
        } catch {
            toast(L10n.f("操作失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func deleteSchedule(_ entry: ScheduleEntry) async {
        guard !scheduleBusy.contains(entry.id) else { return }
        markScheduleBusy(entry.id)
        defer { clearScheduleBusy(entry.id) }
        do {
            _ = try await api.deleteSchedule(entry.id)
            schedules.removeAll { $0.id == entry.id }
            toast(L10n.t("已删除定时任务"), tone: .green)
        } catch let e as APIError {
            if e.isUnauthorized { signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true) }
            else { toast(L10n.f("删除失败 · %@", "\(errorText(e, action: L10n.t("删除定时任务")))"), tone: .red) }
        } catch {
            toast(L10n.f("删除失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    // MARK: - create / edit (phone form → host schedule.create / schedule.edit)

    @discardableResult
    func createSchedule(_ draft: ScheduleDraft) async -> Bool {
        do {
            let res = try await api.createSchedule(draft.payload(workspaces: workspaces))
            if let s = res.schedule {
                if let idx = schedules.firstIndex(where: { $0.id == s.id }) { schedules[idx] = s } else { schedules.append(s) }
                schedulesAvailable = true
            }
            toast(L10n.t("已创建定时任务"), tone: .green)
            await refreshSchedules()
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else {
                toast(L10n.f("创建失败 · %@", "\(errorText(e, action: L10n.t("创建定时任务")))"), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("创建失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }

    @discardableResult
    func updateSchedule(_ entry: ScheduleEntry, draft: ScheduleDraft) async -> Bool {
        do {
            let res = try await api.updateSchedule(entry.id, payload: draft.payload(workspaces: workspaces))
            if let s = res.schedule {
                if let idx = schedules.firstIndex(where: { $0.id == s.id }) { schedules[idx] = s } else { schedules.append(s) }
            }
            toast(L10n.t("已保存定时任务"), tone: .green)
            await refreshSchedules()
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
            } else if e.code == "SCHEDULE_CONFLICT" {
                toast(L10n.t("定时任务已在其它端修改，已刷新列表 · 请重试"), tone: .amber)
                await refreshSchedules()
            } else {
                toast(L10n.f("保存失败 · %@", "\(errorText(e, action: L10n.t("保存定时任务")))"), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("保存失败 · %@", "\(error.localizedDescription)"), tone: .red)
            return false
        }
    }
}
