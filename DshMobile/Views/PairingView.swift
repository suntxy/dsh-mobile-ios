import SwiftUI
import UIKit

struct PairingView: View {
    @EnvironmentObject var app: AppState
    @State private var host: String = ""
    @State private var code: String = ""
    @State private var deviceName: String = ""
    @State private var showScanner = false
    @State private var pasteHint: String?
    @State private var showGuide = false
    @StateObject private var discovery = LanDiscovery()
    @FocusState private var focus: Field?

    private enum Field { case host, code, name }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if !app.savedPairings.isEmpty {
                    savedHostsCard
                }
                if app.savedPairings.isEmpty || showGuide {
                    onboardingGuide
                }
                nearbyCard
                channelCard
                pairCard
                if let err = app.pairingError {
                    ErrorBanner(text: err)
                }
                PrimaryButton(title: app.pairingBusy ? L10n.t("正在配对…") : L10n.t("连接并配对"), icon: "link", enabled: canSubmit, loading: app.pairingBusy) {
                    submit()
                }
                .accessibilityIdentifier("pair.submit")
                if !app.savedPairings.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showGuide.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showGuide ? "chevron.up" : "questionmark.circle")
                            Text(showGuide ? L10n.t("收起首次安装步骤") : L10n.t("查看首次安装步骤"))
                            Spacer()
                        }
                        .font(Font.dshScaled(size: 12.5, weight: .semibold))
                        .foregroundStyle(Palette.accentInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("pair.guide.toggle")
                }
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: PadLayout.pageMaxWidth)
        .background(Palette.bg.ignoresSafeArea())
        .onAppear {
            loadPrefill()
            discovery.start()
        }
        .onDisappear { discovery.stop() }
        .onChange(of: app.pairPrefill) { _, _ in loadPrefill() }
        .sheet(isPresented: $showScanner) {
            scannerSheet
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(L10n.t("完成")) { focus = nil }
                    .font(Font.dshScaled(size: 15, weight: .semibold))
                    .accessibilityIdentifier("keyboard.done")
            }
        }
    }

    // MARK: - sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.accent.opacity(0.2)).frame(width: 52, height: 52)
                    Image(systemName: "terminal.fill").font(Font.dshScaled(size: 22, weight: .semibold)).foregroundStyle(Palette.accentInk)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("dsh mobile").font(Font.dshScaled(size: 24, weight: .bold)).foregroundStyle(Palette.text)
                    Text(L10n.t("配对并连接你 Mac 上的 DeepSeek Harness")).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
                }
            }
        }
    }

    // MARK: - nearby Macs (Bonjour / LAN)

    // MARK: - first-run guide / remembered Macs

    private var savedHostsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.accentInk)
                    Text(L10n.t("已保存的电脑")).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Spacer()
                    Text(L10n.f("%@ 台", "\(app.savedPairings.count)")).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint)
                }
                Text(L10n.t("配对过的电脑会保存在这里。同一台电脑点一下就能重新连接，无需重新输入配对码。"))
                    .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) {
                    ForEach(app.savedPairings) { record in
                        Button {
                            Task { await app.reconnectSaved(record) }
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Palette.accent.opacity(0.12)).frame(width: 34, height: 34)
                                    Image(systemName: "desktopcomputer")
                                        .font(Font.dshScaled(size: 14, weight: .semibold)).foregroundStyle(Palette.accentInk)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.displayName).font(Font.dshScaled(size: 13.5, weight: .semibold))
                                        .foregroundStyle(Palette.text).lineLimit(1)
                                    Text(record.host).font(Typo.mono(11.5)).foregroundStyle(Palette.muted)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer(minLength: 4)
                                if app.pairingBusy {
                                    ProgressView().controlSize(.mini).tint(Palette.accentInk)
                                } else {
                                    Text(L10n.t("重新连接")).font(Font.dshScaled(size: 12, weight: .semibold))
                                        .foregroundStyle(Palette.accentInk)
                                    Image(systemName: "arrow.clockwise")
                                        .font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                                }
                            }
                            .padding(9)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 1))
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(app.pairingBusy)
                        .accessibilityIdentifier("pair.saved.\(record.id)")
                    }
                }
            }
        }
    }

    private var onboardingGuide: some View {
        Card {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.accentInk)
                    Text(L10n.t("首次使用 · 3 步连接 Mac")).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Spacer()
                    Text(L10n.t("约 2 分钟")).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint)
                }
                guideStep(1,
                          L10n.t("先在 Mac 的 DSH 里安装网关插件（默认没有）"),
                          L10n.t("DSH 默认没有网关插件。在 DSH 打开 设置 → 插件 → 安装，填入 https://github.com/suntxy/dsh-mobile-gateway；也可以终端运行下面的命令，装好后重启 DSH。"),
                          code: "dsh plugin --profile desktop add github:suntxy/dsh-mobile-gateway")
                guideStep(2,
                          L10n.t("在 DSH 里生成配对码"),
                          L10n.t("重启 DSH → 设置 → 手机连接 → 生成配对码（5 分钟内有效，只能用一次）。看不到「手机连接」说明插件没装好或 DSH 没重启。"))
                guideStep(3,
                          L10n.t("用手机连接"),
                          L10n.t("同一 Wi‑Fi 点「附近 Mac」；远程则扫码，或填地址和 6 位配对码，点「连接并配对」。"))
                Text(L10n.t("配对后手机会记住这台电脑；以后网络恢复可直接重连，不用再配对。"))
                    .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("pair.guide")
    }

    private func guideStep(_ n: Int, _ title: String, _ detail: String, code: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(Font.dshScaled(size: 11, weight: .bold)).foregroundStyle(Palette.accentInk)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Palette.accent.opacity(0.18)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Font.dshScaled(size: 14.5, weight: .semibold)).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                if let code {
                    Text(code)
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.text)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Palette.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.line, lineWidth: 0.8))
                        .textSelection(.enabled)
                }
            }
        }
    }

    // MARK: - nearby Macs (Bonjour / LAN)

    private var nearbyCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "wifi").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.accentInk)
                    Text(L10n.t("附近 Mac（同一 Wi‑Fi 自动发现）")).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Spacer()
                    Button {
                        discovery.refresh()
                    } label: {
                        HStack(spacing: 4) {
                            if discovery.state == "scanning" || discovery.state == "idle" {
                                ProgressView().controlSize(.mini).tint(Palette.accentInk)
                            }
                            Text(L10n.t("重新扫描")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                        }
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("pair.discovery.refresh")
                }
                if !discovery.hosts.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(discovery.hosts) { mac in
                            discoveredRow(mac)
                        }
                    }
                }
                if let note = discovery.note {
                    Text(note)
                        .font(Font.dshScaled(size: 11.5)).foregroundStyle(discovery.state == "permission" ? Palette.amber : Palette.muted)
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                } else if discovery.hosts.isEmpty {
                    Text(discovery.state == "scanning" || discovery.state == "idle"
                         ? L10n.t("正在扫描同一 Wi‑Fi 下的 Mac…（首次使用请允许「本地网络」权限）")
                         : L10n.t("未发现附近 Mac。请确认 Mac 与 iPhone 在同一 Wi‑Fi，且桌面端「手机连接」已开启局域网直连；也可以扫描二维码、粘贴配对链接，或在下方手动输入地址。"))
                        .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
                if !discovery.hosts.isEmpty {
                    Text(L10n.t("点击即可填入局域网地址并自动测试；配对后 App 会优先局域网直连，失败时自动回退 Tailscale。"))
                        .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineSpacing(2)
                }
            }
        }
    }

    private func discoveredRow(_ mac: DiscoveredMac) -> some View {
        let selected = host == mac.origin
        return Button {
            selectDiscovered(mac)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Palette.accent.opacity(selected ? 0.22 : 0.12)).frame(width: 34, height: 34)
                    Image(systemName: "desktopcomputer").font(Font.dshScaled(size: 14, weight: .semibold)).foregroundStyle(Palette.accentInk)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(mac.deviceName).font(Font.dshScaled(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                        Pill(text: mac.versionLabel, tone: .neutral)
                        if selected { Pill(text: L10n.t("已选择"), tone: .green) }
                    }
                    Text(mac.origin).font(Typo.mono(11.5)).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "arrow.right.circle")
                    .font(Font.dshScaled(size: 16)).foregroundStyle(selected ? Palette.green : Palette.accentInk)
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Palette.accent.opacity(0.10) : Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Palette.accent.opacity(0.6) : Palette.line, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("pair.nearby.\(mac.id)")
    }

    private func selectDiscovered(_ mac: DiscoveredMac) {
        host = mac.origin
        app.hostProbe = nil
        app.pairLinkEndpoints = []
        pasteHint = nil
        if code.count == 6 { focus = nil } else { focus = .code }
        Task { await app.probeHost(mac.origin) }
    }

    private var channelCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.accentInk)
                    Text(L10n.t("主机地址")).font(Font.dshScaled(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Spacer()
                    Button {
                        Task { await app.probeHost(host) }
                    } label: {
                        HStack(spacing: 4) {
                            if app.probing { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
                            Text(L10n.t("测试连接")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                        }
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("pair.probe")
                }
                TextField("", text: $host, prompt: Text(L10n.t("http://192.168.31.110:30800 或 https://你的-mac.tailxxxx.ts.net/dsh-mobile")).foregroundStyle(Palette.faint))
                    .font(Typo.mono(13))
                    .foregroundStyle(Palette.text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .focused($focus, equals: .host)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(focus == .host ? Palette.accent.opacity(0.8) : Palette.line, lineWidth: 1))
                    .onChange(of: host) { _, _ in app.hostProbe = nil }
                    .accessibilityIdentifier("pair.host")

                if let probe = app.hostProbe {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: probe.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .font(Font.dshScaled(size: 12)).foregroundStyle(probe.ok ? Palette.green : Palette.red).padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(probe.title).font(Font.dshScaled(size: 12.5, weight: .semibold)).foregroundStyle(probe.ok ? Palette.green : Palette.red)
                            Text(probe.detail).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill((probe.ok ? Palette.green : Palette.red).opacity(0.09)))
                }
                Text(L10n.t("同一 Wi‑Fi 下点选上方「附近 Mac」即可自动填入局域网地址（明文 HTTP，优先直连）；远程时使用 Tailscale 地址（自动复用已开放端口，无需手动配置）；只填裸域名会自动尝试 /dsh-mobile；模拟器可用 http://127.0.0.1:30800"))
                    .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineSpacing(2)
            }
        }
    }

    private var pairCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    GhostButton(title: L10n.t("扫码配对"), icon: "qrcode.viewfinder", tone: .accent) { showScanner = true }
                    GhostButton(title: L10n.t("粘贴配对链接"), icon: "doc.on.clipboard") { pasteFromClipboard() }
                    Spacer()
                }
                if let pasteHint {
                    Text(pasteHint).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.amber)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("6 位配对码")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                    TextField("000000", text: $code)
                        .font(Font.dshScaled(size: 30, weight: .bold, design: .monospaced))
                        .tracking(10)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Palette.text)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focus, equals: .code)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(focus == .code ? Palette.accent.opacity(0.8) : Palette.line, lineWidth: 1))
                        .onChange(of: code) { _, newValue in
                            let digits = String(newValue.filter { $0.isNumber }.prefix(6))
                            if digits != newValue { code = digits }
                        }
                        .accessibilityIdentifier("pair.code")
                    Text(L10n.t("先在 Mac 的 DSH 安装网关插件（见上方第 1 步），再打开 设置 → 手机连接 → 生成配对码（5 分钟内有效，仅可使用一次）"))
                        .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("设备名称")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                    TextField("iPhone", text: $deviceName)
                        .font(Font.dshScaled(size: 14))
                        .foregroundStyle(Palette.text)
                        .focused($focus, equals: .name)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 1))
                        .accessibilityIdentifier("pair.name")
                    Text(L10n.t("会显示在桌面端「已配对设备」与活动日志中"))
                        .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }
            }
        }
    }

    private var scannerSheet: some View {
        ZStack(alignment: .topTrailing) {
            QRScannerView { value in
                showScanner = false
                applyScanned(value)
            }
            .ignoresSafeArea()
            Button {
                showScanner = false
            } label: {
                Image(systemName: "xmark")
                    .font(Font.dshScaled(size: 14, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Palette.surface3.opacity(0.9)))
            }
            .padding(.top, 14)
            .padding(.trailing, 16)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - logic

    private var canSubmit: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && code.count == 6 && !app.pairingBusy
    }

    private func loadPrefill() {
        if let prefill = app.pairPrefill {
            host = prefill.host
            code = String(prefill.code.filter { $0.isNumber }.prefix(6))
            app.pairPrefill = nil
            pasteHint = nil
        }
        if host.isEmpty, !app.pairHost.isEmpty { host = app.pairHost }
        if deviceName.isEmpty {
            deviceName = app.store.deviceName.isEmpty ? app.defaultDeviceName() : app.store.deviceName
        }
    }

    private func submit() {
        focus = nil
        Task { await app.pair(host: host, code: code, deviceName: deviceName) }
    }

    private func pasteFromClipboard() {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            pasteHint = L10n.t("剪贴板为空 · 请先在桌面端点「复制配对链接」")
            return
        }
        applyScanned(raw)
    }

    private func applyScanned(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("dshmobile://") {
            let comps = URLComponents(string: text)
            let h = comps?.queryItems?.first(where: { $0.name == "host" })?.value ?? ""
            let c = comps?.queryItems?.first(where: { $0.name == "code" })?.value ?? ""
            let ep = comps?.queryItems?.first(where: { $0.name == "endpoints" })?.value ?? ""
            if !h.isEmpty { host = (h.removingPercentEncoding ?? h) }
            if !c.isEmpty { code = String(c.filter { $0.isNumber }.prefix(6)) }
            let rawEndpoints = ep.split(separator: ",").map { item -> String in
                let s = String(item).trimmingCharacters(in: .whitespacesAndNewlines)
                return s.removingPercentEncoding ?? s
            }
            app.pairLinkEndpoints = AppState.normalizeCandidates(rawEndpoints)
            pasteHint = nil
            app.hostProbe = nil
            if code.count == 6 { focus = nil }
            else { focus = .code }
            return
        }
        // Bare 6-digit code
        let digits = String(text.filter { $0.isNumber })
        if digits.count == 6, !text.contains("."), !text.contains("://"), !text.contains(":") {
            code = digits
            pasteHint = nil
            return
        }
        // Otherwise treat as a host / URL.
        if text.contains(".") || text.contains("://") || text.hasPrefix("http") {
            host = APIClient.normalizeHost(text)
            pasteHint = L10n.t("已填入主机地址 · 还需要输入 6 位配对码")
            app.hostProbe = nil
            focus = .code
            return
        }
        pasteHint = L10n.t("无法识别剪贴板内容 · 需要 dshmobile://pair?host=…&code=… 形式的配对链接")
    }
}
