import Foundation

// MARK: - Host-backed default settings for future sessions (dsh General → Session preferences)

extension AppState {
    /// Default preset shown for new sessions. Comes from the live host catalog's
    /// `defaultPreset` (never `auto`; auto review cannot be a default).
    var defaultPermissionValue: String {
        permissionCatalog?.defaultPreset ?? ""
    }

    var defaultPermissionLabel: String {
        let value = defaultPermissionValue
        return value.isEmpty ? L10n.t("未知") : permissionLabel(for: value)
    }

    /// Presets dsh allows as the new-session default (base presets only; no experimental auto).
    var defaultPermissionOptions: [PermissionPresetOption] {
        permissionCatalog?.defaultOptions ?? []
    }

    /// Local edit grant mirrors dsh's General settings availability: the desktop must allow
    /// this device to switch permission presets and input must not be disabled/read-only.
    var canSetDefaultPermission: Bool {
        canSetDefaultModel && (me?.canToggleAuto ?? false)
    }

    var canSetDefaultModel: Bool {
        !isReadOnly && (me?.permissions?.allowInput ?? false)
    }

    /// The host default model for future sessions (`agentDefaultModel.currentSelection` from
    /// `/overview`), falling back to the model catalog default. This is separate from the
    /// current session's selected model.
    var defaultModelSelection: SessionModel? {
        if let m = overview?.model, !m.model.isEmpty { return m }
        if let d = models?.default, !d.model.isEmpty { return d }
        return nil
    }

    var defaultModelLabel: String {
        guard let m = defaultModelSelection, !m.model.isEmpty else { return L10n.t("默认模型") }
        return modelDisplayName(provider: m.provider, model: m.model)
    }

    /// Persist the host's new-session default permission preset. Applies only to sessions
    /// created after this write; the current session's own selector is unchanged.
    @discardableResult
    func setDefaultPermissionPreset(_ preset: String) async -> Bool {
        guard canSetDefaultPermission else {
            toast(L10n.t("桌面端未允许修改默认权限"), tone: .amber)
            return false
        }
        guard !defaultsBusy else { return false }
        guard let cat = permissionCatalog, cat.defaultOptions?.contains(where: { $0.value == preset }) == true else {
            toast(L10n.t("该权限预设不能设为新会话默认"), tone: .amber)
            return false
        }
        defaultsBusy = true
        defer { defaultsBusy = false }
        do {
            let res = try await api.setDefaultPermissionPreset(preset)
            let saved = res.defaultPreset ?? preset
            if var updated = permissionCatalog {
                updated.defaultPreset = saved
                permissionCatalog = updated
            }
            toast(L10n.f("新会话默认权限已设为 %@", permissionLabel(for: saved)), tone: .green)
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return false
            }
            switch e.code {
            case "PERMISSION_PRESET_FORBIDDEN":
                toast(L10n.t("修改失败 · 桌面端未允许修改默认权限"), tone: .red)
            case "SETTINGS_READONLY":
                toast(L10n.t("当前宿主设置为只读"), tone: .amber)
            case "SETTINGS_CONFLICT":
                toast(L10n.t("设置已被其它端修改，请刷新后重试"), tone: .amber)
            default:
                toast(L10n.f("修改默认权限失败 · %@", errorText(e, action: L10n.t("修改默认权限"))), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("修改默认权限失败 · %@", error.localizedDescription), tone: .red)
            return false
        }
    }

    /// Persist the host's new-session default model (`agentDefaultModel.saveSelection`).
    /// Clears the phone's remembered explicit model so the next Home submission follows
    /// this host default instead of silently pinning the old model.
    @discardableResult
    func setDefaultModel(provider: String, model: String, reasoningEffort: String? = nil) async -> Bool {
        guard canSetDefaultModel else {
            toast(L10n.t("当前设备权限不足，不能修改默认模型"), tone: .amber)
            return false
        }
        guard !defaultsBusy else { return false }
        defaultsBusy = true
        defer { defaultsBusy = false }
        do {
            let res = try await api.setDefaultModel(provider: provider, model: model, reasoningEffort: reasoningEffort)
            let selected = res.model ?? SessionModel(provider: provider, model: model, reasoningEffort: reasoningEffort)
            if var o = overview {
                o.model = selected
                overview = o
            }
            if var m = models {
                m.default = selected
                models = m
            }
            // Home's selectedModel prefers lastModelKey; clear it so the new default is used.
            store.lastModelKey = ""
            toast(L10n.f("新会话默认模型已设为 %@", modelDisplayName(provider: selected.provider, model: selected.model)), tone: .green)
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销，请重新配对"), toPairing: true)
                return false
            }
            switch e.code {
            case "MODEL_UNKNOWN", "MODEL_EFFORT_UNKNOWN", "SETTINGS_INVALID":
                toast(L10n.f("该模型不可设为默认 · %@", errorText(e, action: L10n.t("修改默认模型"))), tone: .red)
            case "SETTINGS_READONLY":
                toast(L10n.t("当前宿主设置为只读"), tone: .amber)
            case "SETTINGS_CONFLICT":
                toast(L10n.t("设置已被其它端修改，请刷新后重试"), tone: .amber)
            default:
                toast(L10n.f("修改默认模型失败 · %@", errorText(e, action: L10n.t("修改默认模型"))), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("修改默认模型失败 · %@", error.localizedDescription), tone: .red)
            return false
        }
    }

    /// Refresh the host default model display alongside the permission catalog when the
    /// settings pages open (overview.model carries agentDefaultModel.currentSelection).
    func refreshDefaultSettings() async {
        await refreshPermissionCatalog()
        await refreshOverview()
        if let m = try? await api.models() {
            models = m
            let overviewModel = overview?.model
            if let selected = overviewModel, !selected.model.isEmpty {
                models?.default = selected
            }
        }
    }
}
