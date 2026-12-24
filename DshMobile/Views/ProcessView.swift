import SwiftUI

// MARK: - Compact process strip (dsh-style intermediate state, max 3 key steps)

/// Which activity subset a process sheet shows. Tapping the strip opens all steps; tapping a
/// key-step chip opens the same sheet narrowed to that dsh activity category.
enum ProcessFilter: Equatable {
    case all
    case kind(StepActivityKind)
}

struct ProcessSheetTarget: Identifiable {
    let id = UUID()
    let run: ProcessRun
    let filter: ProcessFilter
}

/// Pure presentation helpers shared by the strip and its sheet. Kept as functions so timing and
/// status copy can be unit-tested without mounting a view.
enum ProcessPresentation {
    static func statusTitle(for run: ProcessRun) -> String {
        if run.isLive {
            if let live = StepGroupSummary.liveTitle(for: run.steps) { return live }
            return run.steps.isEmpty ? L10n.t("正在分析请求") : L10n.t("正在生成回答")
        }
        switch run.phase {
        case .completed: return L10n.t("已完成")
        case .cancelled: return L10n.t("已停止")
        case .error: return L10n.t("处理失败")
        case .running: return L10n.t("正在分析请求")
        }
    }

    /// dsh shows elapsed time for live and normally-completed turns only; stopped/failed rows
    /// stay on the stop/failure state without a duration.
    static func elapsedText(for run: ProcessRun, nowMs: Double? = nil) -> String? {
        let now = nowMs ?? Date().timeIntervalSince1970 * 1000
        if run.isLive {
            guard let ms = run.elapsedMs(now: now) else { return nil }
            return Fmt.processDuration(max(1000, ms))
        }
        guard run.phase == .completed, let ms = run.elapsedMs() else { return nil }
        return Fmt.processDuration(max(1000, ms))
    }

    /// First line: `已完成，用时 12秒` / `正在运行命令 · 4秒` / error/stop labels.
    static func line(for run: ProcessRun, nowMs: Double? = nil) -> String {
        let status = statusTitle(for: run)
        guard let elapsed = elapsedText(for: run, nowMs: nowMs) else { return status }
        return run.isLive ? L10n.f("%@ · %@", status, elapsed)
            : L10n.f("%@，用时 %@", status, elapsed)
    }

    /// dsh lists at most three activity categories, ranked by distinct call count then first
    /// appearance. Model retries are a phone-side extension so they can be one of the three.
    static func keyCounts(for run: ProcessRun) -> [StepActivityCount] {
        Array(StepGroupSummary.counts(for: run.steps).prefix(3))
    }

    static func keySummary(for run: ProcessRun) -> String {
        let counts = keyCounts(for: run)
        guard !counts.isEmpty else { return "" }
        return counts.map { count in
            count.count > 1 ? "\(count.kind.doneLabel) ×\(count.count)" : count.kind.doneLabel
        }.joined(separator: L10n.isEnglish ? ", " : " · ")
    }

    static func previewLine(_ text: String, maxLength: Int = 80) -> String {
        let cleaned = text.replacingOccurrences(of: "**", with: "")
        let line = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard line.count > maxLength else { return line }
        return String(line.prefix(maxLength)) + "…"
    }

    static func title(for filter: ProcessFilter, run: ProcessRun) -> String {
        switch filter {
        case .all: return L10n.t("本轮过程")
        case .kind(let kind):
            if kind == .retry { return L10n.t("重试模型请求") }
            return kind.doneLabel
        }
    }

    static func steps(for filter: ProcessFilter, in run: ProcessRun) -> [TimelineStep] {
        switch filter {
        case .all:
            return run.steps
        case .kind(let kind):
            return run.steps.filter { step in
                switch step {
                case .tool(let t):
                    return StepGroupSummary.kind(forToolName: t.name) == kind
                case .retry:
                    return kind == .retry
                case .thinking, .note:
                    return false
                }
            }
        }
    }
}

/// One quiet line of intermediate-process state above the final answer. It is deliberately
/// borderless and unboxed: a live or settled status + elapsed time, then at most three key
/// step categories. Everything else lives behind the sheet.
struct ProcessStripView: View {
    @EnvironmentObject var app: AppState
    let run: ProcessRun
    @State private var sheetTarget: ProcessSheetTarget?

    private var keyCounts: [StepActivityCount] { ProcessPresentation.keyCounts(for: run) }

    var body: some View {
        Group {
            if run.isLive {
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                    strip(nowMs: context.date.timeIntervalSince1970 * 1000)
                }
            } else {
                strip(nowMs: nil)
            }
        }
        .sheet(item: $sheetTarget) { target in
            ProcessSheet(target: target)
                .environmentObject(app)
        }
    }

    private func strip(nowMs: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            headerButton(nowMs: nowMs)
            // Completed turns collapse to one quiet line; the key-step chips stay in the
            // process sheet. Live work (and stopped/failed work) keeps the light chips so
            // the user can see what is happening / what went wrong without opening a sheet.
            if showsKeySteps, !keyCounts.isEmpty {
                keyStepsRow
            }
        }
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var showsKeySteps: Bool {
        run.isLive || run.phase == .error || run.phase == .cancelled
    }

    private func headerButton(nowMs: Double?) -> some View {
        let line = ProcessPresentation.line(for: run, nowMs: nowMs)
        let keySummary = ProcessPresentation.keySummary(for: run)
        return Button {
            sheetTarget = ProcessSheetTarget(run: run, filter: .all)
        } label: {
            HStack(spacing: 5) {
                liveIcon
                Text(line)
                    .font(Font.dshScaled(size: 12.5, weight: run.isLive ? .medium : .regular))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                    .monospacedDigit()
                if let detail = liveDetail {
                    Text("· \(detail)")
                        .font(Font.dshScaled(size: 12))
                        .foregroundStyle(Palette.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if run.isLive {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.deepDive)
                        .scaleEffect(0.72)
                        .frame(width: 12, height: 12)
                } else if run.phase != .completed {
                    Image(systemName: statusIcon)
                        .font(Font.dshScaled(size: 9.5, weight: .medium))
                        .foregroundStyle(statusColor.opacity(0.75))
                }
                Image(systemName: "chevron.right")
                    .font(Font.dshScaled(size: 8.5, weight: .semibold))
                    .foregroundStyle(Palette.faint.opacity(0.9))
            }
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(keySummary.isEmpty ? line : L10n.f("%@。%@", line, keySummary))
        .accessibilityHint(L10n.t("打开本轮过程摘要"))
        .accessibilityIdentifier("timeline.steps")
        .accessibilityValue(sheetTarget == nil ? "collapsed" : "expanded")
    }

    @ViewBuilder
    private var liveIcon: some View {
        if run.isLive {
            Image(systemName: liveIconName)
                .font(Font.dshScaled(size: 10, weight: .medium))
                .foregroundStyle(Palette.deepDive)
                .frame(width: 14, height: 14)
        }
    }

    private var liveIconName: String {
        if let last = run.steps.last, case .retry(let r) = last, !r.cancelled { return "arrow.clockwise" }
        if let running = run.steps.reversed().compactMap({ step -> StepActivityKind? in
            guard case .tool(let t) = step else { return nil }
            return (t.status == .running || t.status == .waitingApproval)
                ? StepGroupSummary.kind(forToolName: t.name) : nil
        }).first {
            return running.iconName
        }
        if run.steps.contains(where: { step in
            if case .thinking(_, _, let streaming) = step { return streaming }
            return false
        }) { return "brain" }
        if run.steps.isEmpty { return "brain" }
        return "sparkles"
    }

    private var liveDetail: String? {
        guard run.isLive else { return nil }
        if let running = run.steps.reversed().compactMap({ step -> ToolItem? in
            guard case .tool(let t) = step else { return nil }
            return (t.status == .running || t.status == .waitingApproval) ? t : nil
        }).first {
            let raw = running.command?.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = (raw?.isEmpty == false ? raw! : running.name)
            return ProcessPresentation.previewLine(detail, maxLength: 32)
        }
        if let last = run.steps.last, case .retry(let r) = last, !r.cancelled {
            return "(\(r.retry)/\(r.maximumLabel))"
        }
        return nil
    }

    private var statusColor: Color {
        if run.isLive { return Palette.accentInk }
        switch run.phase {
        case .error: return Palette.red
        case .cancelled: return Palette.amber
        default: return Palette.muted
        }
    }

    private var statusIcon: String {
        switch run.phase {
        case .error: return "exclamationmark.triangle.fill"
        case .cancelled: return "stop.fill"
        default: return "checkmark"
        }
    }

    private var keyStepsRow: some View {
        FlowLayout(spacing: 10) {
            ForEach(keyCounts, id: \.kind) { count in
                Button {
                    sheetTarget = ProcessSheetTarget(run: run, filter: .kind(count.kind))
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: count.kind.iconName)
                            .font(Font.dshScaled(size: 9, weight: .medium))
                        Text(count.kind.doneLabel)
                            .font(Font.dshScaled(size: 10.5))
                        if count.count > 1 {
                            Text("×\(count.count)")
                                .font(Font.dshScaled(size: 9.5))
                                .opacity(0.8)
                        }
                        Image(systemName: "chevron.right")
                            .font(Font.dshScaled(size: 7, weight: .semibold))
                            .opacity(0.55)
                    }
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(count.count > 1
                    ? L10n.f("%@ ×%@", count.kind.doneLabel, "\(count.count)")
                    : count.kind.doneLabel)
                .accessibilityHint(L10n.t("查看该类步骤摘要"))
                .accessibilityIdentifier("process.key.\(count.kind.rawValue)")
            }
        }
        .padding(.leading, 1)
    }
}

// MARK: - Small process sheet

/// Small sheet opened from the strip: dsh-aligned key summary plus the turn's process details.
/// Thinking is a single-line preview until tapped; tool rows reuse the existing ToolCard only
/// after the user opens one, so the main transcript stays quiet.
struct ProcessSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let target: ProcessSheetTarget

    @State private var expandedStepId: String?
    @State private var nowMs: Double = Date().timeIntervalSince1970 * 1000

    private var run: ProcessRun { target.run }
    private var filter: ProcessFilter { target.filter }
    private var steps: [TimelineStep] { ProcessPresentation.steps(for: filter, in: run) }
    private var keyCounts: [StepActivityCount] { ProcessPresentation.keyCounts(for: run) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sheetHeader
            Divider().overlay(Palette.line)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if filter == .all, !keyCounts.isEmpty {
                        keySummaryCard
                    }
                    if steps.isEmpty {
                        Text(L10n.t("没有可展示的步骤"))
                            .font(Font.dshScaled(size: 12.5))
                            .foregroundStyle(Palette.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(steps) { step in
                                ProcessDetailRow(
                                    step: step,
                                    isExpanded: expandedStepId == step.id,
                                    onOpenResult: { rid in
                                        dismiss()
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                            app.openRoute(.result(rid))
                                        }
                                    },
                                    onToggle: {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            expandedStepId = expandedStepId == step.id ? nil : step.id
                                        }
                                    }
                                )
                                if step.id != steps.last?.id {
                                    Rectangle().fill(Palette.line.opacity(0.7)).frame(height: 0.6)
                                        .padding(.leading, 44)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 22)
            }
        }
        .background(Palette.bg.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(20)
        .onAppear { nowMs = Date().timeIntervalSince1970 * 1000 }
    }

    private var sheetHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(ProcessPresentation.title(for: filter, run: run))
                    .font(Font.dshScaled(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text(subtitle)
                    .font(Font.dshScaled(size: 11.5))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(Font.dshScaled(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Palette.surface2))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.t("关闭"))
            .accessibilityIdentifier("process.sheet.close")
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let turn = run.turn { parts.append(L10n.f("第 %@ 轮", "\(turn)")) }
        parts.append(ProcessPresentation.line(for: run, nowMs: nowMs))
        if filter != .all {
            parts.append(L10n.f("%@ 步", "\(steps.count)"))
        } else if !run.steps.isEmpty {
            parts.append(L10n.f("共 %@ 步", "\(run.steps.count)"))
        }
        return parts.joined(separator: " · ")
    }

    private var keySummaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t("关键步骤"))
                .font(Font.dshScaled(size: 10.5, weight: .semibold))
                .foregroundStyle(Palette.faint)
            FlowLayout(spacing: 10) {
                ForEach(keyCounts, id: \.kind) { count in
                    Button {
                        // Key summary in the sheet is informative; opening the filtered view is
                        // done from the strip's chips. Keep this static so the sheet doesn't
                        // need to swap its detent/content identity.
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: count.kind.iconName)
                                .font(Font.dshScaled(size: 10))
                            Text(count.count > 1
                                ? L10n.f("%@ ×%@", count.kind.doneLabel, "\(count.count)")
                                : count.kind.doneLabel)
                                .font(Font.dshScaled(size: 11.5))
                        }
                        .foregroundStyle(Palette.muted)
                    }
                    .buttonStyle(.plain)
                    .disabled(true)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }
}

/// One expandable detail row inside the process sheet. Row identifiers keep the historical
/// `step.tool.* / step.thinking.* / step.note.*` prefixes so UI tests can target them.
private struct ProcessDetailRow: View {
    let step: TimelineStep
    let isExpanded: Bool
    let onOpenResult: (String) -> Void
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: iconName)
                        .font(Font.dshScaled(size: 11, weight: .medium))
                        .foregroundStyle(iconColor)
                        .frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(Font.dshScaled(size: 12.5, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(Font.dshScaled(size: 10.5))
                                .foregroundStyle(Palette.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    trailing
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(Font.dshScaled(size: 8.5, weight: .semibold))
                        .foregroundStyle(Palette.faint.opacity(0.8))
                        .frame(width: 12)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(isExpanded ? "expanded" : "collapsed")
            .accessibilityIdentifier(step.id)

            if isExpanded {
                detail
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
    }

    // MARK: step metadata

    private var iconName: String {
        switch step {
        case .thinking: return "brain"
        case .note: return "text.bubble"
        case .tool(let t): return StepGroupSummary.kind(forToolName: t.name).iconName
        case .retry: return "arrow.clockwise"
        }
    }

    private var iconColor: Color {
        switch step {
        case .tool(let t):
            if t.status == .failed || t.isError { return Palette.red }
            if t.status == .waitingApproval { return Palette.amber }
            return Palette.tertiary
        case .retry(let r):
            if r.cancelled { return Palette.amber }
            return Palette.tertiary
        default:
            return Palette.tertiary
        }
    }

    private var title: String {
        switch step {
        case .thinking: return L10n.t("思考")
        case .note: return L10n.t("阶段回复")
        case .tool(let t):
            return StepGroupSummary.kind(forToolName: t.name).doneLabel
        case .retry(let r):
            if r.cancelled { return L10n.t("模型请求重试已取消") }
            if r.started { return L10n.t("已重试模型请求") }
            return L10n.t("等待重试模型请求")
        }
    }

    private var subtitle: String {
        switch step {
        case .thinking(_, let text, _):
            return ProcessPresentation.previewLine(text)
        case .note(_, let text):
            return ProcessPresentation.previewLine(text)
        case .tool(let t):
            if let cmd = t.command?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty {
                return ProcessPresentation.previewLine(cmd, maxLength: 96)
            }
            return t.name
        case .retry(let r):
            var parts: [String] = [L10n.f("第 %@/%@ 次", "\(r.retry)", r.maximumLabel)]
            if let msg = r.failureMessage, !msg.isEmpty {
                parts.append(ProcessPresentation.previewLine(msg, maxLength: 70))
            }
            return parts.joined(separator: " · ")
        }
    }

    private var accessibilityLabel: String {
        subtitle.isEmpty ? title : L10n.f("%@，%@", title, subtitle)
    }

    @ViewBuilder
    private var trailing: some View {
        switch step {
        case .thinking(_, _, let streaming):
            if streaming {
                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 14, height: 14)
            }
        case .tool(let t):
            HStack(spacing: 4) {
                switch t.status {
                case .running:
                    ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 14, height: 14)
                case .waitingApproval:
                    Text(L10n.t("等待确认"))
                        .font(Font.dshScaled(size: 10))
                        .foregroundStyle(Palette.amber)
                case .failed, .denied, .cancelled:
                    Text(t.exitCode.map { "exit \($0)" } ?? L10n.t("失败"))
                        .font(Font.dshScaled(size: 10, weight: .medium))
                        .foregroundStyle(Palette.red)
                case .done:
                    if let ms = t.durationMs {
                        Text(Fmt.duration(ms))
                            .font(Font.dshScaled(size: 10))
                            .foregroundStyle(Palette.faint)
                            .monospacedDigit()
                    }
                }
            }
        case .retry:
            EmptyView()
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch step {
        case .thinking(_, let text, _):
            ProcessTextDetail(text: text, mono: false)
        case .note(_, let text):
            MarkdownText(text: text, baseSize: 12.5)
        case .tool(let t):
            ToolCard(item: t, onOpenResult: onOpenResult)
        case .retry(let r):
            VStack(alignment: .leading, spacing: 5) {
                if let delayMs = r.delayMs, delayMs > 0 {
                    Text(L10n.f("重试延迟：%@ 毫秒", "\(delayMs)"))
                        .font(Font.dshScaled(size: 11.5))
                        .foregroundStyle(Palette.muted)
                }
                if let msg = r.failureMessage, !msg.isEmpty {
                    Text(L10n.f("失败原因：%@", msg))
                        .font(Font.dshScaled(size: 11.5))
                        .foregroundStyle(Palette.muted)
                        .textSelection(.enabled)
                }
                if let code = r.failureCode, !code.isEmpty {
                    Text(L10n.f("错误码：%@", code))
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.tertiary)
                        .textSelection(.enabled)
                }
                let stateText: String = r.cancelled ? L10n.t("模型请求重试已取消")
                    : r.started ? L10n.t("已发起重试") : L10n.t("等待重试")
                Text(stateText)
                    .font(Font.dshScaled(size: 11.5))
                    .foregroundStyle(Palette.muted)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.codeBg))
        }
    }
}

/// Whole-text detail for reasoning inside the sheet; bounded height so even a long thought
/// scrolls within the small window instead of taking over the transcript.
private struct ProcessTextDetail: View {
    let text: String
    let mono: Bool

    var body: some View {
        ScrollView {
            Text(text)
                .font(mono ? Typo.mono(11.5) : Font.dshScaled(size: 12.5))
                .foregroundStyle(Palette.muted)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 220)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.codeBg))
    }
}
