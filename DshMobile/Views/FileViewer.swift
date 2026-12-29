import SwiftUI
import UIKit
import PDFKit
import WebKit
import ImageIO

// MARK: - Image downsampling (keeps large photos from blowing up memory)

enum ImageDownsampler {
    /// Decodes image data into a display-sized `UIImage` (max edge `maxPixel`), falling back to
    /// `UIImage(data:)` for formats ImageIO cannot thumbnail.
    static func decode(data: Data, maxPixel: CGFloat = 4096) -> UIImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return UIImage(data: data)
    }
}

// MARK: - Shared small states

struct ViewerLoading: View {
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Palette.accentInk)
            Text(text).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

struct ViewerError: View {
    let text: String
    let onRetry: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            EmptyHint(icon: "exclamationmark.triangle", title: L10n.t("加载失败"), detail: text)
            PrimaryButton(title: L10n.t("重试"), icon: "arrow.clockwise", tone: .neutral, action: onRetry)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

// MARK: - Tabs & routes

enum ViewerTab: String, CaseIterable, Identifiable, Hashable {
    case changes = "变更"
    case files = "文件"
    case results = "结果"
    var id: String { rawValue }
    /// Localized display label. `rawValue` stays Chinese because UI tests (and accessibility
    /// identifiers like `viewer.tab.变更`) depend on it.
    var label: String {
        switch self {
        case .changes: return L10n.t("变更")
        case .files: return L10n.t("文件")
        case .results: return L10n.t("结果")
        }
    }
}

enum FileViewerRoute: Hashable {
    case file(String)
    case diff(String)
}

// MARK: - FileViewer (07 / 08 + 结果 / 文件 / 变更 三分段)

struct FileViewer: View {
    @EnvironmentObject var app: AppState
    @State private var tab: ViewerTab
    @State private var navPath: [FileViewerRoute] = []

    // results
    @State private var results: [ResultSummary] = []
    @State private var artifacts: [ResultSummary] = []
    @State private var loadingResults = false
    @State private var resultsError: String?
    // diffs
    @State private var diffs: DiffsResponse?
    @State private var loadingDiffs = false
    @State private var diffsError: String?
    // files
    @State private var currentPath = ""
    @State private var tree: FileTree?
    @State private var loadingTree = false
    @State private var treeError: String?
    // bookkeeping
    @State private var loadedTabs: Set<ViewerTab> = []
    /// Non-nil when this viewer was opened straight from a conversation file link/result chip.
    /// In that case the file detail is the only screen in the stack, and its back control must
    /// close the whole route instead of exposing the workspace file browser underneath.
    private let initialPath: String?

    init(initialTab: ViewerTab = .changes, initialPath: String? = nil) {
        self.initialPath = initialPath
        if let p = initialPath, !p.isEmpty {
            _tab = State(initialValue: .files)
            _navPath = State(initialValue: [.file(p)])
        } else {
            _tab = State(initialValue: initialTab)
        }
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ZStack {
                Palette.bg.ignoresSafeArea()
                VStack(spacing: 0) {
                    topBar
                    tabBar
                    Rectangle().fill(Palette.line).frame(height: 1)
                    tabContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: FileViewerRoute.self) { route in
                switch route {
                case .file(let path):
                    FileContentView(path: path,
                                    directEntry: initialPath != nil && navPath.count == 1)
                        .environmentObject(app)
                case .diff(let path):
                    DiffDetailView(path: path).environmentObject(app)
                }
            }
        }
        .frame(maxWidth: PadLayout.pageMaxWidth)
        .task {
            ensureLoaded(tab)
            if tab == .files && tree == nil && navPath.isEmpty { await loadTree("") }
        }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                app.closeRoute()
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left").font(Font.dshScaled(size: 15, weight: .semibold))
                    Text(L10n.t("返回")).font(Font.dshScaled(size: 15))
                }
                .foregroundStyle(Palette.text)
                .padding(.vertical, 6)
                .padding(.trailing, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("viewer.back")

            VStack(alignment: .leading, spacing: 1) {
                Text(tabTitle).font(Font.dshScaled(size: 15.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                Text(tabSubtitle).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                refreshCurrent()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(Font.dshScaled(size: 13, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Palette.floating))
                    .overlay(Circle().stroke(Palette.line, lineWidth: 0.6))
                    .shadow(color: Palette.shadow.opacity(0.9), radius: 9, y: 2)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L10n.t("刷新"))
            .accessibilityIdentifier("viewer.refresh")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var tabTitle: String {
        switch tab {
        case .changes: return L10n.t("结果与变更")
        case .files: return L10n.t("工作区文件")
        case .results: return L10n.t("结果与产物")
        }
    }

    private var tabSubtitle: String {
        let sid = app.sessionId ?? ""
        let s = app.session(by: sid) ?? app.session
        let title = s?.title ?? ""
        switch tab {
        case .changes:
            if let d = diffs { return L10n.f("%@ 个变更文件", "\(d.files.count)") + (d.git ? " · git" : L10n.t(" · 非 git")) }
            return title.isEmpty ? L10n.t("只读查看") : title
        case .files:
            return currentPath.isEmpty ? L10n.t("工作区根目录 · 只读") : "/" + currentPath
        case .results:
            return L10n.f("%@ 个工具输出 · %@ 个产物", "\(results.count)", "\(artifacts.count)")
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(ViewerTab.allCases) { t in
                Button {
                    tab = t
                    ensureLoaded(t)
                    if t == .files && tree == nil && !loadingTree { Task { await loadTree(currentPath) } }
                } label: {
                    Text(t.label)
                        .font(Font.dshScaled(size: 13, weight: .semibold))
                        .foregroundStyle(tab == t ? Palette.text : Palette.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(tab == t ? Palette.floating : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("viewer.tab.\(t.rawValue)")
            }
        }
        .padding(3)
        .background(Capsule().fill(Palette.surface2))
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .changes: changesTab
        case .files: filesTab
        case .results: resultsTab
        }
    }

    private func ensureLoaded(_ t: ViewerTab) {
        switch t {
        case .changes:
            if !loadedTabs.contains(.changes) && !loadingDiffs && diffs == nil { Task { await loadDiffs() } }
        case .files:
            if !loadedTabs.contains(.files) && !loadingTree && tree == nil && navPath.isEmpty { Task { await loadTree(currentPath) } }
        case .results:
            if !loadedTabs.contains(.results) && !loadingResults && results.isEmpty && artifacts.isEmpty { Task { await loadResults() } }
        }
    }

    private func refreshCurrent() {
        switch tab {
        case .changes:
            loadedTabs.remove(.changes)
            Task { await loadDiffs() }
        case .files:
            Task { await loadTree(currentPath) }
        case .results:
            loadedTabs.remove(.results)
            Task { await loadResults() }
        }
    }

    // MARK: - changes tab

    @ViewBuilder
    private var changesTab: some View {
        if loadingDiffs && diffs == nil {
            ViewerLoading(text: L10n.t("正在读取变更…"))
        } else if let err = diffsError, diffs == nil {
            ViewerError(text: err) { Task { await loadDiffs() } }
        } else if let d = diffs {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Pill(text: d.git ? L10n.t("Git 变更") : L10n.t("文件变更"), tone: d.git ? .accent : .neutral, icon: "arrow.triangle.branch")
                        if let root = d.root, !root.isEmpty {
                            Text(PathUtil.baseName(root)).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(L10n.f("%@ 个文件", "\(d.files.count)")).font(Font.dshScaled(size: 11.5, weight: .medium)).foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 2)
                    .padding(.top, 10)
                    if let err = diffsError { ErrorBanner(text: err) { Task { await loadDiffs() } } }
                    if d.files.isEmpty {
                        EmptyHint(icon: "checkmark.circle", title: L10n.t("没有未提交的变更"), detail: d.git ? L10n.t("工作区干净，或该会话尚未修改任何文件") : L10n.t("当前工作区不是 Git 仓库，且没有检测到文件变动"))
                    } else {
                        VStack(spacing: 8) {
                            ForEach(d.files) { f in diffRow(f) }
                        }
                        if d.truncated == true {
                            Text(L10n.f("变更列表过长 · 仅列出前 %@ 个文件", "\(d.files.count)")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.amber)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 30)
            }
            .refreshable { await loadDiffs() }
        } else {
            ViewerLoading(text: L10n.t("正在读取变更…"))
        }
    }

    private func statusTone(_ status: String) -> Tone {
        switch status {
        case "added": return .green
        case "deleted": return .red
        case "renamed": return .purple
        default: return .amber
        }
    }

    private func diffRow(_ f: DiffFileItem) -> some View {
        Button {
            navPath.append(.diff(f.path))
        } label: {
            HStack(spacing: 9) {
                Text(f.statusLetter)
                    .font(Typo.monoBold(11))
                    .foregroundStyle(statusTone(f.status).color)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(statusTone(f.status).bg))
                VStack(alignment: .leading, spacing: 2) {
                    Text(PathUtil.baseName(f.path))
                        .font(Font.dshScaled(size: 13.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(directoryOf(f.path))
                        .font(Typo.mono(10.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    if f.additions > 0 { Text("+\(f.additions)").font(Typo.monoBold(11)).foregroundStyle(Palette.green) }
                    if f.deletions > 0 { Text("−\(f.deletions)").font(Typo.monoBold(11)).foregroundStyle(Palette.red) }
                }
                Image(systemName: "chevron.right").font(Font.dshScaled(size: 10, weight: .semibold)).foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("diffRow.\(PathUtil.baseName(f.path))")
    }

    private func directoryOf(_ path: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        return dir.isEmpty ? "/" : dir
    }

    // MARK: - files tab

    @ViewBuilder
    private var filesTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.amber)
                Text(currentPath.isEmpty ? L10n.t("工作区根目录") : "/" + currentPath)
                    .font(Typo.mono(11.5))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if loadingTree { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Rectangle().fill(Palette.line).frame(height: 1)

            if loadingTree && tree == nil {
                ViewerLoading(text: L10n.t("正在读取目录…"))
            } else if let err = treeError, tree == nil {
                ViewerError(text: err) { Task { await loadTree(currentPath) } }
            } else if let t = tree {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if !t.path.isEmpty {
                            Button {
                                goUp()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.up.left").font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.muted).frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 7).fill(Palette.surface2))
                                    Text("..").font(Typo.monoBold(13)).foregroundStyle(Palette.muted)
                                    Spacer()
                                    Text(L10n.t("上级目录")).font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.surface.opacity(0.6)))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle())
                        }
                        if let err = treeError { ErrorBanner(text: err) { Task { await loadTree(currentPath) } } }
                        if t.entries.isEmpty {
                            EmptyHint(icon: "folder", title: L10n.t("空目录"), detail: L10n.t("这个目录下没有任何文件"))
                        }
                        ForEach(t.entries) { node in fileNodeRow(node) }
                        if t.truncated == true {
                            Text(L10n.f("目录条目过多 · 仅显示前 %@ 项", "\(t.entries.count)")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.amber).padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 30)
                }
                .refreshable { await loadTree(currentPath) }
            } else {
                ViewerLoading(text: L10n.t("正在读取目录…"))
            }
        }
    }

    private func fileNodeRow(_ node: FileNode) -> some View {
        Button {
            if node.blocked == true {
                app.toast(L10n.t("该路径不在允许访问的工作区范围内"), tone: .amber)
                return
            }
            if node.isDir {
                Task { await loadTree(node.path) }
            } else {
                navPath.append(.file(node.path))
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: node.isDir ? "folder.fill" : iconForFile(node.name))
                    .font(Font.dshScaled(size: 12, weight: .semibold))
                    .foregroundStyle(node.isDir ? Palette.amber : Palette.accentInk)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.surface2))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(node.name)
                            .font(Font.dshScaled(size: 13.5, weight: node.isDir ? .semibold : .medium))
                            .foregroundStyle(node.blocked == true ? Palette.faint : Palette.text)
                            .lineLimit(1)
                        if node.symlink == true {
                            Image(systemName: "link").font(Font.dshScaled(size: 9, weight: .semibold)).foregroundStyle(Palette.faint)
                        }
                        if node.blocked == true {
                            Pill(text: L10n.t("受限"), tone: .red)
                        }
                    }
                    if !node.isDir {
                        Text(fileSubtitle(node))
                            .font(Font.dshScaled(size: 11))
                            .foregroundStyle(Palette.faint)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if node.isDir {
                    Image(systemName: "chevron.right").font(Font.dshScaled(size: 10, weight: .semibold)).foregroundStyle(Palette.faint)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("fileNode.\(node.name)")
    }

    private func fileSubtitle(_ node: FileNode) -> String {
        var parts: [String] = []
        if let s = node.size { parts.append(Fmt.bytes(s)) }
        if let m = node.mime, !m.isEmpty { parts.append(m) }
        if let ext = node.name.split(separator: ".").last, node.name.contains("."), parts.isEmpty {
            parts.append(String(ext).uppercased())
        }
        return parts.joined(separator: " · ")
    }

    private func goUp() {
        let parent = (currentPath as NSString).deletingLastPathComponent
        Task { await loadTree(parent) }
    }

    private func iconForFile(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "bmp"].contains(ext) { return "photo" }
        if ["mp4", "mov", "m4v", "webm", "mkv", "avi", "3gp", "flv", "wmv"].contains(ext) { return "film" }
        if ["mp3", "m4a", "wav", "aac", "flac", "ogg", "aiff", "caf"].contains(ext) { return "music.note" }
        if ext == "pdf" { return "doc.richtext" }
        if ["zip", "gz", "tar", "tgz", "7z", "rar"].contains(ext) { return "doc.zipper" }
        if ["json", "yaml", "yml", "toml", "xml", "plist"].contains(ext) { return "curlybraces" }
        if ["md", "markdown", "txt", "rst"].contains(ext) { return "doc.text" }
        if ["html", "htm", "css", "scss", "js", "ts", "tsx", "jsx", "swift", "py", "sh", "go", "rs", "java", "c", "cpp", "h"].contains(ext) { return "chevron.left.forwardslash.chevron.right" }
        return "doc"
    }

    // MARK: - results tab

    @ViewBuilder
    private var resultsTab: some View {
        if loadingResults && results.isEmpty && artifacts.isEmpty {
            ViewerLoading(text: L10n.t("正在读取结果列表…"))
        } else if let err = resultsError, results.isEmpty && artifacts.isEmpty {
            ViewerError(text: err) { Task { await loadResults() } }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let err = resultsError { ErrorBanner(text: err) { Task { await loadResults() } } }
                    if results.isEmpty && artifacts.isEmpty {
                        EmptyHint(icon: "doc.on.doc", title: L10n.t("还没有结果"), detail: L10n.t("执行工具后，输出与产物文件会出现在这里"))
                    }
                    if !results.isEmpty {
                        SectionHeader(title: L10n.t("工具输出"), trailing: L10n.f("%@ 个", "\(results.count)")).padding(.top, 6)
                        VStack(spacing: 8) {
                            ForEach(results) { r in resultRow(r) }
                        }
                    }
                    if !artifacts.isEmpty {
                        SectionHeader(title: L10n.t("产物文件"), trailing: L10n.f("%@ 个", "\(artifacts.count)")).padding(.top, 8)
                        VStack(spacing: 8) {
                            ForEach(artifacts) { a in artifactRow(a) }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 30)
            }
            .refreshable { await loadResults() }
        }
    }

    private func resultRow(_ r: ResultSummary) -> some View {
        Button {
            app.openRoute(.result(r.rid))
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "terminal.fill")
                    .font(Font.dshScaled(size: 11, weight: .semibold))
                    .foregroundStyle(r.isError == true ? Palette.red : Palette.accentInk)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.surface2))
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.displayTitle)
                        .font(Font.dshScaled(size: 13.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(resultSubtitle(r))
                        .font(Font.dshScaled(size: 11))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let code = r.exitCode {
                    Text("exit \(code)")
                        .font(Typo.monoBold(10.5))
                        .foregroundStyle(code == 0 ? Palette.green : Palette.red)
                }
                Image(systemName: "chevron.right").font(Font.dshScaled(size: 10, weight: .semibold)).foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("resultRow.\(r.rid)")
    }

    private func resultSubtitle(_ r: ResultSummary) -> String {
        var parts: [String] = []
        if let t = r.tool, !t.isEmpty { parts.append(t) }
        if let s = r.size { parts.append(Fmt.bytes(s)) }
        if let d = r.durationMs { parts.append(Fmt.duration(d)) }
        parts.append(r.rid)
        return parts.joined(separator: " · ")
    }

    private func artifactRow(_ a: ResultSummary) -> some View {
        let path = a.path ?? ""
        return Button {
            if path.isEmpty {
                app.openRoute(.result(a.rid))
            } else {
                navPath.append(.file(path))
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: a.kind == "image" ? "photo.fill" : "doc.fill")
                    .font(Font.dshScaled(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.purple)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.surface2))
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.title ?? (path.isEmpty ? a.rid : PathUtil.baseName(path)))
                        .font(Font.dshScaled(size: 13.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(artifactSubtitle(a))
                        .font(Font.dshScaled(size: 11))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(Font.dshScaled(size: 10, weight: .semibold)).foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("artifactRow.\(a.rid)")
    }

    private func artifactSubtitle(_ a: ResultSummary) -> String {
        var parts: [String] = []
        if let p = a.path, !p.isEmpty { parts.append(p) }
        if let s = a.size { parts.append(Fmt.bytes(s)) }
        if let m = a.mime, !m.isEmpty { parts.append(m) }
        return parts.joined(separator: " · ")
    }

    // MARK: - loaders

    private func loadDiffs() async {
        guard let sid = app.sessionId else {
            diffsError = L10n.t("会话已关闭")
            return
        }
        guard !loadingDiffs else { return }
        loadingDiffs = true
        diffsError = nil
        defer { loadingDiffs = false }
        do {
            let d = try await app.api.diffs(sid)
            diffs = d
            loadedTabs.insert(.changes)
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            diffsError = app.errorText(error, action: L10n.t("加载变更"))
        }
    }

    private func loadResults() async {
        guard let sid = app.sessionId else {
            resultsError = L10n.t("会话已关闭")
            return
        }
        guard !loadingResults else { return }
        loadingResults = true
        resultsError = nil
        defer { loadingResults = false }
        do {
            async let r = app.api.results(sid)
            async let a = app.api.artifacts(sid)
            let (rr, aa) = try await (r, a)
            results = rr
            artifacts = aa
            loadedTabs.insert(.results)
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            resultsError = app.errorText(error, action: L10n.t("加载结果列表"))
        }
    }

    private func loadTree(_ path: String) async {
        guard let sid = app.sessionId else {
            treeError = L10n.t("会话已关闭")
            return
        }
        loadingTree = true
        treeError = nil
        defer { loadingTree = false }
        do {
            let t = try await app.api.fileTree(sessionId: sid, path: path)
            tree = t
            currentPath = t.path
            loadedTabs.insert(.files)
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            treeError = app.errorText(error, action: L10n.t("浏览文件"))
        }
    }
}

// MARK: - FileContentView (07 文件 / 富格式分发)

struct FileContentView: View {
    @EnvironmentObject var app: AppState
    let path: String
    /// Opened directly from a conversation file link / result chip. The only screen in the
    /// file navigation stack in that case: back closes the route to the session (not to the
    /// workspace browser), and local images auto-open in the full-screen Photos-style viewer.
    let directEntry: Bool

    enum Mode: Equatable {
        case loading
        case text
        case markdown
        case csv
        case image
        case pdf
        case html
        case video
        case audio
        case mediaUnsupported
        case limit(LimitKind.Info)
        case binary
        case failed(String)
    }

    @State private var mode: Mode = .loading
    @State private var lines: [TextLine] = []
    @State private var nextOffset = 0
    @State private var eof = true
    @State private var totalLines = 0
    @State private var size: Int?
    @State private var mime: String = ""
    @State private var rawData: Data?
    @State private var decodedImage: UIImage?
    @State private var htmlString: String = ""
    @State private var loadingMore = false
    @State private var showShare = false
    @State private var shareURL: URL?
    @State private var language: SyntaxLanguage?
    @State private var downloadProgress: DownloadProgress?
    @State private var preparingShare = false
    @State private var shareProgress: DownloadProgress?
    @State private var mediaKind: MediaKind = .video
    @State private var mediaURL: URL?
    @State private var showPhotoViewer = false
    @State private var didAutoPresentPhoto = false

    private var fileName: String { PathUtil.baseName(path) }

    private var displayImage: UIImage? {
        decodedImage ?? rawData.flatMap { UIImage(data: $0) }
    }

    private var textContent: String {
        lines.map { $0.text }.joined(separator: "\n")
    }

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Rectangle().fill(Palette.line).frame(height: 1)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(fileName)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(directEntry)
        .toolbarBackground(Palette.bg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(Palette.isDark ? .dark : .light, for: .navigationBar)
        .tint(Palette.accentInk)
        .toolbar {
            if directEntry {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.closeRoute()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(Font.dshScaled(size: 15, weight: .semibold))
                    }
                    .accessibilityLabel(L10n.t("返回会话"))
                    .accessibilityIdentifier("file.back")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    app.copyToPasteboard(path, label: L10n.t("已复制路径"))
                } label: {
                    Image(systemName: "link").font(Font.dshScaled(size: 13, weight: .semibold))
                }
                .accessibilityLabel(L10n.t("复制路径"))

                Button {
                    Task { await copyContent() }
                } label: {
                    Image(systemName: "doc.on.doc").font(Font.dshScaled(size: 13, weight: .semibold))
                }
                .accessibilityLabel(L10n.t("复制内容"))
                .accessibilityIdentifier("file.copy")

                Button {
                    Task { await share() }
                } label: {
                    if preparingShare {
                        ProgressView().controlSize(.mini).tint(Palette.accentInk)
                    } else {
                        Image(systemName: "square.and.arrow.up").font(Font.dshScaled(size: 13, weight: .semibold))
                    }
                }
                .disabled(preparingShare)
                .accessibilityLabel(preparingShare ? L10n.t("正在准备分享文件") : L10n.t("分享文件"))
                .accessibilityIdentifier("file.share")
            }
        }
        .task {
            await load()
            autoPresentPhotoIfNeeded()
        }
        .onChange(of: mode) { _, _ in
            autoPresentPhotoIfNeeded()
        }
        .fullScreenCover(isPresented: $showPhotoViewer) {
            if let img = displayImage {
                PhotoViewerScreen(image: img,
                                  fileName: fileName,
                                  path: path,
                                  rawData: rawData,
                                  onClose: closePhotoViewer)
            }
        }
        .sheet(isPresented: $showShare) {
            if let u = shareURL { ActivityView(items: [u]) }
        }
        .overlay(alignment: .bottom) {
            if let p = shareProgress {
                shareProgressView(p)
            }
        }
    }

    /// A conversation image is a destination in its own right: once its bytes are loaded,
    /// open the Photos-style full-screen viewer directly. Closing it closes the file route
    /// (one step back to the conversation), while file-browser images stay in the file stack.
    private func autoPresentPhotoIfNeeded() {
        guard directEntry, mode == .image, displayImage != nil, !didAutoPresentPhoto else { return }
        didAutoPresentPhoto = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard directEntry, mode == .image, displayImage != nil, !showPhotoViewer else { return }
            showPhotoViewer = true
        }
    }

    private func closePhotoViewer() {
        showPhotoViewer = false
        if directEntry { app.closeRoute() }
    }

    private func shareProgressView(_ p: DownloadProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up")
                    .font(Font.dshScaled(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.accentInk)
                let detail = p.fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? Fmt.bytes(p.received)
                Text(L10n.f("正在准备分享文件 · %@", detail))
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if let f = p.fraction {
                ProgressView(value: f)
                    .progressViewStyle(.linear)
                    .tint(Palette.accentInk)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Palette.accentInk)
            }
        }
        .padding(12)
        .frame(maxWidth: 340)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface2))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share.progress")
    }

    // MARK: header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Pill(text: L10n.t("只读"), tone: .neutral, icon: "lock.fill")
                    if !mime.isEmpty { chip(mime) }
                    if let size { chip(Fmt.bytes(size)) }
                    if totalLines > 0 { chip(L10n.f("%@ 行", "\(totalLines)")) }
                    if mode == .markdown { chip("Markdown") }
                    if mode == .csv { chip(L10n.t("表格")) }
                    if mode == .binary { chip(L10n.t("二进制")) }
                    if mode == .text, language != nil {
                        chip(language?.displayName ?? "")
                    }
                    if mode == .video { chip(L10n.t("视频")) }
                    if mode == .audio { chip(L10n.t("音频")) }
                    if mode == .mediaUnsupported { chip(L10n.t("不支持的媒体格式")) }
                }
            }
            Text(path)
                .font(Typo.mono(11))
                .foregroundStyle(Palette.faint)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(Typo.mono(10.5))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Palette.surface2))
            .overlay(Capsule().stroke(Palette.line, lineWidth: 0.8))
            .fixedSize()
    }

    // MARK: content

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .loading:
            if let p = downloadProgress {
                downloadProgressView(p)
            } else {
                ViewerLoading(text: L10n.t("正在读取文件…"))
            }
        case .failed(let msg):
            ViewerError(text: msg) { Task { await load() } }
        case .text:
            ScrollView {
                VStack(spacing: 10) {
                    CodeLinesView(lines: lines, highlightComments: true, language: language)
                    pager
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        case .markdown:
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    MarkdownText(text: textContent, baseSize: 14.5)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 1))
                    pager
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        case .csv:
            ScrollView {
                VStack(spacing: 10) {
                    CsvTable(lines: lines)
                    pager
                }
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        case .image:
            imageView
        case .pdf:
            PDFKitView(data: rawData ?? Data())
                .background(Palette.bg)
        case .html:
            VStack(spacing: 0) {
                HTMLWebView(html: htmlString)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text(L10n.t("沙箱预览 · 已禁用 JavaScript · 只读"))
                    .font(Font.dshScaled(size: 10.5))
                    .foregroundStyle(Palette.faint)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Palette.surface)
            }
        case .binary:
            binaryView
        case .video, .audio:
            if let u = mediaURL {
                MediaPlayerView(url: u, kind: mediaKind, fileName: fileName, size: size, mime: mime)
            } else {
                ViewerError(text: L10n.t("无法生成媒体地址")) { Task { await load() } }
            }
        case .mediaUnsupported:
            unsupportedMediaView
        case .limit(let info):
            limitView(info)
        }
    }

    // MARK: download progress / limits / unsupported media

    private func downloadProgressView(_ p: DownloadProgress) -> some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface2).frame(width: 72, height: 72)
                Image(systemName: "arrow.down.circle").font(Font.dshScaled(size: 28, weight: .light)).foregroundStyle(Palette.accentInk)
            }
            Text(fileName)
                .font(Font.dshScaled(size: 16, weight: .semibold))
                .foregroundStyle(Palette.text)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            VStack(spacing: 8) {
                if let f = p.fraction {
                    ProgressView(value: f)
                        .progressViewStyle(.linear)
                        .tint(Palette.accentInk)
                    HStack {
                        Text("\(Int((f * 100).rounded()))%")
                            .font(Typo.monoBold(12))
                            .foregroundStyle(Palette.accentInk)
                        Spacer()
                        Text(Fmt.bytes(p.received) + " / " + Fmt.bytes(p.total))
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.muted)
                    }
                } else {
                    ProgressView().controlSize(.small).tint(Palette.accentInk)
                    Text(L10n.f("已下载 %@", Fmt.bytes(p.received)))
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.muted)
                }
            }
            .padding(14)
            .frame(maxWidth: 300)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 1))
            Text(L10n.t("正在流式下载预览文件 · 超过上限时会提示改用分享"))
                .font(Font.dshScaled(size: 11.5))
                .foregroundStyle(Palette.faint)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("download.progress")
    }

    private func limitView(_ info: LimitKind.Info) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface2).frame(width: 72, height: 72)
                    Image(systemName: info.kind.icon).font(Font.dshScaled(size: 28, weight: .light)).foregroundStyle(Palette.amber)
                }
                Text(L10n.t("文件超出预览上限"))
                    .font(Font.dshScaled(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .accessibilityIdentifier("file.limit.title")
                Text(fileName)
                    .font(Font.dshScaled(size: 13))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    if !mime.isEmpty { chip(mime) }
                    chip(Fmt.bytes(info.size))
                    chip(L10n.f("上限 %@", PreviewLimits.sizeText(for: info.kind)))
                }
                Text(limitDetailText(info))
                    .font(Font.dshScaled(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 26)
                    .accessibilityIdentifier("file.limit.detail")
                GhostButton(title: L10n.t("分享文件"), icon: "square.and.arrow.up", tone: .accent) {
                    Task { await share() }
                }
                .accessibilityIdentifier("file.limit.share")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
            .padding(.bottom, 30)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("file.limit")
    }

    private func limitDetailText(_ info: LimitKind.Info) -> String {
        if info.kind == .media {
            return L10n.f("该媒体文件大小 %@，超过 App 内播放上限 %@。可分享到其他 App 播放或保存，或到电脑上查看。", Fmt.bytes(info.size), PreviewLimits.sizeText(for: info.kind))
        }
        return L10n.f("该%@文件大小 %@，超过 App 内预览上限 %@。为避免占用过多内存，可分享到其他 App 打开，或到电脑上查看。", info.kind.label, Fmt.bytes(info.size), PreviewLimits.sizeText(for: info.kind))
    }

    private var unsupportedMediaView: some View {
        ScrollView {
            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface2).frame(width: 72, height: 72)
                    Image(systemName: "film").font(Font.dshScaled(size: 28, weight: .light)).foregroundStyle(Palette.muted)
                }
                Text(L10n.t("该格式暂不支持 App 内播放"))
                    .font(Font.dshScaled(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .accessibilityIdentifier("media.unsupported.title")
                Text(fileName)
                    .font(Font.dshScaled(size: 13))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    if !mime.isEmpty { chip(mime) }
                    if let size { chip(Fmt.bytes(size)) }
                    chip(L10n.t("不支持的媒体格式"))
                }
                Text(L10n.f("iOS 系统播放器不支持 %@ 容器或编码。可分享到其他 App（如 VLC）播放，或在电脑上打开。", PathUtil.fileExtension(path).uppercased()))
                    .font(Font.dshScaled(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                GhostButton(title: L10n.t("分享文件"), icon: "square.and.arrow.up", tone: .accent) {
                    Task { await share() }
                }
                .accessibilityIdentifier("media.unsupported.share")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
            .padding(.bottom, 30)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("media.unsupported")
    }

    @ViewBuilder
    private var pager: some View {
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
        } else if totalLines > 0 && mode != .markdown {
            Text(L10n.f("已显示全部 %@ 行", "\(totalLines)"))
                .font(Font.dshScaled(size: 11))
                .foregroundStyle(Palette.faint)
                .frame(maxWidth: .infinity)
        }
    }

    private var imageView: some View {
        ZStack {
            Palette.bg
            if let img = displayImage {
                Button {
                    showPhotoViewer = true
                } label: {
                    Image(uiImage: img)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("file.image")
                .accessibilityLabel(L10n.f("全屏查看 %@", fileName))
                .accessibilityHint(L10n.t("双指缩放、双击放大"))
            } else {
                EmptyHint(icon: "photo", title: L10n.t("无法解码图片"), detail: L10n.t("文件可能已损坏或格式不受支持"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.bg)
        .overlay(alignment: .bottom) {
            if displayImage != nil {
                Text(L10n.t("点按全屏查看"))
                    .font(Font.dshScaled(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Palette.surface.opacity(0.92)))
                    .overlay(Capsule().stroke(Palette.line, lineWidth: 0.7))
                    .padding(.bottom, 14)
                    .allowsHitTesting(false)
            }
        }
    }

    private var binaryView: some View {
        ScrollView {
            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface2).frame(width: 72, height: 72)
                    Image(systemName: "doc.zipper").font(Font.dshScaled(size: 28, weight: .light)).foregroundStyle(Palette.muted)
                }
                Text(fileName).font(Font.dshScaled(size: 16, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2).multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    if !mime.isEmpty { chip(mime) }
                    if let size { chip(Fmt.bytes(size)) }
                    chip(L10n.t("二进制"))
                }
                Text(L10n.t("二进制文件无法按文本预览。可分享到其他 App 查看，或在电脑上打开。"))
                    .font(Font.dshScaled(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                GhostButton(title: L10n.t("分享文件"), icon: "square.and.arrow.up", tone: .accent) {
                    Task { await share() }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 46)
            .padding(.bottom, 30)
        }
    }

    // MARK: loading

    private func load() async {
        guard let sid = app.sessionId else {
            mode = .failed(L10n.t("会话已关闭"))
            return
        }
        mode = .loading
        lines = []
        totalLines = 0
        nextOffset = 0
        eof = true
        rawData = nil
        decodedImage = nil
        htmlString = ""
        language = nil
        downloadProgress = nil
        mediaURL = nil
        showPhotoViewer = false
        didAutoPresentPhoto = false
        preparingShare = false
        shareProgress = nil
        size = nil
        mime = ""
        let ext = PathUtil.fileExtension(path)

        do {
            // 1) Media containers AVFoundation cannot decode natively (webm / mkv / flac / ogg …)
            if MediaUtil.isUnsupportedMedia(path: path) {
                if let f = try? await app.api.fileStat(sessionId: sid, path: path) {
                    size = f.size
                    mime = f.mime ?? ""
                }
                mode = .mediaUnsupported
                return
            }
            // 2) Natively playable media — streamed in place via AVPlayer + Range requests
            if let kind = MediaUtil.kind(for: path) {
                let f = try? await app.api.fileStat(sessionId: sid, path: path)
                size = f?.size
                mime = f?.mime ?? ""
                if let s = f?.size, s > PreviewLimits.mediaBytes {
                    mode = .limit(LimitKind.Info(kind: .media, size: s, mime: mime))
                    return
                }
                guard let url = app.api.fileRawURL(sessionId: sid, path: path) else {
                    mode = .failed(L10n.t("无法生成媒体地址"))
                    return
                }
                mediaURL = url
                mediaKind = kind
                mode = kind == .video ? .video : .audio
                return
            }
            // 3) Images (downsampled; downloaded with progress and capped)
            if PathUtil.isImage(path) && ext != "svg" {
                let f = try? await app.api.fileStat(sessionId: sid, path: path)
                let fallbackMime = "image/\(ext == "jpg" ? "jpeg" : ext)"
                let fileMime = (f?.mime?.isEmpty == false ? f?.mime : nil) ?? fallbackMime
                if let s = f?.size {
                    size = s
                    mime = fileMime
                    if s > PreviewLimits.imageBytes {
                        mode = .limit(LimitKind.Info(kind: .image, size: s, mime: fileMime))
                        return
                    }
                }
                let data = try await downloadRaw(sid: sid, knownTotal: f?.size, maxBytes: PreviewLimits.imageBytes)
                rawData = data
                size = f?.size ?? data.count
                mime = fileMime
                if let img = ImageDownsampler.decode(data: data) {
                    decodedImage = img
                    mode = .image
                } else {
                    mode = .binary
                }
                return
            }
            // 4) PDF (downloaded with progress and capped)
            if ext == "pdf" {
                if let f = try? await app.api.fileStat(sessionId: sid, path: path) {
                    size = f.size
                    mime = f.mime ?? "application/pdf"
                    if f.size > PreviewLimits.pdfBytes {
                        mode = .limit(LimitKind.Info(kind: .pdf, size: f.size, mime: mime))
                        return
                    }
                }
                let data = try await downloadRaw(sid: sid, knownTotal: size, maxBytes: PreviewLimits.pdfBytes)
                rawData = data
                if size == nil { size = data.count }
                if mime.isEmpty { mime = "application/pdf" }
                mode = .pdf
                return
            }
            // 5) HTML (downloaded with progress and capped)
            if ext == "html" || ext == "htm" {
                if let f = try? await app.api.fileStat(sessionId: sid, path: path) {
                    size = f.size
                    mime = f.mime ?? "text/html"
                    if f.size > PreviewLimits.htmlBytes {
                        mode = .limit(LimitKind.Info(kind: .html, size: f.size, mime: mime))
                        return
                    }
                }
                let data = try await downloadRaw(sid: sid, knownTotal: size, maxBytes: PreviewLimits.htmlBytes)
                rawData = data
                if size == nil { size = data.count }
                if mime.isEmpty { mime = "text/html" }
                htmlString = String(data: data, encoding: .utf8) ?? L10n.t("<pre>无法解码 HTML 文本</pre>")
                mode = .html
                return
            }
            // 6) Text / code (paged)
            do {
                let c = try await app.api.fileContent(sessionId: sid, path: path, offset: 0, limit: 500)
                mime = c.mime
                size = c.size
                if c.binary {
                    mode = .binary
                    return
                }
                lines = c.page.lines
                nextOffset = c.page.nextOffset
                eof = c.page.eof
                totalLines = c.page.totalLines
                if let b = c.page.totalBytes { size = b }
                if c.mime.lowercased().contains("markdown") || ext == "md" || ext == "markdown" {
                    mode = .markdown
                } else if ext == "csv" || ext == "tsv" || c.mime.lowercased().contains("csv") || c.mime.lowercased().contains("tab-separated") {
                    mode = .csv
                } else {
                    language = SyntaxLanguage.detect(path: path, mime: c.mime)
                    mode = .text
                }
            } catch let e as APIError where e.code == "NOT_TEXT" || e.code == "FILE_TOO_LARGE" || e.code == "BINARY" {
                if let f = try? await app.api.fileStat(sessionId: sid, path: path) {
                    size = f.size
                    mime = f.mime ?? ""
                }
                if e.code == "FILE_TOO_LARGE", let s = size, s > PreviewLimits.textBytes {
                    mode = .limit(LimitKind.Info(kind: .text, size: s, mime: mime))
                } else {
                    mode = .binary
                }
            }
        } catch let limitError as FileLimitExceeded {
            // File grew after /files/stat (or stat was unavailable) and exceeded the preview cap
            // mid-download: switch to the limit state instead of buffering more bytes.
            downloadProgress = nil
            let kind: LimitKind
            let fallbackMime: String
            if ext == "pdf" {
                kind = .pdf
                fallbackMime = "application/pdf"
            } else if ext == "html" || ext == "htm" {
                kind = .html
                fallbackMime = "text/html"
            } else {
                kind = .image
                fallbackMime = "image/\(ext == "jpg" ? "jpeg" : ext)"
            }
            if mime.isEmpty { mime = fallbackMime }
            let shownSize = max(limitError.size, size ?? 0)
            size = shownSize
            mode = .limit(LimitKind.Info(kind: kind, size: shownSize, mime: mime))
        } catch {
            downloadProgress = nil
            if app.handleUnauthorizedIfNeeded(error) { return }
            mode = .failed(app.errorText(error, action: L10n.t("读取文件")))
        }
    }

    private func downloadRaw(sid: String, knownTotal: Int?, maxBytes: Int) async throws -> Data {
        downloadProgress = DownloadProgress(received: 0, total: knownTotal)
        defer { downloadProgress = nil }
        return try await app.api.fileRawDownload(sessionId: sid, path: path, maxBytes: maxBytes) { p in
            Task { @MainActor in
                if mode == .loading { downloadProgress = p }
            }
        }
    }

    private func fetchNextPage() async -> Bool {
        guard let sid = app.sessionId, !loadingMore, !eof else { return false }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let c = try await app.api.fileContent(sessionId: sid, path: path, offset: nextOffset, limit: 500)
            let existing = Set(lines.map { $0.n })
            lines.append(contentsOf: c.page.lines.filter { !existing.contains($0.n) })
            nextOffset = c.page.nextOffset
            eof = c.page.eof
            totalLines = c.page.totalLines
            return true
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return false }
            app.toast(L10n.f("加载更多失败 · %@", "\(app.errorText(error, action: L10n.t("读取文件")))"), tone: .red)
            return false
        }
    }

    private func loadMore() async {
        _ = await fetchNextPage()
    }

    /// Loads the remaining pages via the paged API (bounded to 40 pages = 20,000 lines). Returns
    /// `true` when the whole file is loaded, `false` when more pages remain — callers then fall back
    /// to `GET /files/raw` so nothing is silently truncated.
    @discardableResult
    private func loadAllRemaining() async -> Bool {
        for _ in 0..<40 {
            if eof { break }
            let ok = await fetchNextPage()
            if !ok { break }
        }
        return eof
    }

    // MARK: copy / share

    private func copyContent() async {
        switch mode {
        case .text, .markdown, .csv:
            let complete = await loadAllRemaining()
            if complete {
                app.copyToPasteboard(textContent, label: L10n.t("已复制文件内容"))
            } else if let sid = app.sessionId {
                // More than 20,000 lines: fetch the raw file rather than copying a partial buffer.
                do {
                    let data = try await app.api.fileRawDownload(sessionId: sid, path: path, maxBytes: PreviewLimits.textBytes) { _ in }
                    app.copyToPasteboard(String(decoding: data, as: UTF8.self), label: L10n.t("已复制文件内容"))
                } catch {
                    if app.handleUnauthorizedIfNeeded(error) { return }
                    app.toast(L10n.f("读取完整文件失败 · %@", "\(app.errorText(error, action: L10n.t("读取文件")))"), tone: .red)
                }
            } else {
                app.toast(L10n.t("会话已关闭"), tone: .amber)
            }
        case .html:
            app.copyToPasteboard(htmlString, label: L10n.t("已复制 HTML 源码"))
        case .binary:
            app.toast(L10n.t("二进制文件不支持复制文本 · 请使用分享"), tone: .amber)
        case .image, .pdf:
            app.toast(L10n.t("图片 / PDF 请使用分享保存"), tone: .amber)
        case .video, .audio:
            app.toast(L10n.t("媒体文件不支持复制文本 · 请使用分享"), tone: .amber)
        case .mediaUnsupported:
            app.toast(L10n.t("该文件格式不支持文本复制 · 请使用分享"), tone: .amber)
        case .limit:
            app.toast(L10n.t("文件超出预览上限 · 请使用分享"), tone: .amber)
        default:
            app.toast(L10n.t("文件尚未加载完成"), tone: .amber)
        }
    }

    private func share() async {
        guard let sid = app.sessionId else { return }
        do {
            var url: URL
            switch mode {
            case .text, .markdown, .csv:
                let complete = await loadAllRemaining()
                if complete {
                    url = try writeShareData(Data(textContent.utf8))
                } else {
                    // Beyond 20,000 lines: stream the original file to disk so the share is complete.
                    url = try await downloadForShare(sid: sid)
                }
            case .html:
                // Share the original bytes: `htmlString` is only a lossy preview placeholder for
                // non-UTF-8 HTML files.
                url = try writeShareData(rawData ?? Data(htmlString.utf8))
            case .image, .pdf:
                if let d = rawData {
                    url = try writeShareData(d)
                } else {
                    url = try await downloadForShare(sid: sid)
                }
            case .video, .audio, .mediaUnsupported, .limit, .binary:
                // Stream straight to disk — never hold huge media/archives in memory.
                url = try await downloadForShare(sid: sid)
            default:
                app.toast(L10n.t("文件尚未加载完成"), tone: .amber)
                return
            }
            shareURL = url
            showShare = true
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            app.toast(L10n.f("生成分享文件失败 · %@", "\(app.errorText(error, action: L10n.t("分享")))"), tone: .red)
        }
    }

    private func writeShareData(_ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-share", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName.isEmpty ? "file.bin" : fileName)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func downloadForShare(sid: String) async throws -> URL {
        preparingShare = true
        shareProgress = DownloadProgress(received: 0, total: nil)
        defer {
            preparingShare = false
            shareProgress = nil
        }
        return try await app.api.fileDownloadToTemp(sessionId: sid, path: path, fileName: fileName.isEmpty ? "file.bin" : fileName) { p in
            Task { @MainActor in
                if preparingShare { shareProgress = p }
            }
        }
    }
}

// MARK: - PDFKit wrapper

struct PDFKitView: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.backgroundColor = UIColor(red: 0.03, green: 0.035, blue: 0.05, alpha: 1)
        v.document = PDFDocument(data: data)
        return v
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document == nil { uiView.document = PDFDocument(data: data) }
    }
}

// MARK: - Sandboxed WKWebView (JS disabled)

struct HTMLWebView: UIViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = false
        cfg.defaultWebpagePreferences = prefs
        cfg.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.isOpaque = false
        v.backgroundColor = .clear
        v.scrollView.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.loaded != html {
            context.coordinator.loaded = html
            uiView.loadHTMLString(html, baseURL: nil)
        }
    }

    final class Coordinator {
        var loaded: String?
    }
}

// MARK: - CSV table

struct CsvTable: View {
    let lines: [TextLine]

    var body: some View {
        let rows = lines.map { CsvTable.split($0.text) }
        ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { idx, cols in
                    HStack(spacing: 0) {
                        Text("\(lines[idx].n)")
                            .font(Typo.mono(10))
                            .foregroundStyle(Palette.faint)
                            .frame(width: 34, alignment: .trailing)
                            .padding(.trailing, 6)
                        ForEach(Array(cols.enumerated()), id: \.offset) { _, cell in
                            Text(cell.isEmpty ? " " : cell)
                                .font(idx == 0 ? Typo.monoBold(12) : Typo.mono(12))
                                .foregroundStyle(idx == 0 ? Palette.accentInk : Palette.text)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(minWidth: 76, alignment: .leading)
                        }
                    }
                    .background(idx == 0 ? Palette.surface3 : (idx % 2 == 0 ? Palette.surface.opacity(0.7) : Color.clear))
                }
                if rows.isEmpty {
                    Text(L10n.t("空表格")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted).padding(14)
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.codeBg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 1))
        .padding(.horizontal, 12)
    }

    static func split(_ line: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQ = false
        var i = line.startIndex
        while i < line.endIndex {
            let ch = line[i]
            if ch == "\"" {
                let next = line.index(after: i)
                if inQ, next < line.endIndex, line[next] == "\"" {
                    cur.append("\"")
                    i = next
                } else {
                    inQ.toggle()
                }
            } else if ch == "," && !inQ {
                out.append(cur)
                cur = ""
            } else {
                cur.append(ch)
            }
            i = line.index(after: i)
        }
        out.append(cur)
        return out
    }
}

// MARK: - Diff detail (08 变更 diff)

struct DiffLine: Identifiable {
    enum Kind { case hunk, add, del, ctx, meta }
    let id: Int
    let kind: Kind
    let oldNo: String
    let newNo: String
    let text: String
}

enum DiffParser {
    static func parse(_ patch: String) -> [DiffLine] {
        var out: [DiffLine] = []
        var oldN = 0
        var newN = 0
        var idx = 0
        for raw in patch.components(separatedBy: "\n") {
            defer { idx += 1 }
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if line.hasPrefix("@@") {
                if let r = line.range(of: #"-(\d+)(?:,\d+)?\s+\+(\d+)"#, options: .regularExpression) {
                    let nums = String(line[r]).components(separatedBy: CharacterSet(charactersIn: "-+, ")).compactMap { Int($0) }
                    if let a = nums.first, let b = nums.last {
                        oldN = a
                        newN = b
                    }
                }
                out.append(DiffLine(id: idx, kind: .hunk, oldNo: "", newNo: "", text: line))
            } else if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("new file") || line.hasPrefix("deleted file") || line.hasPrefix("similarity") || line.hasPrefix("rename ") || line.hasPrefix("old mode") || line.hasPrefix("new mode") {
                out.append(DiffLine(id: idx, kind: .meta, oldNo: "", newNo: "", text: line))
            } else if line.hasPrefix("+") {
                out.append(DiffLine(id: idx, kind: .add, oldNo: "", newNo: "\(newN)", text: String(line.dropFirst())))
                newN += 1
            } else if line.hasPrefix("-") {
                out.append(DiffLine(id: idx, kind: .del, oldNo: "\(oldN)", newNo: "", text: String(line.dropFirst())))
                oldN += 1
            } else if line.hasPrefix(" ") {
                out.append(DiffLine(id: idx, kind: .ctx, oldNo: "\(oldN)", newNo: "\(newN)", text: String(line.dropFirst())))
                oldN += 1
                newN += 1
            } else if line.isEmpty {
                continue
            } else if line.hasPrefix("\\") {
                out.append(DiffLine(id: idx, kind: .meta, oldNo: "", newNo: "", text: line))
            } else {
                out.append(DiffLine(id: idx, kind: .ctx, oldNo: "\(oldN)", newNo: "\(newN)", text: line))
                oldN += 1
                newN += 1
            }
        }
        return out
    }
}

struct DiffView: View {
    let patch: String

    var body: some View {
        let rows = DiffParser.parse(patch)
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if rows.isEmpty {
                    Text(L10n.t("该文件没有文本差异（可能是二进制文件或仅权限变更）"))
                        .font(Font.dshScaled(size: 12.5))
                        .foregroundStyle(Palette.muted)
                        .padding(12)
                }
                ForEach(rows) { row in
                    rowView(row)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.codeBg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 1))
    }

    private func bgColor(_ k: DiffLine.Kind) -> Color {
        switch k {
        case .add: return Palette.green.opacity(0.13)
        case .del: return Palette.red.opacity(0.13)
        case .hunk: return Palette.accent.opacity(0.16)
        default: return Color.clear
        }
    }

    private func fgColor(_ k: DiffLine.Kind) -> Color {
        switch k {
        case .add: return Color(hex: 0x7EE89B)
        case .del: return Color(hex: 0xFF8A80)
        case .hunk: return Palette.accentInk
        case .meta: return Palette.faint
        default: return Palette.text
        }
    }

    private func sign(_ k: DiffLine.Kind) -> String {
        switch k {
        case .add: return "+"
        case .del: return "−"
        case .ctx: return " "
        default: return ""
        }
    }

    private func rowView(_ row: DiffLine) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(row.oldNo)
                .font(Typo.mono(10.5))
                .foregroundStyle(Palette.faint)
                .frame(width: 34, alignment: .trailing)
                .padding(.trailing, 4)
            Text(row.newNo)
                .font(Typo.mono(10.5))
                .foregroundStyle(Palette.faint)
                .frame(width: 34, alignment: .trailing)
                .padding(.trailing, 6)
            Text(sign(row.kind))
                .font(Typo.mono(11))
                .foregroundStyle(fgColor(row.kind).opacity(0.85))
                .frame(width: 12, alignment: .center)
            Text(row.text.isEmpty ? " " : row.text)
                .font(Typo.mono(11.5))
                .foregroundStyle(fgColor(row.kind))
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.trailing, 14)
        }
        .padding(.vertical, 2)
        .background(bgColor(row.kind))
    }
}

struct DiffDetailView: View {
    @EnvironmentObject var app: AppState
    let path: String

    @State private var diff: FileDiff?
    @State private var loading = true
    @State private var error: String?
    @State private var copied = false
    @State private var showShare = false
    @State private var shareURL: URL?

    private var fileName: String { PathUtil.baseName(path) }

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                if loading && diff == nil {
                    ViewerLoading(text: L10n.t("正在读取差异…"))
                } else if let err = error, diff == nil {
                    ViewerError(text: err) { Task { await load() } }
                } else if let d = diff {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            headCard(d)
                            DiffView(patch: d.patch)
                            if d.truncated == true {
                                HStack(spacing: 5) {
                                    Image(systemName: "exclamationmark.triangle.fill").font(Font.dshScaled(size: 10))
                                    Text(L10n.t("补丁过长 · 仅显示前一部分，可复制后到电脑上查看完整差异")).font(Font.dshScaled(size: 11.5))
                                }
                                .foregroundStyle(Palette.amber)
                            }
                            HStack(spacing: 8) {
                                GhostButton(title: copied ? L10n.t("已复制补丁") : L10n.t("复制补丁"), icon: copied ? "checkmark" : "doc.on.doc", tone: .accent) {
                                    app.copyToPasteboard(d.patch, label: L10n.t("已复制补丁"))
                                    copied = true
                                }
                                GhostButton(title: L10n.t("分享补丁"), icon: "square.and.arrow.up") {
                                    share(patch: d.patch)
                                }
                                Spacer()
                            }
                            .padding(.top, 2)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .padding(.bottom, 30)
                    }
                } else {
                    ViewerLoading(text: L10n.t("正在读取差异…"))
                }
            }
        }
        .navigationTitle(L10n.f("差异 · %@", "\(fileName)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.bg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(Palette.isDark ? .dark : .light, for: .navigationBar)
        .tint(Palette.accentInk)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    app.copyToPasteboard(dirOf(path), label: L10n.t("已复制文件路径"))
                } label: {
                    Image(systemName: "link").font(Font.dshScaled(size: 13, weight: .semibold))
                }
                .accessibilityLabel(L10n.t("复制文件路径"))
            }
        }
        .task { await load() }
        .sheet(isPresented: $showShare) {
            if let u = shareURL { ActivityView(items: [u]) }
        }
    }

    private func dirOf(_ p: String) -> String {
        let dir = (p as NSString).deletingLastPathComponent
        return dir.isEmpty ? p : dir
    }

    private func headCard(_ d: FileDiff) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text(statusLetter(d.status ?? "modified"))
                    .font(Typo.monoBold(11))
                    .foregroundStyle(statusTone(d.status ?? "modified").color)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(statusTone(d.status ?? "modified").bg))
                Text(path)
                    .font(Typo.mono(11.5))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            HStack(spacing: 8) {
                if let a = d.additions, a > 0 {
                    Text(L10n.f("+%@ 新增", "\(a)")).font(Typo.monoBold(11)).foregroundStyle(Palette.green)
                }
                if let r = d.deletions, r > 0 {
                    Text(L10n.f("−%@ 删除", "\(r)")).font(Typo.monoBold(11)).foregroundStyle(Palette.red)
                }
                Spacer()
                Pill(text: d.git == true ? "Git" : L10n.t("文件对比"), tone: d.git == true ? .accent : .neutral)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line, lineWidth: 1))
    }

    private func statusLetter(_ s: String) -> String {
        switch s {
        case "added": return "A"
        case "deleted": return "D"
        case "renamed": return "R"
        default: return "M"
        }
    }

    private func statusTone(_ s: String) -> Tone {
        switch s {
        case "added": return .green
        case "deleted": return .red
        case "renamed": return .purple
        default: return .amber
        }
    }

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
            diff = try await app.api.diffFile(sid, path: path)
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            self.error = app.errorText(error, action: L10n.t("读取差异"))
        }
    }

    private func share(patch: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-share", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(fileName).patch")
            try patch.write(to: url, atomically: true, encoding: .utf8)
            shareURL = url
            showShare = true
        } catch {
            app.toast(L10n.t("生成补丁文件失败"), tone: .red)
        }
    }
}
