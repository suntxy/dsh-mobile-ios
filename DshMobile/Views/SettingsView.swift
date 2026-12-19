import SwiftUI
import UIKit

/// 10 · 设置：主机信息 / 连接通道（局域网直连 · Tailscale 自动切换与失败提示）/ 本机设备与权限 /
/// 设备列表（吊销）/ 审批模式说明 / 解除配对。
struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var settings = AppSettings.shared

    @State private var nameDraft = ""
    @State private var nameLoaded = false
    @State private var editingName = false
    @State private var savingName = false
    @State private var loadingDevices = false
    @State private var loadingOverview = false
    @State private var revokeTarget: DeviceInfo?
    @State private var confirmUnpair = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                navBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        appearanceCard
                        hostCard
                        channelCard
                        thisDeviceCard
                        permissionsCard
                        policyCard
                        devicesCard
                        dangerCard
                        footer
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 36)
                }
                .refreshable {
                    await app.probeChannelsAndMaybeSwitch(manual: true)
                    await app.refreshOverview()
                    await app.refreshMe()
                    await app.refreshDevices()
                }
            }
        }
        .task {
            syncName()
            await app.refreshDevices()
            await app.refreshOverview()
            await app.probeChannelsAndMaybeSwitch()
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
            Text(L10n.t("将清除本机保存的令牌并返回配对页；主机端仍保留此设备记录，可在桌面端或主机设置中吊销。"))
        }
    }

    // MARK: - nav bar

    private var navBar: some View {
        HStack(spacing: 8) {
            Button {
                app.closeRoute()
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left").font(Font.dshScaled(size: 15, weight: .semibold))
                    Text(L10n.t("返回")).font(Font.dshScaled(size: 15))
                }
                .foregroundStyle(Palette.accentInk)
                .padding(.vertical, 6)
                .padding(.trailing, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("settings.back")

            Text(L10n.t("设置")).font(Font.dshScaled(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
            Spacer()
            ConnCapsule()
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    // MARK: - appearance card (font size + language)

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("显示与语言"))
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    // Font size: 小 / 中 / 大 (default 中)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "textformat.size")
                                .font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                            Text(L10n.t("字体大小")).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                        }
                        HStack(spacing: 6) {
                            ForEach(AppFontSize.allCases) { sz in
                                appearanceOption(
                                    title: sz.label,
                                    selected: settings.fontSize == sz,
                                    identifier: "settings.fontSize.\(sz.rawValue)"
                                ) { settings.fontSize = sz }
                            }
                        }
                        Text(L10n.t("小 中 大三档 · 默认中档（系统默认字号），立即应用到整个 App"))
                            .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Rectangle().fill(Palette.line).frame(height: 1)
                    // Language: 跟随系统 / 简体中文 / English (default 跟随系统)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "globe")
                                .font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                            Text(L10n.t("语言")).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                        }
                        HStack(spacing: 6) {
                            ForEach(AppLanguage.allCases) { lang in
                                appearanceOption(
                                    title: lang.label,
                                    selected: settings.language == lang,
                                    identifier: "settings.language.\(lang.rawValue)"
                                ) { settings.language = lang }
                            }
                        }
                        Text(L10n.f("当前语言：%@", "\(settings.effectiveLanguageDescription)"))
                            .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.muted)
                            .accessibilityIdentifier("settings.language.current")
                        Text(L10n.t("默认跟随系统：设备系统语言为中文时使用简体中文，否则使用 English"))
                            .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func appearanceOption(title: String, selected: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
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
                    .fill(selected ? Palette.accent.opacity(0.20) : Palette.surface2)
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

    // MARK: - host card

    private var hostCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("主机"))
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.accent.opacity(0.18)).frame(width: 38, height: 38)
                            Image(systemName: "desktopcomputer").font(Font.dshScaled(size: 16, weight: .semibold)).foregroundStyle(Palette.accentInk)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(app.hostInfo?.displayName ?? app.overview?.hostName ?? "dsh host")
                                    .font(Font.dshScaled(size: 15, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                                if (app.hostInfo?.isMock ?? false) { Pill(text: "MOCK", tone: .purple) }
                                if !app.connectionLabel.isEmpty && !app.pairHost.isEmpty { Pill(text: app.connectionLabel, tone: currentConnectionTone, filled: true) }
                            }
                            Text(app.pairHost.isEmpty ? L10n.t("未连接主机") : app.pairHost)
                                .font(Typo.mono(11.5)).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 4)
                    }
                    Rectangle().fill(Palette.line).frame(height: 1)
                    KeyValueRow(key: L10n.t("dsh 版本"), value: app.hostInfo?.dshVersion ?? app.overview?.dshVersion ?? "—", mono: true)
                    KeyValueRow(key: L10n.t("网关版本"), value: app.me?.gatewayVersion ?? app.overview?.gatewayVersion ?? "—", mono: true)
                    KeyValueRow(key: L10n.t("API 版本"), value: "v\(app.me?.apiVersion ?? app.overview?.apiVersion ?? 1)", mono: true)
                    if let p = app.hostInfo?.platform, !p.isEmpty {
                        KeyValueRow(key: L10n.t("宿主平台"), value: p, mono: true)
                    }
                    if let n = app.overview?.pluginsCount {
                        KeyValueRow(key: L10n.t("已装插件"), value: L10n.f("%@ 个", "\(n)"), mono: true)
                    }
                    if let m = app.overview?.model {
                        KeyValueRow(key: L10n.t("默认模型"), value: "\(m.provider)/\(m.model)", mono: true)
                    }
                    if let fl = app.me?.featureList, !fl.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.t("主机能力")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.muted)
                            FlowLayout(spacing: 6) {
                                ForEach(fl, id: \.self) { f in
                                    Pill(text: f, tone: .neutral)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                    if let cs = app.overview?.connectors, !cs.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.t("连接器")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.muted)
                            ForEach(cs) { c in
                                HStack(spacing: 6) {
                                    Circle().fill(c.status?.lowercased() == "connected" ? Palette.green : Palette.faint).frame(width: 6, height: 6)
                                    Text(c.name ?? c.id).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.text)
                                    Spacer()
                                    Text(c.status ?? "—").font(Typo.mono(11)).foregroundStyle(Palette.faint)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                    Button {
                        loadingOverview = true
                        Task {
                            await app.refreshOverview()
                            await app.refreshMe()
                            loadingOverview = false
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if loadingOverview { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
                            else { Image(systemName: "arrow.clockwise").font(Font.dshScaled(size: 11, weight: .semibold)) }
                            Text(L10n.t("刷新主机信息")).font(Font.dshScaled(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(Palette.accentInk)
                        .padding(.top, 2)
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(loadingOverview)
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
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("连接通道"), trailing: channelUpdatedText)
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    channelRow(.lan)
                    Rectangle().fill(Palette.line).frame(height: 0.7)
                    channelRow(.tailscale)
                    if showsLoopbackRow {
                        Rectangle().fill(Palette.line).frame(height: 0.7)
                        channelRow(.loopback)
                    }
                    Rectangle().fill(Palette.line).frame(height: 0.7)
                    channelActions
                    Text(L10n.t("同一 Wi‑Fi 下优先局域网直连；离开后自动切换到 Tailscale 远程，回到同一 Wi‑Fi 会自动切回，无需重新配对。"))
                        .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint)
                        .fixedSize(horizontal: false, vertical: true)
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
        HStack(spacing: 10) {
            Button {
                Task { await app.probeChannelsAndMaybeSwitch(manual: true) }
            } label: {
                HStack(spacing: 5) {
                    if app.channelProbing { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
                    else { Image(systemName: "arrow.clockwise").font(Font.dshScaled(size: 11, weight: .semibold)) }
                    Text(app.channelProbing ? L10n.t("检测中…") : L10n.t("重新检测通道")).font(Font.dshScaled(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(Palette.accentInk)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(Capsule().fill(Palette.accent.opacity(0.14)))
                .overlay(Capsule().stroke(Palette.accent.opacity(0.32), lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .disabled(app.channelProbing)
            .accessibilityIdentifier("settings.recheckChannels")

            Button {
                openSystemSettings()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "gearshape").font(Font.dshScaled(size: 11, weight: .semibold))
                    Text(L10n.t("系统设置")).font(Font.dshScaled(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(Capsule().fill(Palette.surface2))
                .overlay(Capsule().stroke(Palette.line, lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("settings.openSystemSettings")
            Spacer(minLength: 0)
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - this device

    private var thisDeviceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("这台手机"))
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "iphone").font(Font.dshScaled(size: 14, weight: .semibold)).foregroundStyle(Palette.accentInk)
                        if editingName {
                            TextField(L10n.t("设备名称"), text: $nameDraft)
                                .font(Font.dshScaled(size: 15, weight: .medium))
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
                                if savingName { ProgressView().controlSize(.mini).tint(.white) }
                                else { Text(L10n.t("保存")).font(Font.dshScaled(size: 12, weight: .semibold)) }
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(Palette.accent))
                            .buttonStyle(PressableStyle())
                            .disabled(savingName || nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button {
                                editingName = false
                                nameFocused = false
                                syncName()
                            } label: {
                                Text(L10n.t("取消")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                            }
                            .buttonStyle(PressableStyle())
                        } else {
                            Text(app.me?.displayName ?? app.store.deviceName)
                                .font(Font.dshScaled(size: 15, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                            Spacer(minLength: 4)
                            Button {
                                nameDraft = app.me?.displayName ?? app.store.deviceName
                                editingName = true
                                nameFocused = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "pencil").font(Font.dshScaled(size: 10, weight: .semibold))
                                    Text(L10n.t("改名")).font(Font.dshScaled(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(Palette.accentInk)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Capsule().fill(Palette.surface2))
                                .overlay(Capsule().stroke(Palette.line, lineWidth: 0.8))
                            }
                            .buttonStyle(PressableStyle())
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
                        HStack(spacing: 6) {
                            Image(systemName: "lock.fill").font(Font.dshScaled(size: 11)).foregroundStyle(Palette.amber)
                            Text(L10n.t("只读模式已开启：可浏览会话与结果，不能发送指令或审批。"))
                                .font(Font.dshScaled(size: 12)).foregroundStyle(Palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.amber.opacity(0.12)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.amber.opacity(0.32), lineWidth: 0.8))
                    }
                }
            }
        }
    }

    private func syncName() {
        if !editingName {
            nameDraft = app.me?.displayName ?? app.store.deviceName
            nameLoaded = true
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

    // MARK: - permissions

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("设备权限"), trailing: L10n.t("由桌面端分配 · 只读"))
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    let rows = app.me?.permissionRows ?? []
                    if rows.isEmpty {
                        Text(L10n.t("暂未获取到权限信息")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                            HStack(spacing: 8) {
                                Image(systemName: row.value ? "checkmark.circle.fill" : "xmark.circle")
                                    .font(Font.dshScaled(size: 13))
                                    .foregroundStyle(row.value ? (row.key == "readOnly" ? Palette.amber : Palette.green) : Palette.faint)
                                Text(row.label).font(Font.dshScaled(size: 13.5)).foregroundStyle(Palette.text)
                                Spacer(minLength: 8)
                                Text(row.value ? (row.key == "readOnly" ? L10n.t("已开启") : L10n.t("允许")) : L10n.t("不允许"))
                                    .font(Font.dshScaled(size: 12, weight: .medium))
                                    .foregroundStyle(row.value ? Palette.muted : Palette.faint)
                            }
                            .padding(.vertical, 7)
                            if idx < rows.count - 1 {
                                Rectangle().fill(Palette.line).frame(height: 0.7)
                            }
                        }
                    }
                }
            }
            Text(L10n.t("权限调整请在桌面端「手机连接」或网关管理面板进行，修改后手机端下次刷新即生效。"))
                .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint)
                .padding(.horizontal, 4)
        }
    }

    // MARK: - policy explanation

    private var policyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("审批与免确认"))
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.shield.fill").font(Font.dshScaled(size: 14)).foregroundStyle(Palette.accentInk)
                        Text(L10n.t("免确认模式跟随桌面端")).font(Font.dshScaled(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
                        Spacer(minLength: 4)
                        Pill(text: (app.me?.followsHost ?? true) ? L10n.t("跟随中") : L10n.t("已锁定逐次确认"), tone: (app.me?.followsHost ?? true) ? .accent : .amber)
                    }
                    Text(L10n.t("宿主策略为「免确认（auto）」时，工具调用直接运行，时间线显示「自动通过 · 未提醒」；宿主为逐次确认（ask）时，手机端会在工具卡下弹出内联确认卡，点按即生效，不再二次确认。"))
                        .font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        KeyValueRow(key: L10n.t("当前宿主策略"), value: hostPolicyLabel)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        KeyValueRow(key: L10n.t("手机可否切换"), value: (app.me?.canToggleAuto ?? false) ? L10n.t("桌面端已允许") : L10n.t("桌面端未允许"))
                    }
                    if app.isReadOnly {
                        Text(L10n.t("只读模式下强制逐次确认，免确认切换不可用。"))
                            .font(Font.dshScaled(size: 12)).foregroundStyle(Palette.amber)
                    }
                }
            }
        }
    }

    private var hostPolicyLabel: String {
        let auto = (app.me?.followHost ?? true) && !app.isReadOnly && (app.me?.followsHost == false ? false : (app.session?.hostAuto ?? false))
        // Effective host policy is reported by /me via followHost + session.hostApprovalPolicy; show neutral text when unknown.
        if app.overview == nil && app.session == nil { return L10n.t("未知") }
        if app.me?.followsHost == false { return L10n.t("强制逐次确认") }
        return auto ? L10n.t("免确认（auto）") : L10n.t("逐次确认（ask）")
    }

    // MARK: - devices

    private var devicesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("已配对设备"), trailing: L10n.f("%@ 台", "\(app.devices.count)"))
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    if app.devices.isEmpty {
                        HStack {
                            Text(L10n.t("暂无设备列表（下拉刷新或重试）")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.faint)
                            Spacer()
                            Button(L10n.t("刷新")) { reloadDevices() }.font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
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
    }

    private func deviceRow(_ d: DeviceInfo) -> some View {
        HStack(alignment: .center, spacing: 9) {
            StatusDot(color: (d.online ?? false) ? Palette.green : Palette.faint, pulsing: d.isSelf && (d.online ?? false))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(d.displayName).font(Font.dshScaled(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    if d.isSelf { Pill(text: L10n.t("本机"), tone: .accent) }
                    if (d.online ?? false) { Pill(text: L10n.t("在线"), tone: .green) }
                    if (d.online ?? false), let ch = d.channel, let kind = ChannelKind(rawValue: ch) {
                        Pill(text: kind.shortLabel, tone: kind == .lan ? .green : (kind == .tailscale ? .amber : .neutral))
                    }
                }
                HStack(spacing: 6) {
                    if let seen = d.lastSeenAt {
                        Text(L10n.f("最近 %@", "\(Fmt.relative(seen))")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                    }
                    if let c = d.connections, c > 0 {
                        Text(L10n.f("· %@ 连接", "\(c)")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                    }
                    if let p = d.permissions {
                        Text("· \(permSummary(p))").font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 6)
            if !d.isSelf {
                Button {
                    revokeTarget = d
                } label: {
                    Text(L10n.t("吊销")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.red)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Palette.red.opacity(0.12)))
                        .overlay(Capsule().stroke(Palette.red.opacity(0.32), lineWidth: 0.8))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(L10n.f("吊销 %@", "\(d.displayName)"))
            }
        }
        .padding(.vertical, 9)
    }

    private func permSummary(_ p: Permissions) -> String {
        var parts: [String] = []
        if p.readOnly ?? false { parts.append(L10n.t("只读")) }
        if p.allowInput ?? false { parts.append(L10n.t("输入")) }
        if p.allowApprove ?? false { parts.append(L10n.t("审批")) }
        if p.allowFiles ?? false { parts.append(L10n.t("文件")) }
        if p.allowTerminal ?? false { parts.append(L10n.t("终端")) }
        if p.allowToggleAuto ?? false { parts.append(L10n.t("可切免确认")) }
        return parts.isEmpty ? L10n.t("仅查看") : parts.joined(separator: " · ")
    }

    private func reloadDevices() {
        loadingDevices = true
        Task {
            await app.refreshDevices()
            loadingDevices = false
        }
    }

    // MARK: - danger zone

    private var dangerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("配对管理"))
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("解除配对会删除本机保存的访问令牌，并立即断开实时通道；下次使用需在桌面端重新生成 6 位配对码或扫码。"))
                        .font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        confirmUnpair = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "link.badge.plus").font(Font.dshScaled(size: 12, weight: .semibold))
                            Text(L10n.t("解除配对")).font(Font.dshScaled(size: 13.5, weight: .semibold))
                        }
                        .foregroundStyle(Palette.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.red.opacity(0.12)))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.red.opacity(0.32), lineWidth: 0.8))
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("settings.unpair")
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 4) {
            Text("dsh mobile 0.4.3 · API v\(app.me?.apiVersion ?? 1)")
                .font(Typo.mono(11)).foregroundStyle(Palette.faint)
            Text(L10n.t("局域网直连（同一 Wi‑Fi 优先）与 Tailscale 私有隧道自动切换，连接 Mac 上的 DeepSeek Harness"))
                .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }
}
