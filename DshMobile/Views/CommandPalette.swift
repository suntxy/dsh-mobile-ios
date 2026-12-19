import SwiftUI

/// 09 · 命令与技能面板：输入 `/` 时浮出在输入框上方，点选回填。
enum PalettePick: Equatable {
    case command(CommandItem)
    case skill(SkillItem)
}

struct CommandPalette: View {
    @EnvironmentObject var app: AppState
    var query: String
    var onPick: (PalettePick) -> Void
    var onClose: () -> Void

    private var needle: String {
        var q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        while q.hasPrefix("/") { q.removeFirst() }
        return q.lowercased()
    }

    private var cmds: [CommandItem] {
        if needle.isEmpty { return app.commands }
        return app.commands.filter {
            $0.name.lowercased().contains(needle) || ($0.description ?? "").lowercased().contains(needle)
        }
    }

    private var sks: [SkillItem] {
        if needle.isEmpty { return app.skills }
        return app.skills.filter {
            $0.name.lowercased().contains(needle) || ($0.description ?? "").lowercased().contains(needle)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "terminal").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.accentInk)
                    Text(L10n.t("命令与技能")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(Font.dshScaled(size: 10, weight: .bold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Palette.surface2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("关闭命令面板"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if cmds.isEmpty && sks.isEmpty {
                        EmptyHint(icon: "terminal", title: L10n.t("没有匹配的命令"), detail: L10n.t("试试 /compact、/review、/model，或直接发送文字指令"))
                    }
                    if !cmds.isEmpty {
                        groupLabel(L10n.t("命令"))
                        ForEach(cmds) { c in
                            row(icon: "terminal", tint: .accent, title: c.usage, subtitle: c.description ?? "", tag: L10n.t("命令")) {
                                onPick(.command(c))
                            }
                        }
                    }
                    if !sks.isEmpty {
                        groupLabel(L10n.t("技能"))
                        ForEach(sks) { s in
                            row(icon: "sparkles", tint: .purple, title: "/" + s.name, subtitle: s.description ?? "", tag: L10n.t("技能")) {
                                onPick(.skill(s))
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 250)

            HStack(spacing: 4) {
                Image(systemName: "hand.tap").font(Font.dshScaled(size: 10))
                Text(L10n.t("点选回填 · 发送即执行 · 点 ＋ 关闭")).font(Font.dshScaled(size: 10.5))
            }
            .foregroundStyle(Palette.faint)
            .padding(.horizontal, 12)
            .padding(.bottom, 9)
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.line2, lineWidth: 0.8))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
    }

    private func groupLabel(_ text: String) -> some View {
        Text(text)
            .font(Font.dshScaled(size: 10.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(Palette.faint)
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }

    private func row(icon: String, tint: Tone, title: String, subtitle: String, tag: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(Font.dshScaled(size: 12, weight: .semibold))
                    .foregroundStyle(tint.color)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.bg))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(Typo.monoBold(13))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(Font.dshScaled(size: 11.5))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(tag)
                    .font(Font.dshScaled(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.faint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Palette.surface2))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface2.opacity(0.45)))
        }
        .buttonStyle(PressableStyle())
    }
}
