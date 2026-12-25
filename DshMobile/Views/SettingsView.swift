import SwiftUI
import UIKit

/// 10 · 设置：主页面只保留图标 + 标题 + 当前值的一行入口，细节收进各二级页面。
struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var notifications = DSHNotifications.shared
    @Environment(\.scenePhase) private var scenePhase

    enum Page: String, Identifiable {
        case appearance, chat, notifications, plugins, channels, host, device, permissions, devices
        var id: String { rawValue }
    }

    /// Stored on AppState so changing font size / language (which rebuilds the view tree) keeps the subpage open.
    private var page: Page? {
        get { app.settingsSubpage.flatMap(Page.init(rawValue:)) }
        nonmutating set { app.settingsSubpage = newValue?.rawValue }
    }
    @State private var nameDraft = ""
    @State private var editingName = false
    @State private var savingName = false
    @State private var loadingDevices = false
    @State private var loadingOverview = false
    @State private var revokeTarget: DeviceInfo?
    @State private var confirmUnpair = false
    @State private var confirmDefaultPermission: PermissionPresetOption?
    @FocusState private var nameFocused: Bool

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            if let page {
                subpage(page)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                mainPage
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(maxWidth: PadLayout.settingsMaxWidth)
        .animation(.easeInOut(duration: 0.2), value: page)
        .task {
            syncName()
            await notifications.refreshAuthorizationStatus()
            Task { await app.refreshPlugins(silent: true) }
            await app.refreshDevices()
            await app.refreshDefaultSettings()
            await app.probeChannelsAndMaybeSwitch()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await notifications.refreshAuthorizationStatus() }
            }
        }
        .onChange(of: app.me?.deviceName) { _, _ in if !editingName { syncName() } }
        .confirmationDialog(L10n.t("吊销这台设备？"), isPresented: Binding(get: { revokeTarget != nil }, set: { if !$0 { revokeTarget = nil } }), titleVisibility: .visible) {
            if let d = revokeTarget {
                Button(L10n.f("吊销「%@」", "\(d.displayName)"), role: .destructive) {
                    let target = d
                    revokeTarget = nil
                    Task { await app.revoke(target) }
                }
            }
            Button(L10n.t("取消"), role: .cancel) { revokeTarget = nil }
        } message: {
            Text(L10n.t("吊销后该设备立即失去访问权限（401），需要重新扫码配对。"))
        }
        .confirmationDialog(L10n.t("解除当前配对？"), isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button(L10n.t("解除配对"), role: .destructive) {
                confirmUnpair = false
                app.unpair()
            }
            Button(L10n.t("取消"), role: .cancel) { confirmUnpair = false }
        } message: {
            Text(L10n.t("清除本机令牌并返回配对页；主机端仍保留此设备记录。"))
        }
        .sheet(item: $confirmDefaultPermission) { option in
            PermissionConfirmSheet(option: option, scope: .newSessionDefault)
                .environmentObject(app)
        }
    }

    // MARK: - navigation chrome

    private func navBar(title: String, backId: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: "chevron.left")
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Palette.floating))
                    .overlay(Circle().stroke(Palette.line, lineWidth: 0.6))
                    .shadow(color: Palette.shadow.opacity(0.9), radius: 9, y: 2)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.t("返回"))
            .accessibilityIdentifier(backId)

            Text(title).font(Font.dshScaled(size: 17, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
            Spacer(minLength: 4)
            if page == nil { ConnCapsule() }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private func goBack() {
        if app.route == .settings { app.closeRoute() } else { app.mainTab = .chat }
    }

    private func leaveSettings() {
        page = nil
        goBack()
    }

    // MARK: - main list

    private var mainPage: some View {
        VStack(spacing: 0) {
            navBar(title: L10n.t("设置"), backId: "settings.back") { leaveSettings() }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            settingRow(icon: "circle.lefthalf.filled", tint: Palette.accent,
                                       title: L10n.t("外观"),
                                       value: "\(settings.theme.label) · \(settings.fontSize.label) · \(settings.language.label)",
                                       identifier: "settings.row.appearance") { page = .appearance }
                            rowDivider
                            settingRow(icon: "antenna.radiowaves.left.and.right", tint: connToneColor,
                                       title: L10n.t("连接通道"),
                                       value: app.connectionLabel.isEmpty ? L10n.t("未连接") : app.connectionLabel,
                                       identifier: "settings.row.channels") { page = .channels }
                            rowDivider
                            settingRow(icon: "desktopcomputer", tint: Palette.accent,
                                       title: L10n.t("主机"),
                                       value: app.hostInfo?.displayName ?? app.overview?.hostName ?? "dsh host",
                                       identifier: "settings.row.host") { page = .host }
                            rowDivider
                            settingRow(icon: PadLayout.isPad ? "ipad" : "iphone", tint: Palette.accent,
                                       title: L10n.t(PadLayout.isPad ? "这台设备" : "这台手机"),
                                       value: app.me?.displayName ?? app.store.deviceName,
                                       identifier: "settings.row.device") { page = .device }
                        }
                    }

                    Card(padding: 0) {
                        settingRow(icon: "slider.horizontal.3", tint: Palette.accentInk,
                                   title: L10n.t("会话与交互"),
                                   value: "\(app.defaultPermissionLabel) · \(settings.busyEnter.label)",
                                   identifier: "settings.row.chat") { page = .chat }
                    }

                    Card(padding: 0) {
                        settingRow(icon: notifications.isAuthorized ? "bell.badge.fill" : "bell.slash.fill",
                                   tint: notifications.isAuthorized ? Palette.green : Palette.amber,
                                   title: L10n.t("消息通知"),
                                   value: notificationSummary,
                                   identifier: "settings.row.notifications") { page = .notifications }
                    }

                    Card(padding: 0) {
                        settingRow(icon: "puzzlepiece.extension.fill", tint: Palette.purple,
                                   title: L10n.t("插件"),
                                   value: pluginsSummary,
                                   identifier: "settings.row.plugins") { page = .plugins }
                    }

                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            settingRow(icon: "checkmark.shield", tint: app.isReadOnly ? Palette.amber : Palette.green,
                                       title: L10n.t("权限与审批"),
                                       value: permissionSummaryValue,
                                       identifier: "settings.row.permissions") { page = .permissions }
                            rowDivider
                            settingRow(icon: "laptopcomputer.and.iphone", tint: Palette.accent,
                                       title: L10n.t("已配对设备"),
                                       value: L10n.f("%@ 台", "\(app.devices.count)"),
                                       identifier: "settings.row.devices") { page = .devices }
                        }
                    }

                    Card(padding: 0) {
                        settingRow(icon: "link.badge.plus", tint: .red,
                                   title: L10n.t("解除配对"),
                                   value: "",
                                   identifier: "settings.unpair",
                                   destructive: true) { confirmUnpair = true }
                    }

                    footer
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .refreshable {
                await app.probeChannelsAndMaybeSwitch(manual: true)
                await app.refreshOverview()
                await app.refreshMe()
                await app.refreshDevices()
            }
        }
    }

    private var connToneColor: Color {
        switch app.conn {
        case .online: return .green
        case .connecting, .reconnecting: return Palette.amber
        case .offline: return .red
        }
    }

    private var permissionSummaryValue: String {
        app.currentPermissionValue.isEmpty ? L10n.t("未知") : app.currentPermissionLabel
    }

    private var notificationSummary: String {
        guard notifications.isAuthorized else { return L10n.t("未开启") }
        if settings.enabledNotificationTypeCount == 0 { return L10n.t("已开启 · 类型全关") }
        return L10n.f("已开启 · %@ 类", "\(settings.enabledNotificationTypeCount)")
    }

    private var pluginsSummary: String {
        if app.pluginsAvailable == false { return L10n.t("不可用") }
        let visible = app.plugins.filter { p in
            p.isSelfGateway || p.isCoreManaged ? false : (p.isOfficial || p.isOptional || p.isInstalled || p.isEnabled)
        }
        if visible.isEmpty { return L10n.t("管理插件") }
        return L10n.f("%@ 个已启用", "\(visible.filter(\.isEnabled).count)")
    }

    private var rowDivider: some View {
        Rectangle().fill(Palette.line).frame(height: 0.7).padding(.leading, 60)
    }

    private func settingRow(icon: String, tint: Color, title: String, value: String, identifier: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(Palette.isDark ? 0.14 : 0.10))
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .font(Font.dshScaled(size: 13, weight: .semibold))
                        .foregroundStyle(destructive ? Palette.red : tint)
                }
                Text(title)
                    .font(Font.dshScaled(size: 15, weight: .medium))
                    .foregroundStyle(destructive ? Palette.red : Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !value.isEmpty {
                    Text(value)
                        .font(Font.dshScaled(size: 12.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if !destructive {
                    Image(systemName: "chevron.right")
                        .font(Font.dshScaled(size: 10.5, weight: .bold))
                        .foregroundStyle(Palette.faint)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier(identifier)
    }

    // MARK: - secondary pages

    @ViewBuilder
    private func subpage(_ p: Page) -> some View {
        switch p {
        case .appearance:
            VStack(spacing: 0) {
                navBar(title: L10n.t("显示与语言"), backId: "settings.appearance.back") { page = nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { appearanceCard }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                }
            }
        case .chat:
            VStack(spacing: 0) {
                navBar(title: L10n.t("会话与交互"), backId: "settings.chat.back") { page = nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { chatSection }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                }
            }
        case .notifications:
            VStack(spacing: 0) {
                navBar(title: L10n.t("消息通知"), backId: "settings.notifications.back") { page = nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { notificationsSection }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                }
            }
        case .plugins:
            PluginsView(onBack: { page = nil })
        case .channels:
            VStack(spacing: 0) {
                navBar(title: L10n.t("连接通道"), backId: "settings.channels.back") { page = nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            if !channelUpdatedText.isEmpty {
                                Text(channelUpdatedText).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint)
                            }
                            Spacer(minLength: 4)
                            channelActions
                        }
                        .padding(.horizontal, 4)
                        channelCard
                    }
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                }
                .refreshable { await app.probeChannelsAndMaybeSwitch(manual: true) }
            }
        case .host:
            VStack(spacing: 0) {
                navBar(title: L10n.t("主机"), backId: "settings.host.back") { page = nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { hostSection }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                }
            }
        case .device:
            VStack(spacing: 0) {
                navBar(title: L10n.t(PadLayout.isPad ? "这台设备" : "这台手机"), backId: "settings.device.back") { page = nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { deviceSection }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        case .permissions:
            VStack(spacing: 0) {
                navBar(title: L10n.t("权限与审批"), backId: "settings.permissions.back") { page = nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionHeader(title: L10n.t("设备权限"), trailing: L10n.t("由桌面端分配"))
                        permissionsCard
                        SectionHeader(title: L10n.t("权限预设"))
                        policyCard
                    }
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                }
            }
        case .devices:
            VStack(spacing: 0) {
                navBar(title: L10n.t("已配对设备"), backId: "settings.devices.back") { page = nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { devicesCard }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                }
                .refreshable { await app.refreshDevices() }
            }
        }
    }

    // MARK: - appearance page (font size + theme + language)

    private var appearanceCard: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    settingLabel(icon: "textformat.size", title: L10n.t("字体大小"))
                    HStack(spacing: 6) {
                        ForEach(AppFontSize.allCases) { sz in
                            appearanceOption(title: sz.label, selected: settings.fontSize == sz,
                                             identifier: "settings.fontSize.\(sz.rawValue)") { settings.fontSize = sz }
                        }
                    }
                }
                divider
                VStack(alignment: .leading, spacing: 7) {
                    settingLabel(icon: "circle.lefthalf.filled", title: L10n.t("主题"))
                    HStack(spacing: 6) {
                        ForEach(AppTheme.allCases) { t in
                            appearanceOption(title: t.label, icon: t.icon, selected: settings.theme == t,
                                             identifier: "settings.theme.\(t.rawValue)") { settings.theme = t }
                        }
                    }
                }
                divider
                VStack(alignment: .leading, spacing: 7) {
                    settingLabel(icon: "globe", title: L10n.t("语言"))
                    HStack(spacing: 6) {
                        ForEach(AppLanguage.allCases) { lang in
                            appearanceOption(title: lang.label, selected: settings.language == lang,
                                             identifier: "settings.language.\(lang.rawValue)") { settings.language = lang }
                        }
                    }
                    Text(L10n.f("当前语言：%@", "\(settings.effectiveLanguageDescription)"))
                        .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.muted)
                        .accessibilityIdentifier("settings.language.current")
                }
            }
        }
    }

    // MARK: - chat & interaction page (dsh General → Session preferences / Interaction)

    @ViewBuilder
    private var chatSection: some View {
        SectionHeader(title: L10n.t("新会话默认"), trailing: L10n.t("仅影响之后新建的会话"))
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                defaultPermissionRow
                Text(L10n.t("仅影响之后新建的会话，当前会话权限不变"))
                    .font(Font.dshScaled(size: 10.5))
                    .foregroundStyle(Palette.faint)
                if !app.canSetDefaultPermission {
                    Label(L10n.t("桌面端未允许这台手机修改默认权限"), systemImage: "lock.fill")
                        .font(Font.dshScaled(size: 10.5))
                        .foregroundStyle(Palette.amber)
                        .accessibilityIdentifier("settings.defaultPermission.locked")
                }
                divider
                defaultModelRow
                Text(L10n.t("仅影响未指定模型的新会话；已有会话保持各自模型"))
                    .font(Font.dshScaled(size: 10.5))
                    .foregroundStyle(Palette.faint)
                if !app.canSetDefaultModel {
                    Label(L10n.t("当前设备只能查看，不能修改默认模型"), systemImage: "lock.fill")
                        .font(Font.dshScaled(size: 10.5))
                        .foregroundStyle(Palette.amber)
                }
            }
        }

        SectionHeader(title: L10n.t("交互"))
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                settingLabel(icon: "paperplane", title: L10n.t("繁忙时的发送行为"))
                HStack(spacing: 6) {
                    ForEach(BusyEnterBehavior.allCases) { behavior in
                        appearanceOption(title: behavior.label, selected: settings.busyEnter == behavior,
                                         identifier: "settings.busyEnter.\(behavior.rawValue)") {
                            settings.busyEnter = behavior
                        }
                    }
                }
                Text(settings.busyEnter.detail)
                    .font(Font.dshScaled(size: 10.5))
                    .foregroundStyle(Palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.busyEnter.detail")
            }
        }
    }

    // MARK: - notifications page (system permission status + per-type switches)

    @ViewBuilder
    private var notificationsSection: some View {
        SectionHeader(title: L10n.t("系统通知"))
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill((notifications.isAuthorized ? Palette.green : Palette.amber).opacity(0.15))
                            .frame(width: 38, height: 38)
                        Image(systemName: notifications.isAuthorized ? "bell.badge.fill" : "bell.slash.fill")
                            .font(Font.dshScaled(size: 16, weight: .semibold))
                            .foregroundStyle(notifications.isAuthorized ? Palette.green : Palette.amber)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("App 通知"))
                            .font(Font.dshScaled(size: 14.5, weight: .semibold))
                            .foregroundStyle(Palette.text)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(notifications.isAuthorized ? Palette.green : Palette.amber)
                                .frame(width: 6, height: 6)
                            Text(notifications.authorizationTitle)
                                .font(Font.dshScaled(size: 12.5, weight: .bold))
                                .foregroundStyle(notifications.isAuthorized ? Palette.green : Palette.amber)
                                .accessibilityIdentifier("settings.notifications.status")
                        }
                    }
                    Spacer(minLength: 4)
                }
                Text(notifications.authorizationDetail)
                    .font(Font.dshScaled(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.notifications.detail")
                if !notifications.isAuthorized {
                    Button {
                        Task { await notifications.requestOrOpenSystemSettings() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: notifications.authorizationStatus == .notDetermined ? "bell.badge" : "gearshape.fill")
                                .font(Font.dshScaled(size: 12, weight: .semibold))
                            Text(notifications.authorizationStatus == .notDetermined ? L10n.t("打开通知") : L10n.t("去系统设置打开"))
                                .font(Font.dshScaled(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(Palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.accent))
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("settings.notifications.open")
                }
            }
        }

        SectionHeader(title: L10n.t("通知类型"), trailing: L10n.t("默认全部开启"))
        Card(padding: 12) {
            VStack(spacing: 0) {
                ForEach(Array(AppNotificationType.allCases.enumerated()), id: \.element.id) { idx, type in
                    if idx > 0 { divider.padding(.vertical, 5) }
                    Toggle(isOn: Binding(
                        get: { settings.isNotificationEnabled(type) },
                        set: { settings.setNotificationEnabled(type, $0) }
                    )) {
                        HStack(spacing: 9) {
                            Image(systemName: type.icon)
                                .font(Font.dshScaled(size: 12.5, weight: .semibold))
                                .foregroundStyle(Palette.accentInk)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(type.label)
                                    .font(Font.dshScaled(size: 13.5, weight: .semibold))
                                    .foregroundStyle(Palette.text)
                                Text(type.detail)
                                    .font(Font.dshScaled(size: 10.5))
                                    .foregroundStyle(Palette.faint)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(Palette.accent)
                    .padding(.vertical, 5)
                    .accessibilityIdentifier("settings.notify.type.\(type.rawValue)")
                    .accessibilityValue(settings.isNotificationEnabled(type) ? L10n.t("已开启") : L10n.t("已关闭"))
                }
            }
        }
        Text(L10n.t("关闭某一类后，这类本地通知不再弹出；不影响任务本身与审批/回答卡片。通知仅在 App 仍保活后台连接时送达，系统设置中也可以调整提醒方式。"))
            .font(Font.dshScaled(size: 10.5))
            .foregroundStyle(Palette.faint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    private var defaultPermissionRow: some View {
        let current = app.defaultPermissionValue
        return HStack(spacing: 8) {
            settingLabel(icon: "checkmark.shield", title: L10n.t("默认权限"))
            Spacer(minLength: 6)
            Menu {
                ForEach(app.defaultPermissionOptions) { option in
                    Button {
                        chooseDefaultPermission(option)
                    } label: {
                        Label(option.displayName,
                              systemImage: option.value == current ? "checkmark.circle.fill" : "shield")
                    }
                    .accessibilityIdentifier("settings.defaultPermission.option.\(option.value)")
                }
            } label: {
                HStack(spacing: 5) {
                    if app.defaultsBusy {
                        ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                    }
                    Text(app.defaultPermissionLabel)
                        .font(Font.dshScaled(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(Font.dshScaled(size: 8.5, weight: .bold))
                        .opacity(0.7)
                }
                .foregroundStyle(app.canSetDefaultPermission ? Palette.accentInk : Palette.muted)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Capsule().fill(Palette.surface2))
                .overlay(Capsule().stroke(Palette.line, lineWidth: 0.8))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("settings.defaultPermission")
            .accessibilityLabel(L10n.f("新会话默认权限：%@", app.defaultPermissionLabel))
        }
    }

    private var defaultModelRow: some View {
        HStack(spacing: 8) {
            settingLabel(icon: "cpu", title: L10n.t("默认模型"))
            Spacer(minLength: 6)
            Menu {
                defaultModelMenu
            } label: {
                HStack(spacing: 5) {
                    if app.defaultsBusy {
                        ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                    }
                    Text(app.defaultModelLabel)
                        .font(Font.dshScaled(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(Font.dshScaled(size: 8.5, weight: .bold))
                        .opacity(0.7)
                }
                .foregroundStyle(app.canSetDefaultModel ? Palette.accentInk : Palette.muted)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Capsule().fill(Palette.surface2))
                .overlay(Capsule().stroke(Palette.line, lineWidth: 0.8))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("settings.defaultModel")
            .accessibilityLabel(L10n.f("新会话默认模型：%@", app.defaultModelLabel))
        }
    }

    @ViewBuilder
    private var defaultModelMenu: some View {
        let current = app.defaultModelSelection
        let groups = app.models?.groups ?? []
        if groups.isEmpty {
            Text(L10n.t("暂无可用模型"))
        } else {
            ForEach(groups) { group in
                Section(group.name ?? group.id) {
                    ForEach(group.models ?? []) { model in
                        Button {
                            chooseDefaultModel(provider: group.id, model: model)
                        } label: {
                            Label(model.displayName,
                                  systemImage: (current?.provider == group.id && current?.model == model.id)
                                    ? "checkmark.circle.fill" : "cpu")
                        }
                        .accessibilityIdentifier("settings.defaultModel.option.\(group.id).\(model.id)")
                    }
                }
            }
        }
    }

    private func chooseDefaultPermission(_ option: PermissionPresetOption) {
        guard app.canSetDefaultPermission else {
            app.toast(L10n.t("桌面端未允许修改默认权限"), tone: .amber)
            return
        }
        if option.value == "auto" { return }
        if option.value == "danger-full-access" {
            confirmDefaultPermission = option
        } else {
            Task { await app.setDefaultPermissionPreset(option.value) }
        }
    }

    private func chooseDefaultModel(provider: String, model: ModelInfo) {
        guard app.canSetDefaultModel else {
            app.toast(L10n.t("当前设备权限不足，不能修改默认模型"), tone: .amber)
            return
        }
        Task { await app.setDefaultModel(provider: provider, model: model.id) }
    }

    private func settingLabel(icon: String, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(Font.dshScaled(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.accentInk)
                .frame(width: 16)
            Text(title).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
        }
    }

    private var divider: some View {
        Rectangle().fill(Palette.line).frame(height: 1)
    }

    private func appearanceOption(title: String, icon: String? = nil, selected: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon).font(Font.dshScaled(size: 10, weight: .semibold))
                }
                if selected {
                    Image(systemName: "checkmark").font(Font.dshScaled(size: 10, weight: .bold))
                }
                Text(title).font(Font.dshScaled(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.72)
            }
            .foregroundStyle(selected ? Palette.accentInk : Palette.muted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Palette.accent.opacity(0.18) : Palette.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(selected ? Palette.accent.opacity(0.55) : Palette.line, lineWidth: 0.8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier(identifier)
        .accessibilityValue(selected ? L10n.t("已选择") : "")
    }

    // MARK: - host page

    private var hostSection: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.accent.opacity(0.16)).frame(width: 36, height: 36)
                        Image(systemName: "desktopcomputer").font(Font.dshScaled(size: 15, weight: .semibold)).foregroundStyle(Palette.accentInk)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(app.hostInfo?.displayName ?? app.overview?.hostName ?? "dsh host")
                                .font(Font.dshScaled(size: 14.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                            if (app.hostInfo?.isMock ?? false) { Pill(text: "MOCK", tone: .purple) }
                            if !app.connectionLabel.isEmpty && !app.pairHost.isEmpty { Pill(text: app.connectionLabel, tone: currentConnectionTone, filled: true) }
                        }
                        Text(app.pairHost.isEmpty ? L10n.t("未连接主机") : app.pairHost)
                            .font(Typo.mono(11)).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Button {
                        loadingOverview = true
                        Task {
                            await app.refreshOverview()
                            await app.refreshMe()
                            loadingOverview = false
                        }
                    } label: {
                        Group {
                            if loadingOverview { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
                            else { Image(systemName: "arrow.clockwise").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.accentInk) }
                        }
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Palette.surface2))
                        .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(loadingOverview)
                    .accessibilityLabel(L10n.t("刷新主机信息"))
                    .accessibilityIdentifier("settings.refreshHost")
                }
                divider
                KeyValueRow(key: L10n.t("dsh 版本"), value: app.hostInfo?.dshVersion ?? app.overview?.dshVersion ?? "—", mono: true)
                KeyValueRow(key: L10n.t("网关版本"), value: app.me?.gatewayVersion ?? app.overview?.gatewayVersion ?? "—", mono: true)
                KeyValueRow(key: L10n.t("API 版本"), value: "v\(app.me?.apiVersion ?? app.overview?.apiVersion ?? 1)", mono: true)
                if let m = app.overview?.model {
                    KeyValueRow(key: L10n.t("默认模型"), value: "\(m.provider)/\(m.model)", mono: true)
                }
                if let fl = app.me?.featureList, !fl.isEmpty {
                    FlowLayout(spacing: 5) {
                        ForEach(fl, id: \.self) { f in
                            Pill(text: f, tone: .neutral)
                        }
                    }
                    .padding(.top, 1)
                }
                if let cs = app.overview?.connectors, !cs.isEmpty {
                    divider
                    ForEach(cs) { c in
                        HStack(spacing: 6) {
                            Circle().fill(c.status?.lowercased() == "connected" ? Palette.green : Palette.faint).frame(width: 6, height: 6)
                            Image(systemName: "puzzlepiece.extension").font(Font.dshScaled(size: 10, weight: .semibold)).foregroundStyle(Palette.faint)
                            Text(c.name ?? c.id).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.text).lineLimit(1)
                            Spacer()
                            Text(c.status ?? "—").font(Typo.mono(10.5)).foregroundStyle(Palette.faint)
                        }
                    }
                }
            }
        }
    }

    private var currentConnectionTone: Tone {
        switch app.conn {
        case .online: return .green
        case .connecting, .reconnecting: return .amber
        case .offline: return .red
        }
    }

    // MARK: - connection channels (LAN / Tailscale)

    private var channelCard: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 11) {
                channelRow(.lan)
                divider
                channelRow(.tailscale)
                if showsLoopbackRow {
                    divider
                    channelRow(.loopback)
                }
            }
        }
    }

    private var channelUpdatedText: String {
        if app.channelProbing { return L10n.t("检测中…") }
        if let d = app.channelCheckedAt { return L10n.f("更新于 %@", "\(Fmt.clockSeconds(d.millisecondsSince1970))") }
        return ""
    }

    private var showsLoopbackRow: Bool {
        if ChannelKind.of(host: app.pairHost) == .loopback { return true }
        if app.channelProbes[.loopback]?.phase == .ok { return true }
        return app.hostInfo?.isMock ?? false
    }

    private func channelInfo(_ kind: ChannelKind) -> ChannelInfo? {
        switch kind {
        case .lan: return app.gatewayChannels?.lan
        case .tailscale: return app.gatewayChannels?.tailscale
        default: return nil
        }
    }

    private func isCurrentChannel(_ kind: ChannelKind) -> Bool {
        guard app.conn.isOnline else { return false }
        return ChannelKind.of(host: app.pairHost) == kind
    }

    private func channelState(_ kind: ChannelKind) -> (text: String, tone: Tone, dot: Color) {
        let probe = app.channelProbes[kind]
        let info = channelInfo(kind)
        if let info, info.isDisabled { return (L10n.t("已关闭"), .neutral, Palette.faint) }
        if let probe {
            switch probe.phase {
            case .checking: return (L10n.t("检测中…"), .neutral, Palette.amber)
            case .ok: return (L10n.t("已连接"), .green, Palette.green)
            case .failed: return (L10n.t("无法连接"), .red, Palette.red)
            case .idle: break
            }
        }
        if let info {
            if info.isOK { return (L10n.t("已连接"), .green, Palette.green) }
            if info.isReadyWaiting { return (L10n.t("通道就绪 · 待连接"), .amber, Palette.amber) }
            if info.isFailed { return (L10n.t("无法连接"), .red, Palette.red) }
        }
        if app.channelProbing { return (L10n.t("检测中…"), .neutral, Palette.amber) }
        return (L10n.t("未检测"), .neutral, Palette.faint)
    }

    private func channelAddress(_ kind: ChannelKind) -> String {
        if let h = app.channelProbes[kind]?.host, !h.isEmpty { return h }
        if let o = channelInfo(kind)?.origin, !o.isEmpty { return o }
        return ""
    }

    @ViewBuilder
    private func channelRow(_ kind: ChannelKind) -> some View {
        let probe = app.channelProbes[kind]
        let info = channelInfo(kind)
        let st = channelState(kind)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: kind.icon)
                    .font(Font.dshScaled(size: 13, weight: .semibold))
                    .foregroundStyle(st.dot)
                    .frame(width: 18)
                Text(kind.label)
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text)
                if isCurrentChannel(kind) {
                    Pill(text: L10n.t("当前使用"), tone: .accent, filled: true)
                }
                Spacer(minLength: 4)
                Pill(text: st.text, tone: st.tone)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.channel.\(kind.rawValue).status")
            }
            let addr = channelAddress(kind)
            if !addr.isEmpty {
                Text(addr)
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let probe, probe.phase != .idle {
                probeDetail(probe)
            }
            if let info {
                gatewayDetail(info, kind: kind)
            }
            let hints = channelHints(kind, probe: probe, info: info)
            if !hints.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(hints, id: \.self) { h in
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(Font.dshScaled(size: 9))
                                .foregroundStyle(Palette.amber)
                                .padding(.top, 2)
                            Text(h)
                                .font(Font.dshScaled(size: 11.5))
                                .foregroundStyle(Palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.amber.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Palette.amber.opacity(0.28), lineWidth: 0.8))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.channel.\(kind.rawValue).hints")
            }
        }
    }

    @ViewBuilder
    private func probeDetail(_ p: ChannelProbe) -> some View {
        switch p.phase {
        case .checking:
            Text(L10n.t("手机端正在检测…"))
                .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.muted)
        case .ok:
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill").font(Font.dshScaled(size: 10)).foregroundStyle(Palette.green)
                Text(L10n.t("手机端检测成功") + (p.latencyMs.map { " · \($0) ms" } ?? "") + (p.checkedAt.map { " · \(Fmt.clockSeconds($0.millisecondsSince1970))" } ?? ""))
                    .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.muted)
            }
        case .failed:
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.f("手机端检测失败：%@", "\(p.error ?? L10n.t("无法连接"))"))
                    .font(Font.dshScaled(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.red)
                    .fixedSize(horizontal: false, vertical: true)
                if let t = p.checkedAt {
                    Text(L10n.f("检测于 %@", "\(Fmt.clockSeconds(t.millisecondsSince1970))"))
                        .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                }
            }
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder
    private func gatewayDetail(_ info: ChannelInfo, kind: ChannelKind) -> some View {
        let lines = gatewayLines(info, kind: kind)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .top, spacing: 4) {
                        Circle().fill(line.color).frame(width: 4, height: 4).padding(.top, 4)
                        Text(line.text)
                            .font(Font.dshScaled(size: 11))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func gatewayLines(_ info: ChannelInfo, kind: ChannelKind) -> [(text: String, color: Color)] {
        var out: [(text: String, color: Color)] = []
        if let ready = desktopReadyLine(info, kind: kind) {
            out.append(ready)
        }
        if !info.isDisabled {
            if info.phoneConnected == true {
                let names = (info.devices ?? []).compactMap { $0.deviceName }.filter { !$0.isEmpty }
                let n = info.connections ?? names.count
                let unique = Array(Set(names)).sorted()
                let suffix = unique.isEmpty ? "" : "（\(unique.joined(separator: "、"))）"
                out.append((L10n.f("桌面端看到：手机已通过此通道连接 %@ 个%@", "\(n)", "\(suffix)"), Palette.green))
            } else {
                out.append((L10n.t("桌面端看到：尚无手机经此通道连接"), Palette.faint))
            }
        }
        if let r = info.phoneReport {
            var parts: [String] = []
            if let name = r.deviceName, !name.isEmpty { parts.append(name) }
            if let at = r.at, at > 0 { parts.append(Fmt.clockSeconds(at)) }
            if r.fresh == false { parts.append(L10n.t("已过期")) }
            let who = parts.isEmpty ? "" : "（\(parts.joined(separator: " · "))）"
            if r.ok == true {
                let ms = r.latencyMs.map { " · \(Int($0)) ms" } ?? ""
                out.append((L10n.f("网关记录的上次手机检测：成功%@%@", "\(ms)", "\(who)"), Palette.green))
            } else {
                out.append((L10n.f("网关记录的上次手机检测：失败：%@%@", "\(r.error ?? L10n.t("失败"))", "\(who)"), Palette.red))
            }
        }
        let selfEntry = info.selfCheck ?? (kind == .lan ? app.gatewayChannels?.selfCheck?.lan : app.gatewayChannels?.selfCheck?.tailscale)
        if let sc = selfEntry {
            if sc.ok == true {
                let ms = sc.latencyMs.map { " · \(Int($0)) ms" } ?? ""
                let when = (sc.at ?? 0) > 0 ? " · \(Fmt.clockSeconds(sc.at))" : ""
                out.append((L10n.f("网关自检：正常%@%@", "\(ms)", "\(when)"), Palette.green))
            } else {
                out.append((L10n.f("网关自检：失败%@", "\(sc.error.map { "：\($0)" } ?? "")"), Palette.red))
            }
        }
        if kind == .tailscale, let ts = info.tailscale {
            if ts.installed == false {
                out.append((L10n.t("Mac 未检测到 Tailscale"), Palette.red))
            } else if let state = ts.backendState, !state.isEmpty {
                let dns = (ts.dnsName?.isEmpty == false) ? " · \(ts.dnsName ?? "")" : ""
                let online = (ts.selfOnline ?? false) ? L10n.t("在线") : L10n.t("离线")
                out.append(("Mac Tailscale：\(online)（\(state)）\(dns)", (ts.selfOnline ?? false) ? Palette.green : Palette.faint))
            }
        }
        return out
    }

    private func desktopReadyLine(_ info: ChannelInfo, kind: ChannelKind) -> (text: String, color: Color)? {
        if info.isDisabled {
            return (kind == .lan ? L10n.t("桌面端：局域网直连已关闭") : L10n.t("桌面端：Tailscale 自动通道已关闭"), Palette.faint)
        }
        if info.isFailed {
            let why = info.localError ?? ""
            return (L10n.t("桌面端：通道未就绪") + (why.isEmpty ? "" : "：\(why)"), Palette.red)
        }
        if info.isOK {
            return (L10n.t("桌面端：通道正常"), Palette.green)
        }
        if info.localReady == true || info.isReadyWaiting {
            switch kind {
            case .lan:
                let addrs = (info.addresses ?? []).filter { !$0.isEmpty }
                let svc = (info.serviceName?.isEmpty == false) ? (info.serviceName ?? "") : (info.serviceType ?? "")
                let extra = addrs.isEmpty ? "" : " · \(addrs.joined(separator: "、"))"
                let adv = (info.advertised == true && !svc.isEmpty) ? L10n.f("已广播 %@", "\(svc)") : L10n.t("通道已就绪")
                return (L10n.f("桌面端：%@%@", "\(adv)", "\(extra)"), Palette.muted)
            case .tailscale:
                let mode = info.mode == "explicit" ? L10n.t("手动配置 publicUrl") : (info.mode == "auto" ? L10n.t("自动检测") : (info.mode ?? ""))
                return (L10n.t("桌面端：Tailscale 通道已就绪") + (mode.isEmpty ? "" : "（\(mode)）"), Palette.muted)
            default:
                return (L10n.t("桌面端：通道已就绪"), Palette.muted)
            }
        }
        return nil
    }

    private func channelHints(_ kind: ChannelKind, probe: ChannelProbe?, info: ChannelInfo?) -> [String] {
        var out: [String] = []
        func add(_ s: String?) {
            guard let s else { return }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !out.contains(t) else { return }
            out.append(t)
        }
        if let info, info.isDisabled {
            for t in ChannelHints.texts(for: info) { add(t) }
            return out
        }
        if let probe, probe.phase == .failed {
            add(probe.hint)
        }
        if let info {
            let probeOk = probe?.phase == .ok
            let texts = ChannelHints.texts(for: info, onlyCodes: probeOk ? ChannelHints.hostProblemCodes : nil)
            for t in texts { add(t) }
        } else if probe == nil {
            if app.channelProbing { return out }
            if kind == .lan {
                add(L10n.t("尚未发现局域网地址：请确认 Mac 与 iPhone 连接同一 Wi‑Fi，并在桌面端「手机连接」点「重新检测通道」。"))
            } else if kind == .tailscale {
                add(L10n.t("尚未发现 Tailscale 地址：请确认 Mac 已登录 Tailscale，并在桌面端「手机连接」点「重新检测通道」。"))
            }
        }
        return out
    }

    private var channelActions: some View {
        HStack(spacing: 6) {
            Button {
                Task { await app.probeChannelsAndMaybeSwitch(manual: true) }
            } label: {
                Group {
                    if app.channelProbing { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
                    else { Image(systemName: "arrow.clockwise").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.accentInk) }
                }
                .frame(width: 28, height: 28)
                .background(Circle().fill(Palette.accent.opacity(0.12)))
                .overlay(Circle().stroke(Palette.accent.opacity(0.3), lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .disabled(app.channelProbing)
            .accessibilityLabel(L10n.t("重新检测通道"))
            .accessibilityIdentifier("settings.recheckChannels")

            Button {
                openSystemSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(Font.dshScaled(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Palette.surface2))
                    .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.t("系统设置"))
            .accessibilityIdentifier("settings.openSystemSettings")
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - this device

    private var deviceSection: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: "iphone").font(Font.dshScaled(size: 14, weight: .semibold)).foregroundStyle(Palette.accentInk)
                    if editingName {
                        TextField(L10n.t("设备名称"), text: $nameDraft)
                            .font(Font.dshScaled(size: 14.5, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .onSubmit { saveName() }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface2))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.accent.opacity(0.6), lineWidth: 1))
                            .accessibilityIdentifier("settings.nameField")
                        Button {
                            saveName()
                        } label: {
                            Group {
                                if savingName { ProgressView().controlSize(.mini).tint(Palette.onAccent) }
                                else { Image(systemName: "checkmark").font(Font.dshScaled(size: 11, weight: .bold)) }
                            }
                            .foregroundStyle(Palette.onAccent)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Palette.accent))
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(savingName || nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel(L10n.t("保存"))
                        .accessibilityIdentifier("settings.saveName")
                        Button {
                            editingName = false
                            nameFocused = false
                            syncName()
                        } label: {
                            Image(systemName: "xmark")
                                .font(Font.dshScaled(size: 11, weight: .bold))
                                .foregroundStyle(Palette.muted)
                                .frame(width: 30, height: 30)
                                .background(Circle().fill(Palette.surface2))
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel(L10n.t("取消"))
                        .accessibilityIdentifier("settings.cancelRename")
                    } else {
                        Text(app.me?.displayName ?? app.store.deviceName)
                            .font(Font.dshScaled(size: 14.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                        Spacer(minLength: 4)
                        Button {
                            nameDraft = app.me?.displayName ?? app.store.deviceName
                            editingName = true
                            nameFocused = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(Font.dshScaled(size: 11, weight: .semibold))
                                .foregroundStyle(Palette.accentInk)
                                .frame(width: 30, height: 30)
                                .background(Circle().fill(Palette.surface2))
                                .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel(L10n.t("改名"))
                        .accessibilityIdentifier("settings.renameDevice")
                    }
                }
                if let did = app.me?.deviceId, !did.isEmpty {
                    KeyValueRow(key: L10n.t("设备 ID"), value: String(did.prefix(18)) + (did.count > 18 ? "…" : ""), mono: true)
                }
                if let paired = app.me?.pairedAt {
                    KeyValueRow(key: L10n.t("配对时间"), value: Fmt.clockSeconds(paired))
                }
                if !app.store.hasCredentials {
                    ErrorBanner(text: L10n.t("本机未找到有效令牌，请解除配对后重新扫码。"))
                }
                if app.isReadOnly {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.fill").font(Font.dshScaled(size: 10)).foregroundStyle(Palette.amber)
                        Text(L10n.t("只读")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.amber)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Palette.amber.opacity(0.10)))
                }
            }
        }
    }

    private func syncName() {
        if !editingName {
            nameDraft = app.me?.displayName ?? app.store.deviceName
        }
    }

    private func saveName() {
        let clean = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !savingName else { return }
        savingName = true
        Task {
            await app.renameThisDevice(clean)
            savingName = false
            editingName = false
            nameFocused = false
            syncName()
        }
    }

    // MARK: - permissions & policy

    private var permissionsCard: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 0) {
                let rows = app.me?.permissionRows ?? []
                if rows.isEmpty {
                    Text(L10n.t("暂未获取到权限信息")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                        HStack(spacing: 8) {
                            Image(systemName: row.value ? "checkmark.circle.fill" : "xmark.circle")
                                .font(Font.dshScaled(size: 12.5))
                                .foregroundStyle(row.value ? (row.key == "readOnly" ? Palette.amber : Palette.green) : Palette.faint)
                            Text(row.label).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.text)
                            Spacer(minLength: 8)
                            Text(row.value ? (row.key == "readOnly" ? L10n.t("已开启") : L10n.t("允许")) : L10n.t("不允许"))
                                .font(Font.dshScaled(size: 11.5, weight: .medium))
                                .foregroundStyle(row.value ? Palette.muted : Palette.faint)
                        }
                        .padding(.vertical, 6)
                        if idx < rows.count - 1 {
                            Rectangle().fill(Palette.line).frame(height: 0.7)
                        }
                    }
                }
            }
        }
    }

    private var policyCard: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.shield.fill").font(Font.dshScaled(size: 13)).foregroundStyle(Palette.accentInk)
                    Text(L10n.t("当前会话权限")).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Spacer(minLength: 4)
                    Pill(text: app.currentPermissionLabel, tone: permissionTone(app.currentPermissionValue))
                }
                divider
                if let cat = app.permissionCatalog, !cat.options.isEmpty {
                    KeyValueRow(key: L10n.t("可选权限"), value: cat.options.map { $0.isAutoReview ? "\($0.displayName) EXP" : $0.displayName }.joined(separator: " · "))
                    if let def = cat.defaultPreset, !def.isEmpty {
                        KeyValueRow(key: L10n.t("宿主默认"), value: app.permissionLabel(for: def))
                    }
                } else {
                    KeyValueRow(key: L10n.t("可选权限"), value: L10n.t("暂无权限目录"))
                }
                KeyValueRow(key: L10n.t("手机可否切换"), value: app.canChangePermission ? L10n.t("桌面端已允许") : L10n.t("桌面端未允许"))
            }
        }
    }

    private func permissionTone(_ value: String) -> Tone {
        switch value {
        case "read-only": return .amber
        case "danger-full-access": return .red
        case "auto": return .purple
        case "workspace-write": return .accent
        default: return .neutral
        }
    }

    // MARK: - paired devices

    private var devicesCard: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 0) {
                if app.devices.isEmpty {
                    HStack {
                        Text(L10n.t("暂无设备列表（下拉刷新或重试）")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.faint)
                        Spacer()
                        Button {
                            reloadDevices()
                        } label: {
                            Image(systemName: "arrow.clockwise").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.accentInk)
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel(L10n.t("刷新"))
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(Array(app.devices.enumerated()), id: \.element.id) { idx, d in
                        deviceRow(d)
                        if idx < app.devices.count - 1 {
                            Rectangle().fill(Palette.line).frame(height: 0.7)
                        }
                    }
                }
            }
        }
    }

    private func deviceRow(_ d: DeviceInfo) -> some View {
        HStack(alignment: .center, spacing: 8) {
            StatusDot(color: (d.online ?? false) ? Palette.green : Palette.faint, pulsing: d.isSelf && (d.online ?? false))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(d.displayName).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    if d.isSelf { Pill(text: L10n.t("本机"), tone: .accent) }
                    if (d.online ?? false) { Pill(text: L10n.t("在线"), tone: .green) }
                    if (d.online ?? false), let ch = d.channel, let kind = ChannelKind(rawValue: ch) {
                        Pill(text: kind.shortLabel, tone: kind == .lan ? .green : (kind == .tailscale ? .amber : .neutral))
                    }
                }
                HStack(spacing: 6) {
                    if let seen = d.lastSeenAt {
                        Text(Fmt.relative(seen)).font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                    }
                    if let p = d.permissions {
                        Text("· \(permSummary(p))").font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 6)
            if !d.isSelf {
                Button {
                    revokeTarget = d
                } label: {
                    Image(systemName: "person.badge.minus")
                        .font(Font.dshScaled(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.red)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Palette.red.opacity(0.10)))
                        .overlay(Circle().stroke(Palette.red.opacity(0.30), lineWidth: 0.8))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(L10n.f("吊销 %@", "\(d.displayName)"))
            }
        }
        .padding(.vertical, 8)
    }

    private func permSummary(_ p: Permissions) -> String {
        var parts: [String] = []
        if p.readOnly ?? false { parts.append(L10n.t("只读")) }
        if p.allowInput ?? false { parts.append(L10n.t("输入")) }
        if p.allowApprove ?? false { parts.append(L10n.t("审批")) }
        if p.allowFiles ?? false { parts.append(L10n.t("文件")) }
        if p.allowTerminal ?? false { parts.append(L10n.t("终端")) }
        if p.allowToggleAuto ?? false { parts.append(L10n.t("可切权限预设")) }
        return parts.isEmpty ? L10n.t("仅查看") : parts.joined(separator: " · ")
    }

    private func reloadDevices() {
        loadingDevices = true
        Task {
            await app.refreshDevices()
            loadingDevices = false
        }
    }

    private var footer: some View {
        Text("dsh mobile 0.4.22 · API v\(app.me?.apiVersion ?? 1)")
            .font(Typo.mono(10.5))
            .foregroundStyle(Palette.faint)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
    }
}
