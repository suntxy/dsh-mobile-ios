import Foundation

/// One file changed during a top-level turn, as recorded by dsh's `workspace/changes` plugin.
struct WorkspaceChangedFile: Codable, Identifiable, Equatable {
    var path: String
    var display: String?
    var added: Int?
    var deleted: Int?
    var binary: Bool?
    var oversized: Bool?

    var id: String { path }
    var label: String {
        if let d = display, !d.isEmpty { return d }
        return path
    }
    var additions: Int { added ?? 0 }
    var deletions: Int { deleted ?? 0 }
    var isBinary: Bool { binary == true }
    var isOversized: Bool { oversized == true }
}

/// Summary announced by one `workspace/changes` event (addressable by its `seq` on the host).
struct WorkspaceChangesSummary: Codable, Identifiable, Equatable {
    var seq: Int
    var turn: Int
    var cwd: String?
    var files: [WorkspaceChangedFile]
    var total: Int?
    var added: Int?
    var deleted: Int?

    var id: Int { seq }
    var fileCount: Int { total ?? files.count }
    var additions: Int { added ?? files.reduce(0) { $0 + ($1.added ?? 0) } }
    var deletions: Int { deleted ?? files.reduce(0) { $0 + ($1.deleted ?? 0) } }
    /// Files omitted because of the host's `maxFiles` cap.
    var omittedCount: Int { max(0, fileCount - files.count) }
}

struct WorkspaceChangesResponse: Codable, Equatable {
    var changes: [WorkspaceChangesSummary]?
}

struct WorkspaceDiffHunk: Codable, Equatable {
    var oldStart: Int
    var oldLines: Int
    var newStart: Int
    var newLines: Int
    var lines: [String]
}

/// A turn-start vs turn-end comparison for one changed file. Text diffs carry hunks;
/// binary / oversized variants only fill `kind`.
struct WorkspaceFileDiff: Codable, Equatable {
    var kind: String
    var path: String
    var display: String?
    var before: Bool?
    var after: Bool?
    var hunks: [WorkspaceDiffHunk]?
    var coarse: Bool?

    /// Render the hunks in the unified format `DiffParser` / `DiffView` already understand.
    var unifiedPatch: String {
        (hunks ?? []).map { h in
            var chunk = "@@ -\(h.oldStart),\(h.oldLines) +\(h.newStart),\(h.newLines) @@"
            if !h.lines.isEmpty { chunk += "\n" + h.lines.joined(separator: "\n") }
            return chunk
        }.joined(separator: "\n")
    }
}
