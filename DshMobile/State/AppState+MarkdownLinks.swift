import Foundation

extension AppState {
    /// Tokens dsh marks as clickable inline-code file mentions: files produced/delivered in
    /// this session's loaded turns. Maps exact paths, display aliases and basenames to the
    /// canonical path (dsh maps a uniquely matching basename to its produced file; ambiguous
    /// basenames stay inert instead of guessing).
    var markdownFileAliases: [String: String] {
        var out: [String: String] = [:]
        var ambiguous = Set<String>()
        func map(_ token: String, to path: String) {
            guard !token.isEmpty else { return }
            if let existing = out[token], existing != path {
                ambiguous.insert(token)
                out.removeValue(forKey: token)
            } else if !ambiguous.contains(token) {
                out[token] = path
            }
        }
        func add(_ path: String?, alias: String? = nil) {
            guard let path, !path.isEmpty else { return }
            map(path, to: path)
            map(PathUtil.baseName(path), to: path)
            if let alias, !alias.isEmpty {
                map(alias, to: path)
                map(PathUtil.baseName(alias), to: path)
            }
        }
        for summary in workspaceChanges.values {
            for f in summary.files { add(f.path, alias: f.display) }
        }
        for item in timeline {
            switch item {
            case .files(_, let chips):
                for chip in chips { add(chip.path, alias: chip.title) }
            case .turnChanges(_, _, let summary):
                for f in summary.files { add(f.path, alias: f.display) }
            default:
                break
            }
        }
        return out
    }

    /// Route a local Markdown link / image / inline-code file mention into the in-app
    /// FileViewer (text, Markdown, image, PDF, CSV, video/audio, binary and limits are all
    /// handled there). Paths are passed through unchanged so relative links resolve against
    /// the session cwd and absolute links inside the workspace fence resolve as authored.
    func openMarkdownFile(_ link: MarkdownLocalLink) {
        guard sessionId != nil else {
            toast(L10n.t("会话已关闭"), tone: .amber)
            return
        }
        // Images in a conversation open straight into the Photos-style full-screen viewer.
        // Routing them through FileViewer would show the file area first and then a second
        // full-screen transition.
        if PhotoPreviewPolicy.canPreview(link.path) {
            openPhotoPreview(path: link.path)
            return
        }
        openRoute(.file(link.path))
    }
}
