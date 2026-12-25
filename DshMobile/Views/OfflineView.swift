import SwiftUI

struct OfflineView: View {
    @EnvironmentObject var app: AppState
    var reason: OfflineReason
    var cold: Bool

    @State private var retrying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 30)
            HStack {
                Spacer()
                ZStack {
                    Circle().fill(Palette.red.opacity(0.12)).frame(width: 92, height: 92)
                    Circle().stroke(Palette.red.opacity(0.35), lineWidth: 1).frame(width: 92, height: 92)
                    Image(systemName: "wifi.slash")
                        .font(Font.dshScaled(size: 34, weight: .medium))
                        .foregroundStyle(Palette.red)
                }
                Spacer()
            }
            .padding(.bottom, 22)

            Text(reason.title)
                .font(Font.dshScaled(size: 24, weight: .bold))
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .center)
            Text(reason.detail)
                .font(Font.dshScaled(size: 14))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 8)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .center)

            if !reason.host.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "link").font(Font.dshScaled(size: 11))
                    Text(reason.host).font(Typo.mono(12)).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(Palette.surface2))
                .overlay(Capsule().stroke(Palette.line, lineWidth: 0.8))
                .padding(.top, 14)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("排查清单")).font(Font.dshScaled(size: 12, weight: .semibold)).tracking(0.6).foregroundStyle(Palette.faint)
                    checkRow(L10n.t("Mac 是否处于唤醒状态（可运行 caffeinate -dimsu 防止休眠）"))
                    checkRow(L10n.t("手机与 Mac 是否在同一 Wi‑Fi（局域网直连需要同一路由器且未开启 AP 隔离；公共 Wi‑Fi 请改用 Tailscale）"))
                    checkRow(L10n.t("是否允许 dsh mobile 访问「本地网络」（系统设置 → 隐私与安全性 → 本地网络；首次打开 App 时会请求）"))
                    checkRow(L10n.t("Tailscale 是否已连接（iPhone 与 Mac 在同一 tailnet 且在线，用于外出远程回退）"))
                    checkRow(L10n.t("桌面端 DeepSeek Harness 正在运行，且「设置 → 手机连接」中局域网直连或 Tailscale 通道状态为「已就绪」"))
                    checkRow(L10n.t("若通道未就绪：确认 Mac 已连 Wi‑Fi 或登录 Tailscale，再点桌面端「重新检测通道」；App 会自动在局域网与 Tailscale 候选地址间切换"))
                    checkRow(L10n.f("在 Safari 打开 %@/mobile-api/v1/health 应返回 JSON（主机地址为桌面端显示的完整访问地址）", "\(reason.host.isEmpty ? L10n.t("主机地址") : reason.host)"))
                }
            }
            .padding(.top, 22)

            Spacer(minLength: 16)

            PrimaryButton(title: retrying ? L10n.t("正在重试…") : L10n.t("重试连接"), icon: "arrow.clockwise", loading: retrying) {
                Task {
                    retrying = true
                    await app.retryConnection()
                    retrying = false
                }
            }
            .padding(.bottom, 10)

            Button {
                app.unpair()
            } label: {
                Text(L10n.t("返回配对页（重新配对）"))
                    .font(Font.dshScaled(size: 13, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(PressableStyle())
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
        .frame(maxWidth: PadLayout.offlineMaxWidth)
    }

    private func checkRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "circle").font(Font.dshScaled(size: 9)).foregroundStyle(Palette.faint).padding(.top, 3)
            Text(text).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}
