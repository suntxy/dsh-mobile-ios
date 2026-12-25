import SwiftUI

/// Interactive `ask_user_question` / plan-review card pinned above the composer.
/// The host turn is blocked until every question gets a selection or a written answer.
struct QuestionCard: View {
    @EnvironmentObject var app: AppState
    let pending: PendingQuestion
    @State private var selected: [String: Set<String>] = [:]
    @State private var custom: [String: String] = [:]
    @State private var skipped: Set<String> = []
    @State private var sending = false
    @State private var errorText: String?

    private var accent: Tone { pending.isPlanReview ? .purple : .accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: pending.isPlanReview ? "list.clipboard.fill" : "questionmark.bubble.fill")
                    .font(Font.dshScaled(size: 12, weight: .semibold))
                    .foregroundStyle(accent.color)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7).fill(accent.color.opacity(0.16)))
                Text(pending.headline)
                    .font(Font.dshScaled(size: 13, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .accessibilityIdentifier("question.card")
                if pending.questions.count > 1 {
                    Text(L10n.f("%@ 个问题", "\(pending.questions.count)"))
                        .font(Font.dshScaled(size: 10.5, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                }
                Spacer(minLength: 4)
                if pending.isPlanReview {
                    Pill(text: L10n.t("Plan 审查"), tone: .purple)
                }
            }
            if pending.state == "continued" {
                HStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath").font(Font.dshScaled(size: 10.5, weight: .semibold))
                    Text(L10n.t("已继续工作，仍可回答"))
                        .font(Font.dshScaled(size: 11.5, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Palette.amber)
                .accessibilityIdentifier("question.continued")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(pending.questions) { q in
                        questionBody(q)
                    }
                }
            }
            .frame(maxHeight: pending.isPlanReview ? 300 : 320)
            if let errorText {
                Text(errorText).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.red)
                    .accessibilityIdentifier("question.error")
            }
            Button {
                submit()
            } label: {
                HStack(spacing: 6) {
                    if sending { ProgressView().controlSize(.mini).tint(Palette.onAccent) }
                    else { Image(systemName: "paperplane.fill").font(Font.dshScaled(size: 11, weight: .semibold)) }
                    Text(sending ? L10n.t("正在提交…") : L10n.t("提交回答")).font(Font.dshScaled(size: 13, weight: .semibold))
                }
                .foregroundStyle(canSubmit ? Palette.onAccent : Palette.faint)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 11).fill(canSubmit ? Palette.accent : Palette.surface3))
            }
            .buttonStyle(PressableStyle())
            .disabled(!canSubmit || sending)
            .accessibilityIdentifier("question.submit")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(accent.color.opacity(0.38), lineWidth: 1))
        .shadow(color: Color.black.opacity(Palette.isDark ? 0.35 : 0.10), radius: 14, y: 5)
    }

    @ViewBuilder
    private func questionBody(_ q: UserQuestionItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let header = q.header, !header.isEmpty {
                Text(header).font(Font.dshScaled(size: 10.5, weight: .bold)).tracking(0.6).foregroundStyle(accent.color)
            }
            if let detail = q.detail, !detail.isEmpty, pending.isPlanReview {
                MarkdownText(text: detail, baseSize: 13.5)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
                    .textSelection(.enabled)
            }
            if !q.question.isEmpty {
                Text(q.question)
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("question.prompt.\(q.id)")
            }
            if let detail = q.detail, !detail.isEmpty, !pending.isPlanReview {
                Text(detail).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let options = q.options, !options.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(options.enumerated()), id: \.offset) { idx, opt in
                        optionRow(q, opt, index: idx)
                    }
                }
            }
            if pending.isPlanReview {
                Text(L10n.t("补充说明会作为修改建议，不会批准当前计划"))
                    .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
            }
            TextField(L10n.t((q.options ?? []).isEmpty ? "输入你的答案" : "补充说明（可选）"), text: Binding(
                get: { custom[q.id] ?? "" },
                set: {
                    custom[q.id] = $0
                    if !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { skipped.remove(q.id) }
                }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .font(Font.dshScaled(size: 13))
            .lineLimit(1...3)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 0.8))
            .accessibilityIdentifier("question.custom.\(q.id)")
            .disabled(skipped.contains(q.id))

            // DSH canonical semantics: an empty answer batch item means the user explicitly
            // skipped this question; the Agent continues without treating it as permission.
            Button {
                if skipped.contains(q.id) {
                    skipped.remove(q.id)
                } else {
                    skipped.insert(q.id)
                    selected[q.id] = []
                    custom[q.id] = ""
                    errorText = nil
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: skipped.contains(q.id) ? "arrow.uturn.backward.circle.fill" : "forward.end.circle")
                        .font(Font.dshScaled(size: 11, weight: .medium))
                    Text(skipped.contains(q.id) ? L10n.t("已跳过 · 点按恢复") : L10n.t("跳过此题"))
                        .font(Font.dshScaled(size: 11.5, weight: .medium))
                }
                .foregroundStyle(skipped.contains(q.id) ? Palette.amber : Palette.muted)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("question.skip.\(q.id)")
            .accessibilityValue(skipped.contains(q.id) ? L10n.t("已跳过") : L10n.t("未跳过"))
        }
    }

    /// Canonical DSH submission value: `(Recommended)` / `(推荐)` is display-only.
    static func canonicalLabel(_ raw: String) -> String {
        let pattern = #"\s*(?:\((?:recommended|推荐)\)|（(?:recommended|推荐)）)\s*$"#
        let stripped = raw.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : stripped
    }

    private func optionRow(_ q: UserQuestionItem, _ opt: UserQuestionOption, index: Int) -> some View {
        let on = selected[q.id]?.contains(opt.label) == true
        let multi = q.multiSelect == true
        let displayLabel = Self.canonicalLabel(opt.label)
        let recommended = displayLabel != opt.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return Button {
            skipped.remove(q.id)
            var set = selected[q.id] ?? []
            if on {
                set.remove(opt.label)
                if !multi, !(custom[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    set.removeAll()
                }
            } else if multi {
                set.insert(opt.label)
            } else {
                set = [opt.label]
            }
            selected[q.id] = set
            errorText = nil
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: multi ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"))
                    .font(Font.dshScaled(size: 15, weight: .medium))
                    .foregroundStyle(on ? Palette.accentInk : Palette.muted)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(displayLabel).font(Font.dshScaled(size: 13.5, weight: on ? .semibold : .regular)).foregroundStyle(Palette.text)
                        if recommended {
                            Text(L10n.t("推荐"))
                                .font(Font.dshScaled(size: 9.5, weight: .semibold))
                                .foregroundStyle(Palette.accentInk)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.accent.opacity(0.12)))
                        }
                    }
                    if let d = opt.description, !d.isEmpty {
                        Text(d).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Palette.accent.opacity(0.14) : Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Palette.accent.opacity(0.65) : Palette.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("question.option.\(q.id).\(index)")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityValue(on ? L10n.t("已选择") : L10n.t("未选择"))
    }

    private var canSubmit: Bool {
        guard !pending.questions.isEmpty else { return false }
        for q in pending.questions {
            if skipped.contains(q.id) { continue }
            let picked = !(selected[q.id] ?? []).isEmpty
            let written = !(custom[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !picked && !written { return false }
        }
        return true
    }

    private func submit() {
        guard canSubmit, !sending else { return }
        let answers: [QuestionAnswer] = pending.questions.map { q in
            if skipped.contains(q.id) { return QuestionAnswer(id: q.id, selected: [], custom: nil) }
            let picked = (selected[q.id] ?? []).map(Self.canonicalLabel)
            let text = (custom[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let multi = q.multiSelect == true
            // Match DSH's composer: a single-select custom answer replaces the chosen option,
            // a multi-select custom answer accompanies selections, and skipped sends nothing.
            let selectedLabels: [String] = (!multi && !text.isEmpty) ? [] : (multi ? Array(picked) : Array(picked.prefix(1)))
            return QuestionAnswer(id: q.id, selected: selectedLabels, custom: text.isEmpty ? nil : text)
        }
        errorText = nil
        sending = true
        Task {
            let ok = await app.submitQuestionAnswer(pending, answers: answers)
            sending = false
            if !ok { errorText = L10n.t("回答未提交成功，请重试") }
        }
    }
}
