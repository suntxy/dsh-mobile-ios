import SwiftUI

/// Top-bar connection pill: 在线 · 延迟 / 连接中 / 重连中 / 已断开.
struct ConnCapsule: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        Button {
            switch app.conn {
            case .online(let ms):
                app.toast(L10n.f("已连接 %@ · 延迟 %@ ms", "\(app.hostInfo?.displayName ?? L10n.t("主机"))", "\(ms ?? 0)"), tone: .green)
            default:
                Task { await app.retryConnection() }
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(tone.color).frame(width: 6, height: 6)
                Text(label).font(Font.dshScaled(size: 11.5, weight: .semibold)).foregroundStyle(tone.color)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(tone.bg))
            .overlay(Capsule().stroke(tone.stroke, lineWidth: 0.8))
        }
        .buttonStyle(PressableStyle())
    }

    private var tone: Tone {
        switch app.conn {
        case .online: return .green
        case .connecting, .reconnecting: return .amber
        case .offline: return .red
        }
    }

    private var label: String {
        switch app.conn {
        case .online(let ms):
            if let ms { return L10n.f("在线 · %@ms", "\(ms)") }
            return L10n.t("在线")
        case .connecting: return L10n.t("连接中…")
        case .reconnecting: return L10n.t("重连中…")
        case .offline: return L10n.t("已断开")
        }
    }
}

/// Approval-mode pill used in the timeline top bar and the composer context bar (two entry points).
struct ModeCapsule: View {
    @EnvironmentObject var app: AppState
    var compact: Bool = false

    var body: some View {
        let auto = app.currentPolicy == "auto"
        let tone: Tone = auto ? .green : .amber
        let enabled = app.canToggleMode
        Button {
            if enabled {
                Task { await app.toggleMode() }
            } else {
                app.toast(L10n.t("桌面端未允许切换免确认 · 仅可查看"), tone: .amber)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: auto ? "bolt.fill" : "shield.lefthalf.filled").font(Font.dshScaled(size: 10, weight: .semibold))
                Text(auto ? (compact ? L10n.t("免确认") : L10n.t("免确认 · 直接运行")) : L10n.t("逐次确认"))
                    .font(Font.dshScaled(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                if enabled {
                    Image(systemName: "chevron.up.chevron.down").font(Font.dshScaled(size: 8, weight: .bold)).opacity(0.7)
                } else {
                    Image(systemName: "lock.fill").font(Font.dshScaled(size: 8, weight: .bold)).opacity(app.modeBusy ? 0.9 : 0.55)
                }
            }
            .foregroundStyle(tone.color)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(tone.bg))
            .overlay(Capsule().stroke(tone.stroke, lineWidth: 0.9))
            .opacity(enabled || app.modeBusy ? 1 : 0.75)
        }
        .buttonStyle(PressableStyle())
        .disabled(app.modeBusy)
        .accessibilityIdentifier("mode.capsule")
        .accessibilityLabel(auto ? L10n.t("审批模式：免确认") : L10n.t("审批模式：逐次确认"))
        .accessibilityHint(enabled ? L10n.t("点按切换") : L10n.t("桌面端未允许切换，仅可查看"))
    }
}
