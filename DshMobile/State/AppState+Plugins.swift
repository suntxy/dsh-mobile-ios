import Foundation

// Plugin management through dsh-plugin-manager (bundles list, enable/disable, inspect,
// install). Opening a bundle switch persists the profile change on the host; installs
// run the host's pnpm flow and may take a while.
extension AppState {
    func refreshPlugins(silent: Bool = false) async {
        if loadingPlugins { return }
        if !silent { loadingPlugins = true }
        defer { if !silent { loadingPlugins = false } }
        do {
            let res = try await api.plugins()
            plugins = res.plugins ?? []
            pluginsAvailable = res.available ?? true
            pluginsError = nil
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else if e.code == "PLUGINS_UNSUPPORTED" {
                pluginsAvailable = false
                plugins = []
                pluginsError = e.message
            } else {
                pluginsError = errorText(e, action: L10n.t("加载插件"))
                if plugins.isEmpty, pluginsAvailable == nil { pluginsAvailable = false }
            }
        } catch {
            pluginsError = error.localizedDescription
            if plugins.isEmpty, pluginsAvailable == nil { pluginsAvailable = false }
        }
    }

    /// Toggle one bundle. An on-demand official bundle that is not downloaded yet is
    /// installed via `installPlugin(installTarget.spec)` (same flow as DSH's Plugins page);
    /// everything else uses `setBundleEnabled`.
    @discardableResult
    func setPluginEnabled(_ plugin: PluginBundle, enabled: Bool) async -> Bool {
        guard !pluginBusy.contains(plugin.name) else { return false }
        pluginBusy.insert(plugin.name)
        defer { pluginBusy.remove(plugin.name) }
        let lang = AppSettings.shared.effectiveLanguageCode
        let title = plugin.displayTitle(lang: lang)
        do {
            let env: PluginChangeEnvelope
            if enabled, !plugin.isInstalled, plugin.needsDownload, let target = plugin.installTarget, !target.spec.isEmpty {
                env = try await api.installPlugin(target.spec)
            } else {
                env = try await api.setPluginEnabled(plugin.name, enabled: enabled)
            }
            let result = env.result
            await refreshPlugins(silent: true)
            if let result, result.application == "failed" {
                toast(L10n.f("操作失败 · %@", pluginChangeErrorText(result)), tone: .red)
                return false
            }
            switch result?.application {
            case "restart-required":
                toast(L10n.f("已保存「%@」，重启 dsh 后生效", title), tone: .amber)
            case "overridden":
                toast(L10n.f("已保存「%@」，但被更高优先级配置覆盖", title), tone: .amber)
            default:
                toast(enabled ? L10n.f("已启用「%@」", title) : L10n.f("已停用「%@」", title), tone: .green)
            }
            return true
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            } else {
                toast(L10n.f("操作失败 · %@", errorText(e, action: L10n.t("修改插件"))), tone: .red)
            }
            return false
        } catch {
            toast(L10n.f("操作失败 · %@", error.localizedDescription), tone: .red)
            return false
        }
    }

    /// Read what an install spec names (npm package, git address, tarball, local path)
    /// without changing the profile. Returns the inspection plus a user-facing refusal.
    func inspectPlugin(_ spec: String) async -> (PluginInspection?, String?) {
        do {
            let env = try await api.inspectPlugin(spec)
            guard let inspection = env.inspection else {
                return (nil, L10n.t("宿主没有返回插件信息"))
            }
            if inspection.status == "accepted" { return (inspection, nil) }
            return (inspection, pluginInspectErrorText(inspection))
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            }
            return (nil, errorText(e, action: L10n.t("检查插件")))
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// Install and (by default) enable a new bundle via the host's plugin manager.
    /// Returns the result plus a user-facing error when the install failed.
    @discardableResult
    func installPlugin(_ spec: String) async -> (PluginChangeResult?, String?) {
        guard !pluginInstallBusy else { return (nil, L10n.t("正在安装另一个插件，请稍候")) }
        pluginInstallBusy = true
        defer { pluginInstallBusy = false }
        do {
            let env = try await api.installPlugin(spec)
            let result = env.result
            await refreshPlugins(silent: true)
            if let result, result.application == "failed" {
                return (result, pluginChangeErrorText(result))
            }
            let title = result?.bundle ?? spec
            switch result?.application {
            case "restart-required":
                toast(L10n.f("已安装「%@」，重启 dsh 后生效", title), tone: .amber)
            case "cancelled":
                toast(L10n.t("已取消安装"), tone: .amber)
            default:
                toast(L10n.f("已安装并启用「%@」", title), tone: .green)
            }
            return (result, nil)
        } catch let e as APIError {
            if e.isUnauthorized {
                signOut(message: L10n.t("设备已被吊销或令牌已失效，请重新配对"), toPairing: true)
            }
            return (nil, errorText(e, action: L10n.t("安装插件")))
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    func pluginChangeErrorText(_ result: PluginChangeResult?) -> String {
        guard let result else { return L10n.t("宿主没有返回安装结果") }
        if let pending = result.pendingBuilds, !pending.isEmpty {
            return L10n.f("插件包含需要批准的安装脚本（%@），请先在桌面端批准后重试", pending.joined(separator: "、"))
        }
        guard let err = result.error else { return L10n.t("操作未成功") }
        switch err.code {
        case "management-required": return L10n.t("该插件由 DSH 管理，手机端不能切换")
        case "unaddressable": return L10n.t("当前配置中无法定位此插件")
        case "unknown-plugin": return L10n.t("未找到要操作的插件")
        case "invalid-spec": return L10n.t("插件名称或地址格式不正确")
        case "already-installed": return L10n.t("该插件已安装；如需升级请先在桌面端处理")
        case "ambiguous-install": return L10n.t("安装目标不明确，请填写更完整的包名或地址")
        case "not-bundle": return L10n.t("该包没有声明 dsh 插件清单，不能作为插件安装")
        case "not-removable": return L10n.t("该插件不能通过手机移除或切换")
        case "stop-profile": return L10n.t("该插件正在被当前会话使用，请先停止相关会话")
        case "bundle-in-use": return L10n.t("该插件仍在使用中，请稍后重试")
        case "stale-approval": return L10n.t("构建脚本授权已过期，请重试安装")
        case "incompatible-version": return L10n.t("插件与当前 DSH 版本不兼容")
        case "unsupported-platform": return L10n.t("插件不支持当前宿主的操作系统")
        case "unexpected-package": return L10n.t("安装结果与预期包不符，宿主的更改已回滚")
        default:
            let d = (err.diagnostic ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return d.isEmpty ? L10n.t("插件操作失败") : String(d.prefix(300))
        }
    }

    func pluginInspectErrorText(_ inspection: PluginInspection) -> String {
        switch inspection.problem {
        case "invalid-spec": return L10n.t("插件名称或地址格式不正确")
        case "already-installed": return L10n.t("该插件已经安装")
        case "not-found": return L10n.t("未找到该插件包，请检查名称或版本")
        case "not-a-package": return L10n.t("这不是有效的插件包")
        case "not-a-bundle": return L10n.t("该包没有声明 dsh 插件清单，不能作为插件安装")
        case "network": return L10n.t("无法连接插件仓库，请检查宿主网络或代理")
        default:
            let r = (inspection.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return r.isEmpty ? L10n.t("无法读取插件信息") : String(r.prefix(300))
        }
    }
}
