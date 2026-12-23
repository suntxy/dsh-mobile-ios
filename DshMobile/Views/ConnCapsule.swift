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

/// dsh permission-preset selector. Its options and labels come from the host catalog
/// (`GET /permission-presets`) — the same entries, order and names as dsh's composer —
/// instead of a locally invented ask/auto toggle.
struct ModeCapsule: View {
    @EnvironmentObject var app: AppState
    var compact: Bool = false
    @State private var confirming: PermissionPresetOption?

    private var value: String { app.currentPermissionValue }
    private var title: String { app.currentPermissionLabel }
    private var options: [PermissionPresetOption] { app.permissionCatalog?.options ?? [] }
    private var interactive: Bool { app.canChangePermission && !options.isEmpty }

    var body: some View {
        Group {
            if interactive {
                Menu { menu } label: { capsuleLabel }
                    .buttonStyle(PressableStyle())
                    .disabled(app.permissionBusy)
                    .accessibilityIdentifier("mode.capsule")
                    .accessibilityLabel(L10n.f("权限：%@", title))
                    .accessibilityHint(L10n.t("点按切换权限"))
            } else {
                Button {
                    app.toast(app.canChangePermission ? L10n.t("当前宿主不支持权限预设") : L10n.t("桌面端未允许切换权限"), tone: .amber)
                } label: { capsuleLabel }
                    .buttonStyle(PressableStyle())
                    .disabled(app.permissionBusy)
                    .accessibilityIdentifier("mode.capsule")
                    .accessibilityLabel(L10n.f("权限：%@", title))
                    .accessibilityHint(L10n.t("桌面端未允许切换，仅可查看"))
            }
        }
        .sheet(item: $confirming) { option in
            PermissionConfirmSheet(option: option).environmentObject(app)
        }
    }

    @ViewBuilder
    private var menu: some View {
        ForEach(options) { option in
            Button {
                choose(option)
            } label: {
                Label(option.isAutoReview ? "\(option.displayName) EXP" : option.displayName,
                      systemImage: option.value == value ? "checkmark" : glyph(option.value))
            }
        }
    }

    private var capsuleLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: glyph(value)).font(Font.dshScaled(size: 10, weight: .semibold))
            Text(title)
                .font(Font.dshScaled(size: 11.5, weight: .semibold))
                .lineLimit(1)
            if interactive {
                Image(systemName: "chevron.up.chevron.down").font(Font.dshScaled(size: 8, weight: .bold)).opacity(0.7)
            } else {
                Image(systemName: "lock.fill").font(Font.dshScaled(size: 8, weight: .bold)).opacity(app.permissionBusy ? 0.9 : 0.55)
            }
        }
        .foregroundStyle(tone.color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(tone.bg))
        .overlay(Capsule().stroke(tone.stroke, lineWidth: 0.9))
        .opacity(interactive || app.permissionBusy ? 1 : 0.75)
    }

    private var tone: Tone {
        switch value {
        case "read-only": return .amber
        case "danger-full-access": return .red
        case "auto": return .purple
        case "workspace-write": return .accent
        default: return .neutral
        }
    }

    private func glyph(_ value: String) -> String {
        switch value {
        case "read-only": return "eye"
        case "workspace-write": return "square.and.pencil"
        case "danger-full-access": return "bolt.fill"
        case "auto": return "wand.and.stars"
        default: return "slider.horizontal.3"
        }
    }

    private func choose(_ option: PermissionPresetOption) {
        if option.value == value { return }
        if option.value == "danger-full-access" || option.value == "auto" {
            // dsh gates these two visible selections behind a risk acknowledgement.
            confirming = option
        } else {
            Task { await app.setPermissionPreset(option.value) }
        }
    }
}

/// dsh's two risky current-session selections: Full access / Auto review (experimental).
/// Checkbox + explicit confirm, mirroring dsh's RiskConfirmation dialog copy.
enum PermissionApplyScope {
    case currentSession
    case newSessionDefault
}

struct PermissionConfirmSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let option: PermissionPresetOption
    var scope: PermissionApplyScope = .currentSession
    @State private var acknowledged = false

    private var auto: Bool { option.value == "auto" }
    private var busy: Bool { scope == .newSessionDefault ? app.defaultsBusy : app.permissionBusy }
    private var title: String { auto ? L10n.t("确认启用自动审查（实验）？") : L10n.t("确认启用完全权限？") }
    private var detail: String {
        auto
        ? L10n.t("自动审查不使用沙箱。每次原生工具调用和 PTC 内层调用前，都会由与当前 agent 相同的模型进行审查；审查拒绝的调用由你批准或拒绝。此功能仍属实验性，可能误放行或误拒绝，并会消耗额外 token。")
        : L10n.t("启用完全权限后，智能体将减少确认步骤，并且可以直接执行更多操作，包括敏感操作、文件修改或外部命令。仅建议在你信任当前任务时使用。")
    }
    private var acknowledgeText: String { auto ? L10n.t("我已了解这些风险，并愿意继续") : L10n.t("我已了解风险，并愿意继续") }
    private var enableText: String { auto ? L10n.t("启用自动审查") : L10n.t("启用完全权限") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: auto ? "wand.and.stars" : "bolt.fill")
                    .font(Font.dshScaled(size: 15, weight: .semibold))
                    .foregroundStyle(auto ? Palette.purple : Palette.red)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill((auto ? Palette.purple : Palette.red).opacity(0.14)))
                Text(title)
                    .font(Font.dshScaled(size: 18, weight: .bold))
                    .foregroundStyle(Palette.text)
            }
            Text(detail)
                .font(Font.dshScaled(size: 13.5))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                acknowledged.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: acknowledged ? "checkmark.square.fill" : "square")
                        .font(Font.dshScaled(size: 18, weight: .semibold))
                        .foregroundStyle(acknowledged ? Palette.accentInk : Palette.faint)
                    Text(acknowledgeText)
                        .font(Font.dshScaled(size: 13, weight: .medium))
                        .foregroundStyle(Palette.text)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("permission.confirm.ack")
            .accessibilityValue(acknowledged ? "checked" : "unchecked")
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button(L10n.t("取消")) { dismiss() }
                    .buttonStyle(PressableStyle())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.surface2))
                    .foregroundStyle(Palette.text)
                    .accessibilityIdentifier("permission.confirm.cancel")
                Button {
                    Task {
                        let ok = scope == .newSessionDefault
                            ? await app.setDefaultPermissionPreset(option.value)
                            : await app.setPermissionPreset(option.value)
                        if ok { dismiss() }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if busy { ProgressView().controlSize(.mini).tint(.white) }
                        Text(enableText).font(Font.dshScaled(size: 13.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill((auto ? Palette.purple : Palette.red)))
                    .foregroundStyle(.white)
                }
                .buttonStyle(PressableStyle())
                .disabled(!acknowledged || busy)
                .opacity(acknowledged ? 1 : 0.45)
                .accessibilityIdentifier("permission.confirm.enable")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 22)
        .padding(.bottom, 14)
        .background(Palette.bg.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
