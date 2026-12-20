import Foundation

// Paired devices and host overview used by Settings.
extension AppState {
    // MARK: - devices / settings

    func refreshDevices() async {
        do {
            let res = try await api.devices()
            devices = res.devices
        } catch let e as APIError where e.isUnauthorized {
            signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
        } catch { /* ignore */ }
    }

    func renameThisDevice(_ name: String) async {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            toast(L10n.t("设备名称不能为空"), tone: .amber)
            return
        }
        do {
            let m = try await api.renameMe(name: clean)
            me = m
            store.deviceName = clean
            toast(L10n.t("设备名称已更新"), tone: .green)
            await refreshDevices()
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else {
                toast(L10n.f("改名失败 · %@", "\(errorText(e, action: L10n.t("改名")))"), tone: .red)
            }
        } catch {
            toast(L10n.f("改名失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func revoke(_ device: DeviceInfo) async {
        do {
            _ = try await api.revokeDevice(deviceId: device.deviceId)
            toast(L10n.f("已吊销「%@」", "\(device.displayName)"), tone: .green)
            await refreshDevices()
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
                return
            }
            if e.code == "CANNOT_REVOKE_SELF" {
                toast(L10n.t("不能在设备列表中吊销当前设备，请用「解除配对」"), tone: .amber)
            } else {
                toast(L10n.f("吊销失败 · %@", "\(errorText(e, action: L10n.t("吊销")))"), tone: .red)
            }
        } catch {
            toast(L10n.f("吊销失败 · %@", "\(error.localizedDescription)"), tone: .red)
        }
    }

    func refreshOverview() async {
        if let o = try? await api.overview() { overview = o }
    }
}
