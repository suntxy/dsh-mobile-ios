import SwiftUI

/// Settings → 插件：manage the dsh profile's plugin bundles (enable/disable a bundle,
/// install a new one through the host's plugin manager).
struct PluginsView: View {
    @EnvironmentObject var app: AppState
    let onBack: () -> Void
    @State private var showInstall = false
    @State private var pendingDownload: PluginBundle?

    private var lang: String { AppSettings.shared.effectiveLanguageCode }

    /// Hide core/infrastructure bundles (managed by DSH) and the mobile gateway itself:
    /// disabling the gateway from the phone would immediately cut off this connection.
    private var visiblePlugins: [PluginBundle] {
        app.plugins.filter { p in
            if p.isSelfGateway || p.isCoreManaged { return false }
            if p.isOfficial || p.isOptional { return true }
            return p.isInstalled || p.isEnabled || p.error != nil
        }
    }
    private var installedPlugins: [PluginBundle] {
        visiblePlugins.filter { $0.isInstalled && !$0.isOfficial }
            .sorted { ($0.isEnabled ? 0 : 1, $0.displayTitle(lang: lang)) < ($1.isEnabled ? 0 : 1, $1.displayTitle(lang: lang)) }
    }
    private var officialPlugins: [PluginBundle] {
        visiblePlugins.filter { $0.isOfficial }
            .sorted { ($0.isEnabled ? 0 : 1, $0.displayTitle(lang: lang)) < ($1.isEnabled ? 0 : 1, $1.displayTitle(lang: lang)) }
    }
    private var enabledCount: Int { visiblePlugins.filter(\.isEnabled).count }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if app.pluginsAvailable == false {
                        unsupportedCard
                    } else if app.loadingPlugins && app.plugins.isEmpty {
                        loadingHint
                    } else if let err = app.pluginsError, app.plugins.isEmpty {
                        ErrorBanner(text: err) { Task { await app.refreshPlugins() } }
                    } else if visiblePlugins.isEmpty {
                        EmptyHint(icon: "puzzlepiece.extension",
                                  title: L10n.t("还没有可管理的插件"),
                                  detail: L10n.t("点右上角安装，或在桌面端 dsh 的插件页添加"))
                    } else {
                        if let err = app.pluginsError {
                            ErrorBanner(text: err) { Task { await app.refreshPlugins() } }
                        }
                        summaryCard
                        if !installedPlugins.isEmpty {
                            SectionHeader(title: L10n.t("已安装插件"), trailing: L10n.f("%@ 个", "\(installedPlugins.count)"))
                            ForEach(installedPlugins) { pluginRow($0) }
                        }
                        if !officialPlugins.isEmpty {
                            SectionHeader(title: L10n.t("官方可选插件"), trailing: L10n.f("%@ 个", "\(officialPlugins.count)"))
                            ForEach(officialPlugins) { pluginRow($0) }
                        }
                        Text(L10n.t("官方可选插件随 DSH 提供；标有「需下载」的会在打开时由宿主安装。核心组件与手机连接网关由 DSH 管理，手机端不提供开关。"))
                            .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .refreshable { await app.refreshPlugins() }
        }
        .background(Palette.bg.ignoresSafeArea())
        .task { await app.refreshPlugins() }
        .sheet(isPresented: $showInstall) {
            PluginInstallSheet().environmentObject(app)
        }
        .confirmationDialog(L10n.t("下载并启用插件？"),
                            isPresented: Binding(get: { pendingDownload != nil }, set: { if !$0 { pendingDownload = nil } }),
                            titleVisibility: .visible) {
            if let p = pendingDownload {
                Button(L10n.f("安装并启用「%@」", p.displayTitle(lang: lang))) {
                    let target = p
                    pendingDownload = nil
                    Task { _ = await app.setPluginEnabled(target, enabled: true) }
                }
                Button(L10n.t("取消"), role: .cancel) { pendingDownload = nil }
            }
        } message: {
            if let p = pendingDownload {
                Text(L10n.f("宿主将下载 %@ 后启用该插件。", p.installTarget?.spec ?? p.name))
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(Font.dshScaled(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.accentInk)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Palette.surface2))
                    .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.t("返回"))
            .accessibilityIdentifier("plugins.back")

            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.t("插件")).font(Font.dshScaled(size: 18, weight: .semibold)).foregroundStyle(Palette.text)
                Text(L10n.t("管理 dsh 宿主的插件开关与安装"))
                    .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                Task { await app.refreshPlugins() }
            } label: {
                ZStack {
                    Circle().fill(Palette.surface2)
                    if app.loadingPlugins {
                        ProgressView().controlSize(.mini).tint(Palette.accentInk)
                    } else {
                        Image(systemName: "arrow.clockwise").font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                    }
                }
                .frame(width: 34, height: 34)
                .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .disabled(app.loadingPlugins)
            .accessibilityLabel(L10n.t("刷新插件"))
            .accessibilityIdentifier("plugins.refresh")
            Button {
                showInstall = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(Font.dshScaled(size: 11, weight: .bold))
                    Text(L10n.t("安装")).font(Font.dshScaled(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(Palette.onAccent)
                .padding(.horizontal, 11).frame(height: 34)
                .background(Capsule().fill(Palette.accent))
            }
            .buttonStyle(PressableStyle())
            .disabled(app.pluginsAvailable == false)
            .accessibilityLabel(L10n.t("安装新插件"))
            .accessibilityIdentifier("plugins.install")
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var summaryCard: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.accent.opacity(0.14)).frame(width: 38, height: 38)
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(Font.dshScaled(size: 16, weight: .semibold)).foregroundStyle(Palette.accentInk)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.f("%@ 个插件已启用", "\(enabledCount)"))
                    .font(Font.dshScaled(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                Text(L10n.t("开关会修改 dsh 宿主的插件配置并实时生效；安装由宿主 pnpm 执行，请只安装可信来源"))
                    .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
    }

    private var loadingHint: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Palette.accentInk)
            Text(L10n.t("正在加载插件…")).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 32)
    }

    private var unsupportedCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension")
                .font(Font.dshScaled(size: 26, weight: .light)).foregroundStyle(Palette.faint)
            Text(app.pluginsError ?? L10n.t("当前宿主不支持插件管理"))
                .font(Font.dshScaled(size: 13, weight: .medium)).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
            Text(L10n.t("需要 dsh 宿主提供 pluginManager 服务（dsh-plugin-manager）；请升级桌面端 dsh 或网关插件"))
                .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).multilineTextAlignment(.center)
            Button(L10n.t("重新检查")) { Task { await app.refreshPlugins() } }
                .font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                .accessibilityIdentifier("plugins.retry")
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28).padding(.horizontal, 12)
    }

    private func pluginRow(_ p: PluginBundle) -> some View {
        let busy = app.pluginBusy.contains(p.name)
        let title = p.displayTitle(lang: lang)
        let desc = p.displayDescription(lang: lang)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill((p.isOfficial ? Palette.purple : Palette.accent).opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: p.isOfficial ? "puzzlepiece.extension.fill" : "puzzlepiece.fill")
                        .font(Font.dshScaled(size: 14, weight: .semibold))
                        .foregroundStyle(p.isOfficial ? Palette.purple : Palette.accentInk)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(title).font(Font.dshScaled(size: 14, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2)
                        if let v = p.version, !v.isEmpty {
                            Text("v\(v)").font(Typo.mono(9.5)).foregroundStyle(Palette.faint).lineLimit(1)
                        }
                    }
                    if !desc.isEmpty {
                        Text(desc).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.muted)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 5) {
                        Pill(text: p.isEnabled ? L10n.t("已启用") : L10n.t("未启用"), tone: p.isEnabled ? .green : .neutral)
                        if p.needsDownload { Pill(text: L10n.t("需下载"), tone: .amber) }
                        if p.isOfficial { Pill(text: L10n.t("官方"), tone: .purple) }
                    }
                }
                Spacer(minLength: 4)
                if busy {
                    ProgressView().controlSize(.mini).frame(width: 42, height: 30)
                } else {
                    Toggle("", isOn: Binding(
                        get: { p.isEnabled },
                        set: { newValue in handleToggle(p, newValue) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Palette.accent)
                    .disabled(!p.canToggle)
                    .accessibilityIdentifier("plugins.toggle.\(p.name)")
                    .accessibilityLabel(L10n.f("%@：%@", title, p.isEnabled ? L10n.t("已启用") : L10n.t("未启用")))
                }
            }
            if let err = p.error {
                let msg = (err.diagnostic ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                Text(msg.isEmpty ? err.code : String(msg.prefix(220)))
                    .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if p.isCoreManaged {
                Text(L10n.t("由 DSH 管理，手机端不可切换"))
                    .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
    }

    private func handleToggle(_ p: PluginBundle, _ newValue: Bool) {
        if newValue && p.needsDownload {
            pendingDownload = p
            return
        }
        Task { _ = await app.setPluginEnabled(p, enabled: newValue) }
    }
}

/// Install dialog: read what a package spec names first (host `pluginManager.inspect`),
/// then run the host's pnpm-backed `installBundle` with the new bundle enabled.
struct PluginInstallSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var spec = ""
    @State private var inspection: PluginInspection?
    @State private var errorText: String?
    @State private var inspecting = false
    @State private var installing = false
    @FocusState private var specFocused: Bool

    private var trimmed: String { spec.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmit: Bool { !trimmed.isEmpty && !inspecting && !installing }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(L10n.t("插件包名或地址")).font(Font.dshScaled(size: 11.5, weight: .bold)).tracking(0.6).foregroundStyle(Palette.faint)
                        TextField(L10n.t("例如 dsh-plugin-foo 或 @scope/name@1.2.3"), text: $spec, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(Typo.mono(13))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .lineLimit(1...3)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 11).fill(Palette.surface2))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Palette.line, lineWidth: 0.8))
                            .disabled(inspecting || installing)
                            .focused($specFocused)
                            .accessibilityIdentifier("plugin.install.spec")
                        Text(L10n.t("支持 npm 包名（可带版本，如 @scope/name@1.2.3）、Git 仓库地址、tar 包或宿主可访问的绝对路径。"))
                            .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        inspect()
                    } label: {
                        HStack(spacing: 6) {
                            if inspecting { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
                            else { Image(systemName: "magnifyingglass").font(Font.dshScaled(size: 12, weight: .semibold)) }
                            Text(inspecting ? L10n.t("正在读取插件信息…") : L10n.t("检查插件")).font(Font.dshScaled(size: 13.5, weight: .semibold))
                        }
                        .foregroundStyle(canSubmit || inspecting ? Palette.accentInk : Palette.faint)
                        .frame(maxWidth: .infinity).frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 11).fill(Palette.accent.opacity(canSubmit || inspecting ? 0.16 : 0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Palette.accent.opacity(canSubmit ? 0.55 : 0.2), lineWidth: 0.9))
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("plugin.install.inspect")

                    if let err = errorText {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.red)
                            Text(err).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.red).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.red.opacity(0.09)))
                        .accessibilityIdentifier("plugin.install.error")
                    }

                    if let ins = inspection, ins.accepted {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.seal.fill").foregroundStyle(Palette.green)
                                Text(L10n.t("检查通过 · 可安装")).font(Font.dshScaled(size: 12.5, weight: .semibold)).foregroundStyle(Palette.green)
                            }
                            Text(ins.name ?? trimmed).font(Font.dshScaled(size: 14, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2)
                            if let v = ins.version, !v.isEmpty { Text("v\(v)").font(Typo.mono(11)).foregroundStyle(Palette.muted) }
                            if let d = ins.description, !d.isEmpty {
                                Text(d).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.muted).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                            }
                            if ins.bundle == false {
                                Label(L10n.t("该包可能未声明 dsh 插件清单，安装可能失败"), systemImage: "exclamationmark.triangle.fill")
                                    .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.amber)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.green.opacity(0.35), lineWidth: 0.9))
                        .accessibilityIdentifier("plugin.install.preview")

                        Label(L10n.t("插件将由 dsh 宿主以完整权限加载；下载与安装可能耗时数十秒。请只安装来自可信来源的插件。"), systemImage: "lock.shield")
                            .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.amber)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            install()
                        } label: {
                            HStack(spacing: 7) {
                                if installing { ProgressView().controlSize(.mini).tint(Palette.onAccent) }
                                else { Image(systemName: "arrow.down.to.line.compact").font(Font.dshScaled(size: 12, weight: .semibold)) }
                                Text(installing ? L10n.t("正在安装…请保持 App 打开") : L10n.t("安装并启用")).font(Font.dshScaled(size: 14, weight: .semibold))
                            }
                            .foregroundStyle(installing ? Palette.onAccent.opacity(0.8) : Palette.onAccent)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.accent))
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(installing)
                        .accessibilityIdentifier("plugin.install.confirm")
                    }

                    if installing {
                        Text(L10n.t("宿主正在通过 pnpm 安装并启用插件；完成后列表会自动刷新。"))
                            .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.bg.ignoresSafeArea())
            .navigationTitle(L10n.t("安装新插件"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("取消")) { dismiss() }
                        .disabled(installing)
                        .accessibilityIdentifier("plugin.install.cancel")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L10n.t("完成")) { specFocused = false }
                        .accessibilityIdentifier("plugin.install.keyboard.done")
                }
            }
        }
        .interactiveDismissDisabled(installing)
        .onChange(of: spec) { _, _ in
            inspection = nil
            errorText = nil
        }
    }

    private func inspect() {
        guard canSubmit else { return }
        inspecting = true
        inspection = nil
        errorText = nil
        let target = trimmed
        Task {
            let (ins, err) = await app.inspectPlugin(target)
            inspection = ins
            errorText = err
            inspecting = false
        }
    }

    private func install() {
        guard canSubmit, let ins = inspection, ins.accepted else { return }
        installing = true
        errorText = nil
        let target = trimmed
        Task {
            let (_, err) = await app.installPlugin(target)
            installing = false
            if let err {
                errorText = err
            } else {
                dismiss()
            }
        }
    }
}
