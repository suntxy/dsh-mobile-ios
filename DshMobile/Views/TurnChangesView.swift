import SwiftUI

/// Bottom-of-turn deliverables card, mirroring dsh's changed-files card:
/// the files this top-level turn changed (from the host's workspace/changes summary)
/// with line additions/deletions. Tapping a file opens the turn-scoped diff.
struct TurnChangesCard: View {
    @EnvironmentObject var app: AppState
    let summary: WorkspaceChangesSummary
    @State private var showAll = false
    @State private var selected: TurnChangeSelection?

    private var title: String {
        if summary.fileCount == 1, let f = summary.files.first {
            return L10n.f("已编辑 %@", PathUtil.baseName(f.label))
        }
        return L10n.f("已编辑 %@ 个文件", "\(summary.fileCount)")
    }

    private var visibleFiles: [WorkspaceChangedFile] {
        showAll ? summary.files : Array(summary.files.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if !summary.files.isEmpty { selected = TurnChangeSelection(index: 0) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.doc.fill")
                        .font(Font.dshScaled(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.accentInk)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.accent.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(Font.dshScaled(size: 12.5, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Text(L10n.t("本轮改动"))
                            .font(Font.dshScaled(size: 10.5))
                            .foregroundStyle(Palette.faint)
                    }
                    Spacer(minLength: 4)
                    totals
                    Image(systemName: "chevron.right")
                        .font(Font.dshScaled(size: 9.5, weight: .bold))
                        .foregroundStyle(Palette.faint)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.f("本轮改动 · %@ · 新增 %@ 行 · 删除 %@ 行", title, "\(summary.additions)", "\(summary.deletions)"))
            .accessibilityIdentifier("turn.changes.\(summary.seq)")

            if !summary.files.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(visibleFiles.enumerated()), id: \.element.id) { idx, file in
                        fileRow(file, index: idx)
                        if idx < visibleFiles.count - 1 {
                            Rectangle().fill(Palette.line).frame(height: 0.7).padding(.horizontal, 10)
                        }
                    }
                }
                .padding(.bottom, 4)
            }

            if summary.files.count > 4 || summary.omittedCount > 0 {
                HStack(spacing: 6) {
                    if summary.files.count > 4 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { showAll.toggle() }
                        } label: {
                            Text(showAll ? L10n.t("收起") : L10n.f("展开全部 %@ 个文件", "\(summary.files.count)"))
                                .font(Font.dshScaled(size: 11.5, weight: .semibold))
                                .foregroundStyle(Palette.accentInk)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("turn.changes.toggle")
                    }
                    if summary.omittedCount > 0 {
                        Text(L10n.f("仅列出前 %@ 个（共 %@ 个）", "\(summary.files.count)", "\(summary.fileCount)"))
                            .font(Font.dshScaled(size: 10.5))
                            .foregroundStyle(Palette.faint)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.bottom, 8)
            }
        }
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Palette.surface.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Palette.line, lineWidth: 0.9))
        .sheet(item: $selected) { selection in
            TurnChangesSheet(summary: summary, initialIndex: selection.index)
                .environmentObject(app)
        }
    }

    private var totals: some View {
        HStack(spacing: 5) {
            if summary.additions > 0 {
                Text("+\(summary.additions)").font(Typo.monoBold(11)).foregroundStyle(Palette.green)
            }
            if summary.deletions > 0 {
                Text("−\(summary.deletions)").font(Typo.monoBold(11)).foregroundStyle(Palette.red)
            }
        }
    }

    private func fileRow(_ file: WorkspaceChangedFile, index: Int) -> some View {
        Button {
            selected = TurnChangeSelection(index: index)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: fileIcon(file))
                    .font(Font.dshScaled(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 18)
                Text(file.label)
                    .font(Typo.mono(11.5))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if file.isBinary {
                    Text(L10n.t("二进制")).font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                } else if file.isOversized {
                    Text(L10n.t("过大")).font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                } else {
                    if file.additions > 0 { Text("+\(file.additions)").font(Typo.monoBold(10.5)).foregroundStyle(Palette.green) }
                    if file.deletions > 0 { Text("−\(file.deletions)").font(Typo.monoBold(10.5)).foregroundStyle(Palette.red) }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("turn.changes.file.\(index)")
    }

    private func fileIcon(_ file: WorkspaceChangedFile) -> String {
        let p = file.path.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains((p as NSString).pathExtension) { return "photo" }
        return "doc.text"
    }
}

struct TurnChangeSelection: Identifiable {
    let index: Int
    var id: Int { index }
}

/// Per-turn changed-files review: file picker + the exact turn-start → turn-end diff hunk.
struct TurnChangesSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let summary: WorkspaceChangesSummary
    @State private var index: Int
    @State private var diff: WorkspaceFileDiff?
    @State private var loading = false
    @State private var error: String?

    init(summary: WorkspaceChangesSummary, initialIndex: Int) {
        self.summary = summary
        self._index = State(initialValue: initialIndex)
    }

    private var selectedFile: WorkspaceChangedFile? {
        summary.files.indices.contains(index) ? summary.files[index] : summary.files.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Rectangle().fill(Palette.line).frame(height: 1)
                filePicker
                Rectangle().fill(Palette.line).frame(height: 1)
                content
            }
            .background(Palette.bg.ignoresSafeArea())
            .navigationTitle(L10n.t("本轮改动"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("完成")) { dismiss() }
                        .accessibilityIdentifier("changes.close")
                }
            }
        }
        .task(id: index) { await load() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.f("第 %@ 轮 · %@ 个文件", "\(summary.turn)", "\(summary.fileCount)"))
                    .font(Font.dshScaled(size: 13.5, weight: .semibold))
                    .foregroundStyle(Palette.text)
                if let cwd = summary.cwd, !cwd.isEmpty {
                    Text(shortPath(cwd))
                        .font(Typo.mono(10.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if summary.additions > 0 { Text("+\(summary.additions)").font(Typo.monoBold(12)).foregroundStyle(Palette.green) }
            if summary.deletions > 0 { Text("−\(summary.deletions)").font(Typo.monoBold(12)).foregroundStyle(Palette.red) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var filePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(summary.files.enumerated()), id: \.element.id) { idx, file in
                    let on = idx == index
                    Button {
                        index = idx
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(PathUtil.baseName(file.label))
                                .font(Font.dshScaled(size: 11.5, weight: .semibold))
                                .foregroundStyle(on ? Palette.accentInk : Palette.text)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(Palette.green) }
                                if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(Palette.red) }
                                if file.isBinary { Text(L10n.t("二进制")).foregroundStyle(Palette.faint) }
                                if file.isOversized { Text(L10n.t("过大")).foregroundStyle(Palette.faint) }
                            }
                            .font(Typo.monoBold(9.5))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(on ? Palette.accent.opacity(0.16) : Palette.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(on ? Palette.accent.opacity(0.5) : Palette.line, lineWidth: 0.8))
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("changes.file.\(idx)")
                    .accessibilityValue(on ? "selected" : "")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading && diff == nil {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(Palette.accentInk)
                Text(L10n.t("正在读取本轮改动…")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let err = error, diff == nil {
            VStack(spacing: 10) {
                Text(err).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.red).multilineTextAlignment(.center)
                Button(L10n.t("重试")) { Task { await load() } }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("changes.retry")
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let d = diff {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(selectedFile?.label ?? d.path)
                            .font(Typo.mono(11.5))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(changeKind(d))
                            .font(Font.dshScaled(size: 10.5, weight: .semibold))
                            .foregroundStyle(Palette.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                    if d.kind == "text" {
                        if (d.hunks ?? []).isEmpty {
                            Text(L10n.t("该文件在本轮没有文本差异"))
                                .font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted).padding(14)
                        } else {
                            DiffView(patch: d.unifiedPatch)
                                .accessibilityIdentifier("changes.diff")
                                .padding(.horizontal, 10)
                        }
                        if d.coarse == true {
                            Text(L10n.t("逐行对比超时，已按整文件替换显示"))
                                .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.amber)
                                .padding(.horizontal, 14)
                        }
                    } else if d.kind == "binary" {
                        notice(L10n.t("二进制文件，不显示文本差异"))
                    } else if d.kind == "oversized" {
                        notice(L10n.t("文件过大，未保存本轮对比"))
                    } else {
                        notice(L10n.t("该文件没有可显示的本轮差异"))
                    }
                }
                .padding(.bottom, 30)
            }
        } else {
            Spacer()
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(Font.dshScaled(size: 12.5))
            .foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
            .padding(.horizontal, 14)
    }

    private func changeKind(_ d: WorkspaceFileDiff) -> String {
        if d.before == false, d.after == true { return L10n.t("新建文件") }
        if d.before == true, d.after == false { return L10n.t("删除文件") }
        return L10n.t("修改文件")
    }

    private func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func load() async {
        guard let sid = app.sessionId else { return }
        let requested = index
        loading = true
        error = nil
        diff = nil
        defer { if requested == index { loading = false } }
        do {
            let d = try await app.api.workspaceChangeDiff(sid, seq: summary.seq, index: requested)
            guard sid == app.sessionId, requested == index else { return }
            diff = d
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            guard requested == index else { return }
            self.error = app.errorText(error, action: L10n.t("读取本轮改动"))
        }
    }
}
