import SwiftUI

// MARK: - Blinking cursor (streaming tail)

struct BlinkingCursor: View {
    @State private var on = true

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Palette.accentInk)
            .frame(width: 7, height: 15)
            .opacity(on ? 1 : 0.15)
            .onAppear {
                guard AppMotion.enabled else { return }
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                    on.toggle()
                }
            }
    }
}

// MARK: - Thinking block (collapsible)

struct ThinkingBlock: View {
    let text: String
    let streaming: Bool
    @State private var expanded = false

    private var preview: String {
        let line = text.split(whereSeparator: { $0 == "\n" }).first.map(String.init) ?? ""
        return line.trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if streaming {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "brain").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.purple)
                        Text(L10n.t("正在思考…")).font(Font.dshScaled(size: 12.5, weight: .semibold)).foregroundStyle(Palette.purple)
                        Spacer()
                        Text(L10n.f("%@ 字", "\(text.count)")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                    }
                    Text(text)
                        .font(Font.dshScaled(size: 12.5))
                        .foregroundStyle(Palette.muted)
                        .lineSpacing(2)
                        .lineLimit(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.purple.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.purple.opacity(0.22), lineWidth: 0.8))
            } else {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "brain").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.purple)
                        Text(L10n.t("思考过程")).font(Font.dshScaled(size: 12.5, weight: .semibold)).foregroundStyle(Palette.muted)
                        if !expanded && !preview.isEmpty {
                            Text("· \(preview)")
                                .font(Font.dshScaled(size: 11.5))
                                .foregroundStyle(Palette.faint)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(expanded ? L10n.t("收起") : L10n.t("展开"))
                            .font(Font.dshScaled(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.faint)
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(Font.dshScaled(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.faint)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())

                if expanded {
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Palette.purple.opacity(0.55)).frame(width: 2.5)
                        Text(text)
                            .font(Font.dshScaled(size: 12.5))
                            .foregroundStyle(Palette.muted)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                }
            }
        }
    }
}

// MARK: - Tool card (03 / 05 / 07)

struct ToolCard: View {
    @EnvironmentObject var app: AppState
    let item: ToolItem
    @State private var expanded = false

    private var waiting: Bool { item.status == .waitingApproval }

    private var toolIcon: String { item.iconName }

    private var cmdColor: Color {
        if item.isError || (item.exitCode ?? 0) != 0 { return Palette.red.opacity(0.9) }
        return Palette.muted
    }

    private var previewText: String? {
        guard let raw = item.resultText, !raw.isEmpty else { return nil }
        if expanded { return raw }
        let lines = raw.components(separatedBy: "\n")
        if lines.count > 7 { return lines.prefix(7).joined(separator: "\n") + "\n…" }
        return raw
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header

            if let cmd = item.command, !cmd.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("$").font(Typo.mono(12)).foregroundStyle(Palette.faint)
                    Text(cmd)
                        .font(Typo.mono(12))
                        .foregroundStyle(Palette.accentInk.opacity(0.92))
                        .lineSpacing(2)
                        .lineLimit(expanded ? nil : 3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.codeBg))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Palette.line, lineWidth: 0.6))
            }

            if let preview = previewText {
                resultBox(preview)
            } else if item.approval == nil {
                if let r = item.resolved, r.decision == "deny" {
                    Text(L10n.t("已拒绝 · 命令未执行，未产生任何修改")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
                } else if let r = item.resolved, r.decision == "cancelled" || r.decision == "delegated" {
                    Text(L10n.t("已取消 · 命令未执行")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
                } else if item.resolved == nil && item.status == .running {
                    Text(L10n.t("正在执行…")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
                }
            }

            if item.approval == nil, let r = item.resolved {
                decisionTrace(r)
            }

            if item.showAutoBadge {
                HStack(spacing: 6) {
                    Pill(text: L10n.t("自动通过 · 未提醒"), tone: .green, icon: "bolt.fill")
                    Text(L10n.t("会话免确认 · 未弹审批直接运行")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }
            }

            if let footer = footerText {
                Text(footer).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
            }

            if let a = item.approval {
                InlineApprovalCard(approval: a)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(waiting ? Palette.amber.opacity(0.45) : Palette.line, lineWidth: 1)
        )
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: toolIcon)
                .font(Font.dshScaled(size: 12, weight: .semibold))
                .foregroundStyle(Palette.accentInk)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.surface2))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Palette.line, lineWidth: 0.6))
            Text(item.name)
                .font(Typo.monoBold(13))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
            statusBadge
            Spacer(minLength: 4)
            if let d = item.durationMs {
                Text(Fmt.duration(d)).font(Typo.mono(11)).foregroundStyle(Palette.faint)
            }
            if let code = item.exitCode {
                Text("exit \(code)")
                    .font(Typo.monoBold(11))
                    .foregroundStyle(code == 0 ? Palette.green : Palette.red)
            }
            if item.hasResult {
                Image(systemName: "chevron.right").font(Font.dshScaled(size: 10, weight: .semibold)).foregroundStyle(Palette.faint)
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch item.status {
        case .waitingApproval:
            Pill(text: L10n.t("等待确认"), tone: .amber, icon: "shield.fill", filled: true)
        case .running:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini).tint(Palette.accentInk)
                Text(L10n.t("运行中")).font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.accentInk)
            }
        case .done:
            Pill(text: L10n.t("已完成"), tone: .green, icon: "checkmark")
        case .failed:
            Pill(text: L10n.t("失败"), tone: .red, icon: "xmark")
        case .denied:
            Pill(text: L10n.t("已拒绝"), tone: .red, icon: "xmark")
        case .cancelled:
            Pill(text: L10n.t("已取消"), tone: .neutral, icon: "xmark")
        }
    }

    // MARK: result preview

    private func resultBox(_ preview: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(preview)
                    .font(Typo.mono(11.5))
                    .foregroundStyle(cmdColor)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if item.truncated {
                    HStack(spacing: 3) {
                        Image(systemName: "scissors").font(Font.dshScaled(size: 9, weight: .semibold))
                        Text(L10n.t("实时预览已截断")).font(Font.dshScaled(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Palette.amber)
                }
                Spacer(minLength: 0)
                if let rid = item.resultId, !rid.isEmpty {
                    Button {
                        app.openRoute(.result(rid))
                    } label: {
                        HStack(spacing: 3) {
                            Text(L10n.t("查看完整输出")).font(Font.dshScaled(size: 11.5, weight: .semibold))
                            Image(systemName: "arrow.up.right").font(Font.dshScaled(size: 9, weight: .bold))
                        }
                        .foregroundStyle(Palette.accentInk)
                        .padding(.vertical, 2)
                        .padding(.leading, 6)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("tool.openResult")
                } else {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        Text(expanded ? L10n.t("收起") : L10n.t("展开全部"))
                            .font(Font.dshScaled(size: 11.5, weight: .semibold))
                            .foregroundStyle(Palette.accentInk)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(PressableStyle())
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.codeBg))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Palette.line, lineWidth: 0.6))
    }

    // MARK: decision trace

    private func decisionTrace(_ r: ResolvedApproval) -> some View {
        let tone: Tone = r.isDeny ? .neutral : (r.decision == "allow_session" ? .amber : .green)
        let icon: String = r.isDeny ? "xmark" : "checkmark"
        return HStack(spacing: 6) {
            Pill(text: r.label, tone: tone, icon: icon)
            Text(traceSource(r)).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
            Spacer(minLength: 0)
        }
        .accessibilityIdentifier("tool.decisionTrace")
    }

    private func traceSource(_ r: ResolvedApproval) -> String {
        var parts: [String] = []
        switch (r.by ?? "").lowercased() {
        case "mobile", "ios", "phone": parts.append(L10n.t("来自手机"))
        case "host", "desktop", "mac": parts.append(L10n.t("来自桌面端"))
        case "auto": parts.append(L10n.t("自动通过"))
        default:
            if let b = r.by, !b.isEmpty, b != "allow-session" { parts.append(b) }
        }
        if r.alreadyDecided { parts.append(L10n.t("幂等重放 · 未重复执行")) }
        if r.decision == "cancelled" { parts.append(L10n.t("未执行")) }
        if r.decision == "delegated" { parts.append(L10n.t("等待桌面端决定")) }
        return parts.joined(separator: " · ")
    }

    private var footerText: String? {
        if waiting { return L10n.t("决定后才会执行 · 见下方确认卡") }
        if item.status == .running { return L10n.t("正在执行 · 完成后自动刷新") }
        return nil
    }
}

// MARK: - Inline approval card (04)

struct InlineApprovalCard: View {
    @EnvironmentObject var app: AppState
    let approval: Approval

    private var busy: Bool { app.decisionsInFlight.contains(approval.aid) }

    private var riskTone: Tone {
        switch (approval.risk ?? "").lowercased() {
        case "high", "critical", "danger", "destructive": return .red
        case "medium", "write", "moderate": return .amber
        case "low", "read": return .green
        default: return .neutral
        }
    }

    private var riskLabel: String {
        let raw = (approval.risk ?? "").trimmingCharacters(in: .whitespaces)
        switch raw.lowercased() {
        case "high", "critical", "danger", "destructive": return L10n.t("高风险")
        case "medium", "write", "moderate": return L10n.t("写操作 · 需谨慎")
        case "low", "read": return L10n.t("低风险")
        case "": return L10n.t("待确认")
        default: return raw
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(Font.dshScaled(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.amber)
                Text(L10n.f("需要确认 · %@", "\(approval.tool)"))
                    .font(Font.dshScaled(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.amber)
                    .lineLimit(1)
                    .accessibilityIdentifier("approval.card")
                Spacer(minLength: 4)
                Pill(text: riskLabel, tone: riskTone, filled: riskTone != .neutral)
            }

            if let cmd = approval.command, !cmd.isEmpty {
                Text(cmd)
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.text)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.codeBg))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Palette.amber.opacity(0.22), lineWidth: 0.6))
            }

            if let reason = approval.reason, !reason.isEmpty {
                InlineMarkdown(text: reason)
                    .font(Font.dshScaled(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                decide("allow")
            } label: {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.mini).tint(Palette.onAccent)
                    } else {
                        Image(systemName: "checkmark").font(Font.dshScaled(size: 13, weight: .bold))
                    }
                    Text(L10n.t("允许一次")).font(Font.dshScaled(size: 15, weight: .semibold))
                }
                .foregroundStyle(Palette.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.green.opacity(0.9)))
            }
            .buttonStyle(PressableStyle())
            .disabled(busy)
            .opacity(busy ? 0.6 : 1)
            .accessibilityIdentifier("approve.allow")

            HStack(spacing: 8) {
                decisionButton(title: L10n.t("本次会话允许"), icon: "checkmark.circle", tone: .amber, decision: "allow_session", id: "approve.allowSession")
                decisionButton(title: L10n.t("拒绝"), icon: "xmark", tone: .red, decision: "deny", id: "approve.deny")
            }

            HStack(spacing: 5) {
                Image(systemName: "bolt.fill").font(Font.dshScaled(size: 9, weight: .semibold))
                Text(L10n.t("单击即生效 · 不弹二次确认")).font(Font.dshScaled(size: 11))
                Spacer(minLength: 0)
                if let t = approval.createdAt {
                    Text(Fmt.clockSeconds(t)).font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                }
            }
            .foregroundStyle(Palette.faint)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.amber.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.amber.opacity(0.45), lineWidth: 1))
    }

    private func decisionButton(title: String, icon: String, tone: Tone, decision: String, id: String) -> some View {
        Button {
            decide(decision)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(Font.dshScaled(size: 11, weight: .semibold))
                Text(title).font(Font.dshScaled(size: 13, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(tone.color)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tone.bg))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(tone.stroke, lineWidth: 0.8))
        }
        .buttonStyle(PressableStyle())
        .disabled(busy)
        .opacity(busy ? 0.55 : 1)
        .accessibilityIdentifier(id)
    }

    private func decide(_ decision: String) {
        guard !busy else { return }
        Task { await app.decide(approval, decision: decision) }
    }
}

// MARK: - Result file chips card

struct ResultsChipsCard: View {
    @EnvironmentObject var app: AppState
    let chips: [FileChip]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc.fill").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.accentInk)
                Text(L10n.f("结果文件 · %@ 个", "\(chips.count)")).font(Font.dshScaled(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
                    .accessibilityIdentifier("files.card")
                Spacer()
                Button {
                    app.openRoute(.changes)
                } label: {
                    HStack(spacing: 3) {
                        Text(L10n.t("全部结果与变更")).font(Font.dshScaled(size: 11.5, weight: .semibold))
                        Image(systemName: "chevron.right").font(Font.dshScaled(size: 9, weight: .bold))
                    }
                    .foregroundStyle(Palette.accentInk)
                    .padding(.vertical, 2)
                }
                .buttonStyle(PressableStyle())
                .accessibilityIdentifier("files.openAll")
            }
            FlowLayout(spacing: 8) {
                ForEach(chips) { chip in
                    chipButton(chip)
                }
            }
            Text(L10n.t("点开查看文件内容 · 全部只读")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.line, lineWidth: 1))
    }

    private func chipButton(_ chip: FileChip) -> some View {
        Button {
            app.openRoute(.file(chip.path))
        } label: {
            HStack(spacing: 5) {
                Image(systemName: chip.isImage ? "photo" : "doc.text")
                    .font(Font.dshScaled(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.accentInk)
                Text(chip.title)
                    .font(Font.dshScaled(size: 12, weight: .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                if let badge = chip.badge {
                    Text(badge)
                        .font(Font.dshScaled(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.green)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.line2, lineWidth: 0.8))
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("fileChip.\(chip.title)")
    }
}

// MARK: - Key steps block (collapsed thinking / intermediate results / completed tools)

/// Compact list of process steps between the user's input and the final answer.
/// Each row is a one-line summary; tapping a row reveals that step's detail
/// (full thinking text, command/output preview, decision trace, open-result entry).
struct KeyStepsBlock: View {
    let steps: [TimelineStep]
    /// dsh's standard presentation: a process group starts collapsed; tapping its header reveals it.
    @State private var listExpanded = false
    @State private var expandedStepId: String?

    private var liveCount: Int { steps.filter { $0.isLive }.count }
    private var failedCount: Int { steps.filter { $0.isFailed }.count }
    private var groupTitle: String { StepGroupSummary.title(for: steps) }
    private var leadingKind: StepActivityKind { StepGroupSummary.leadingKind(for: steps) }

    private var summary: (text: String, tone: Tone, icon: String) {
        if liveCount > 0 { return (L10n.t("进行中"), .accent, "ellipsis.circle.fill") }
        if failedCount > 0 { return (L10n.t("部分失败"), .amber, "exclamationmark.circle.fill") }
        return (L10n.t("已完成"), .green, "checkmark.circle.fill")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if listExpanded {
                VStack(spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                        stepRow(step)
                        if idx < steps.count - 1 {
                            Rectangle().fill(Palette.line).frame(height: 0.7).padding(.horizontal, 10)
                        }
                    }
                }
                .padding(.bottom, 4)
                .transition(.opacity)
            }
        }
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Palette.surface.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Palette.line, lineWidth: 0.9))
    }

    private var header: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { listExpanded.toggle() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: leadingKind.iconName)
                    .font(Font.dshScaled(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.accentInk)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(groupTitle)
                        .font(Font.dshScaled(size: 12.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(L10n.f("关键步骤 · %@ 步", "\(steps.count)"))
                        .font(Font.dshScaled(size: 10.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Pill(text: summary.text, tone: summary.tone, icon: summary.icon)
                Image(systemName: listExpanded ? "chevron.down" : "chevron.right")
                    .font(Font.dshScaled(size: 9.5, weight: .bold))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(L10n.f("关键步骤 · %@ · %@ 步 · %@", groupTitle, "\(steps.count)", "\(summary.text)"))
        .accessibilityValue(listExpanded ? "expanded" : "collapsed")
        .accessibilityIdentifier("timeline.steps")
    }

    // MARK: - step row

    @ViewBuilder
    private func stepRow(_ step: TimelineStep) -> some View {
        let open = expandedStepId == step.id
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expandedStepId = open ? nil : step.id
                }
            } label: {
                HStack(spacing: 8) {
                    stepIcon(step)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(stepTitle(step))
                            .font(Font.dshScaled(size: 12.5, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Text(stepSubtitle(step))
                            .font(Font.dshScaled(size: 11))
                            .foregroundStyle(Palette.faint)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    stepTrailing(step)
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(Font.dshScaled(size: 9.5, weight: .bold))
                        .foregroundStyle(Palette.faint)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier(step.id)

            if open {
                stepDetail(step)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            }
        }
    }

    private func stepIcon(_ step: TimelineStep) -> some View {
        let (icon, color): (String, Color) = {
            switch step {
            case .thinking(_, _, let streaming):
                return ("brain", streaming ? Palette.purple : Palette.purple.opacity(0.85))
            case .tool(let t):
                return (t.iconName, Palette.accentInk)
            case .note:
                return ("sparkles", Palette.muted)
            }
        }()
        return Image(systemName: icon)
            .font(Font.dshScaled(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 24, height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.opacity(0.12)))
    }

    private func stepTitle(_ step: TimelineStep) -> String {
        switch step {
        case .thinking(_, _, let streaming):
            return streaming ? L10n.t("正在思考…") : L10n.t("思考过程")
        case .tool(let t):
            return t.name
        case .note:
            return L10n.t("中间结果")
        }
    }

    private func stepSubtitle(_ step: TimelineStep) -> String {
        switch step {
        case .thinking(_, let text, let streaming):
            if streaming && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L10n.t("正在思考…") }
            return L10n.f("%@ 字", "\(text.count)")
        case .tool(let t):
            if let cmd = t.command, !cmd.isEmpty { return cmd.replacingOccurrences(of: "\n", with: " ") }
            return L10n.t("工具调用")
        case .note(_, let text):
            return L10n.f("%@ 字", "\(text.count)")
        }
    }

    @ViewBuilder
    private func stepTrailing(_ step: TimelineStep) -> some View {
        switch step {
        case .thinking(_, _, let streaming):
            if streaming {
                ProgressView().controlSize(.mini).tint(Palette.purple)
            }
        case .tool(let t):
            switch t.status {
            case .running:
                ProgressView().controlSize(.mini).tint(Palette.accentInk)
            case .done:
                HStack(spacing: 4) {
                    if let d = t.durationMs {
                        Text(Fmt.duration(d)).font(Typo.mono(10.5)).foregroundStyle(Palette.faint)
                    }
                    Image(systemName: "checkmark.circle.fill").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.green)
                }
            case .failed:
                HStack(spacing: 4) {
                    if let code = t.exitCode {
                        Text("exit \(code)").font(Typo.monoBold(10.5)).foregroundStyle(Palette.red)
                    }
                    Image(systemName: "xmark.circle.fill").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.red)
                }
            case .denied:
                Image(systemName: "nosign").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.red)
            case .cancelled:
                Image(systemName: "minus.circle").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
            case .waitingApproval:
                Pill(text: L10n.t("等待确认"), tone: .amber, icon: "shield.fill")
            }
        case .note:
            EmptyView()
        }
    }

    // MARK: - step detail

    @ViewBuilder
    private func stepDetail(_ step: TimelineStep) -> some View {
        switch step {
        case .thinking(_, let text, _):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "brain").font(Font.dshScaled(size: 10)).foregroundStyle(Palette.purple)
                    Text(L10n.t("思考过程")).font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.muted)
                    Spacer(minLength: 4)
                    Text(L10n.f("%@ 字", "\(text.count)")).font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                }
                Text(text)
                    .font(Font.dshScaled(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.codeBg))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.purple.opacity(0.2), lineWidth: 0.8))
        case .tool(let t):
            ToolCard(item: t)
        case .note(_, let text):
            MarkdownText(text: text, baseSize: 13)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.codeBg))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
        }
    }
}
