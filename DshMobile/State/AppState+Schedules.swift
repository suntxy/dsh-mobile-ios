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
}
