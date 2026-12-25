import SwiftUI

/// 06 · 结果查看器：bash 输出等工具结果的等宽分页视图（带行号、exit code、耗时、分段加载、原始文本、复制 / 分享）。
struct ResultViewer: View {
    @EnvironmentObject var app: AppState
    let rid: String

    @State private var meta: ResultContent?
    @State private var lines: [TextLine] = []
    @State private var nextOffset = 0
    @State private var eof = false
    @State private var totalLines = 0
    @State private var totalBytes: Int?
    @State private var loading = true
    @State private var loadingMore = false
    @State private var error: String?
    @State private var rawMode = false
    @State private var rawText: String?
    @State private var loadingRaw = false
    @State private var showShare = false
    @State private var shareFileURL: URL?

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                navBar
                if loading {
                    loadingRow(L10n.t("正在加载输出…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else if let err = error {
                    errorView(err)
                } else {
                    contentView
                }
            }
        }
        .frame(maxWidth: PadLayout.routeMaxWidth)
        .task { await load() }
        .sheet(isPresented: $showShare) {
            if let url = shareFileURL { ActivityView(items: [url]) }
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
            .accessibilityIdentifier("viewer.back")

            VStack(alignment: .leading, spacing: 1) {
                Text(navTitle).font(Font.dshScaled(size: 15.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                if let cmd = meta?.command, !cmd.isEmpty {
                    Text(cmd).font(Typo.mono(11)).foregroundStyle(Palette.faint).lineLimit(1)
                } else if let t = meta?.title, !t.isEmpty {
                    Text(t).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
                }
            }
            Spacer(minLength: 4)

            Button {
                rawMode.toggle()
                if rawMode { Task { await ensureRaw() } }
            } label: {
                Text(rawMode ? L10n.t("分段") : L10n.t("原始"))
                    .font(Font.dshScaled(size: 12, weight: .semibold))
                    .foregroundStyle(rawMode ? Palette.accentInk : Palette.muted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Palette.surface2))
                    .overlay(Capsule().stroke(rawMode ? Palette.accent.opacity(0.45) : Palette.line, lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("result.rawToggle")

            iconButton("doc.on.doc", label: L10n.t("复制全部输出"), id: "result.copy") { copyAll() }
            iconButton("square.and.arrow.up", label: L10n.t("分享输出"), id: "result.share") { share() }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var navTitle: String {
        if let t = meta?.tool, !t.isEmpty { return L10n.f("%@ 输出", "\(t)") }
        if let t = meta?.title, !t.isEmpty { return t }
        return L10n.t("工具输出")
    }

    private func iconButton(_ icon: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(Font.dshScaled(size: 13, weight: .semibold))
                .foregroundStyle(Palette.muted)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Palette.surface2))
                .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    // MARK: - content

    private var contentView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                metaCard
                if rawMode {
                    rawSection
                } else {
                    pagedSection
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 32)
        }
    }

    private var metaCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let code = meta?.exitCode {
                        Pill(text: "exit \(code)", tone: code == 0 ? .green : .red, icon: code == 0 ? "checkmark" : "xmark", filled: true)
                    }
                    if meta?.isError == true {
                        Pill(text: L10n.t("执行失败"), tone: .red, filled: true)
                    }
                    if let d = meta?.durationMs {
                        chip(Fmt.duration(d))
                    }
                    chip(L10n.f("%@ 行", "\(totalLines)"))
                    if let b = totalBytes ?? meta?.size {
                        chip(Fmt.bytes(b))
                    }
                    if let tool = meta?.tool, !tool.isEmpty {
                        chip(tool)
                    }
                }
            }
            if let cmd = meta?.command, !cmd.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("$").font(Typo.mono(12)).foregroundStyle(Palette.faint)
                    Text(cmd).font(Typo.mono(12)).foregroundStyle(Palette.accentInk.opacity(0.92)).textSelection(.enabled)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.codeBg))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.line, lineWidth: 1))
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(Typo.mono(11))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Palette.surface2))
            .overlay(Capsule().stroke(Palette.line, lineWidth: 0.8))
            .fixedSize()
    }

    @ViewBuilder
    private var pagedSection: some View {
        if lines.isEmpty {
            EmptyHint(icon: "doc.text", title: L10n.t("输出为空"), detail: L10n.t("该工具没有产生任何输出"))
        } else {
            CodeLinesView(lines: lines)
            if !eof {
                Button {
                    Task { await loadMore() }
                } label: {
                    HStack(spacing: 6) {
                        if loadingMore { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
                        Text(loadingMore ? L10n.t("正在加载…") : L10n.f("加载更多（已显示 %@ / %@ 行）", "\(lines.count)", "\(totalLines)"))
                            .font(Font.dshScaled(size: 12.5, weight: .semibold))
                            .foregroundStyle(Palette.accentInk)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
                }
                .buttonStyle(PressableStyle())
                .disabled(loadingMore)
                .accessibilityIdentifier("result.loadMore")
            } else {
                Text(L10n.f("已显示全部 %@ 行", "\(totalLines)"))
                    .font(Font.dshScaled(size: 11))
                    .foregroundStyle(Palette.faint)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private var rawSection: some View {
        if loadingRaw && rawText == nil {
            loadingRow(L10n.t("正在读取原始输出…"))
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                Text(rawText ?? "")
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.text)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.codeBg))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 1))
            Text(L10n.t("原始文本 · 无行号，便于整段选择复制"))
                .font(Font.dshScaled(size: 11))
                .foregroundStyle(Palette.faint)
        }
    }

    private func loadingRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Palette.accentInk)
            Text(text).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
    }

    private func errorView(_ err: String) -> some View {
        VStack(spacing: 16) {
            EmptyHint(icon: "exclamationmark.triangle", title: L10n.t("无法加载输出"), detail: err)
            PrimaryButton(title: L10n.t("重试"), icon: "arrow.clockwise", tone: .neutral) {
                Task { await load() }
            }
            .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: - loading

    private func load() async {
        guard let sid = app.sessionId else {
            error = L10n.t("会话已关闭")
            loading = false
            return
        }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let c = try await app.api.resultContent(sid, rid: rid, offset: 0, limit: 500)
            meta = c
            lines = c.page.lines
            nextOffset = c.page.nextOffset
            eof = c.page.eof
            totalLines = c.page.totalLines
            totalBytes = c.page.totalBytes
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            self.error = app.errorText(error, action: L10n.t("加载输出"))
        }
    }

    private func loadMore() async {
        guard let sid = app.sessionId, !loadingMore, !eof else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let c = try await app.api.resultContent(sid, rid: rid, offset: nextOffset, limit: 500)
            lines.append(contentsOf: c.page.lines)
            nextOffset = c.page.nextOffset
            eof = c.page.eof
            totalLines = c.page.totalLines
            totalBytes = c.page.totalBytes
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            app.toast(L10n.f("加载失败 · %@", "\(app.errorText(error, action: L10n.t("加载输出")))"), tone: .red)
        }
    }

    private func ensureRaw() async {
        guard rawText == nil, !loadingRaw, let sid = app.sessionId else { return }
        loadingRaw = true
        defer { loadingRaw = false }
        do {
            rawText = try await app.api.rawResultText(sid, rid: rid)
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            app.toast(L10n.f("读取原始输出失败 · %@", "\(app.errorText(error, action: L10n.t("读取输出")))"), tone: .red)
        }
    }

    private var fullText: String {
        if let rawText { return rawText }
        return lines.map { $0.text }.joined(separator: "\n")
    }

    private func copyAll() {
        Task {
            if rawText == nil { await ensureRaw() }
            let text = fullText
            if text.isEmpty {
                app.toast(L10n.t("没有可复制的内容"), tone: .amber)
                return
            }
            app.copyToPasteboard(text, label: L10n.t("已复制全部输出"))
        }
    }

    private func share() {
        Task {
            if rawText == nil { await ensureRaw() }
            let text = fullText
            guard !text.isEmpty else {
                app.toast(L10n.t("没有可分享的内容"), tone: .amber)
                return
            }
            let safeRid = rid.replacingOccurrences(of: "/", with: "_")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-result-\(safeRid).txt")
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                shareFileURL = url
                showShare = true
            } catch {
                app.toast(L10n.t("生成分享文件失败"), tone: .red)
            }
        }
    }
}

// MARK: - Shared monospaced line list with line numbers

struct CodeLinesView: View {
    let lines: [TextLine]
    var highlightComments: Bool = false
    /// When set, each line is tokenized and rendered with multi-color syntax highlighting.
    var language: SyntaxLanguage? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 1.5) {
                if let language {
                    let rendered = SyntaxHighlighter.shared.render(lines: lines, language: language)
                    ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                        lineRow(line) {
                            if idx < rendered.count, !rendered[idx].segments.isEmpty {
                                rendered[idx].segments.reduce(Text("")) { acc, seg in
                                    acc + Text(seg.text).foregroundColor(seg.color)
                                }
                            } else {
                                Text(line.text.isEmpty ? " " : line.text).foregroundColor(Palette.text)
                            }
                        }
                    }
                } else {
                    ForEach(lines) { line in
                        lineRow(line) {
                            Text(line.text.isEmpty ? " " : line.text)
                                .foregroundColor(Self.tint(line.text, enabled: highlightComments))
                        }
                    }
                }
            }
            .padding(.vertical, 10)
            .padding(.trailing, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.codeBg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 1))
        .accessibilityIdentifier("code.lines")
    }

    @ViewBuilder
    private func lineRow<Content: View>(_ line: TextLine, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(line.n)")
                .font(Typo.mono(11))
                .foregroundStyle(Palette.faint)
                .frame(width: 38, alignment: .trailing)
            content()
                .font(Typo.mono(12))
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 0.5)
    }

    static func tint(_ text: String, enabled: Bool) -> Color {
        guard enabled else { return Palette.text }
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("//") || t.hasPrefix("/*") || t.hasPrefix("*") || t.hasPrefix("<!--") || t.hasPrefix("#") && !t.hasPrefix("#!") {
            return Palette.faint
        }
        return Palette.text
    }
}
