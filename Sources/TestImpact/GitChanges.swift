// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

public struct FileChange: Codable, Sendable {
    public var path: String
    public var oldRegions: [SourceRegion]
    public var newRegions: [SourceRegion]
    public var previousPath: String?
    public var isPureMove: Bool = false
    public var requiresFallback: Bool

    enum AbsentRevision: String, Codable, Sendable { case base, head }
    var absentRevision: AbsentRevision?

    var paths: [String] { [path] + (previousPath.map { [$0] } ?? []) }

    static func isSwiftImplementation(_ path: String, confirmed: Set<String> = []) -> Bool {
        path.hasSuffix(".swift") && (!SwiftPackageManifest.matches(path) || confirmed.contains(path))
    }

    /// Compiler ownership must agree in every revision where the path exists.
    /// Missing graph data and an insertion-only hunk are not proof of file creation.
    static func confirmedImplementations(base: Set<String>, head: Set<String>, changes: [Self]) -> Set<String> {
        var confirmed = base.intersection(head)
        for change in changes where change.previousPath == nil {
            switch change.absentRevision {
            case .base where head.contains(change.path), .head where base.contains(change.path):
                confirmed.insert(change.path)
            default: break
            }
        }
        return confirmed
    }

    public init(path: String, oldRegions: [SourceRegion] = [], newRegions: [SourceRegion] = [], requiresFallback: Bool = false) {
        self.path = path
        self.oldRegions = oldRegions
        self.newRegions = newRegions
        self.requiresFallback = requiresFallback
    }
}

public enum GitChanges {
    // Selection must see gitlinks even when local config or .gitmodules hides them from ordinary diffs.
    static let comparisonDiff = ["--literal-pathspecs", "diff", "--no-ext-diff", "--no-textconv", "--ignore-submodules=none", "--submodule=short"]

    public static func repositoryRoot(at package: URL) throws -> URL {
        let path = try CommandRunner.run("git", ["rev-parse", "--show-toplevel"], at: package).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    }

    public static func revision(_ ref: String, at root: URL) throws -> String {
        try CommandRunner.run("git", ["rev-parse", "--verify", "--end-of-options", ref + "^{commit}"], at: root).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Diff base against the current worktree, including staged and untracked files.
    public static func read(base: String, at root: URL) throws -> [FileChange] {
        let tracked = try CommandRunner.run("git", comparisonDiff + ["--no-renames", "--name-only", "-z", base, "--"], at: root).stdout
        let untracked = try CommandRunner.run("git", ["ls-files", "--others", "--exclude-standard", "-z"], at: root).stdout
        let newPaths = Set(untracked.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
            .filter { !$0.split(separator: "/").contains(".build") })
        let paths = Set(tracked.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }).union(newPaths)
        return try paths.sorted().map { path in
            if newPaths.contains(path) {
                let url = root.appendingPathComponent(path)
                guard path.hasSuffix(".swift"), let text = try? String(contentsOf: url, encoding: .utf8) else {
                    return FileChange(path: path, requiresFallback: true)
                }
                let lines = max(1, text.split(separator: "\n", omittingEmptySubsequences: false).count - (text.hasSuffix("\n") ? 1 : 0))
                var change = FileChange(path: path, newRegions: [SourceRegion(path: path, startLine: 1, endLine: lines)])
                if SwiftPackageManifest.matches(path) {
                    let entry = try CommandRunner.run("git", ["--literal-pathspecs", "ls-tree", "-z", base, "--", path], at: root)
                    if entry.stdout.isEmpty { change.absentRevision = .base }
                    else { change.requiresFallback = true } // A staged deletion can leave an untracked replacement.
                }
                return change
            }
            let diff = try CommandRunner.run("git", comparisonDiff + ["--no-renames", "--unified=0", base, "--", path], at: root).text
            return parseHunks(diff, path: path)
        }
    }

    public static func parseHunks(_ diff: String, path: String) -> FileChange {
        var change = FileChange(path: path)
        for line in diff.split(separator: "\n") {
            if line.hasPrefix("new file mode ") { change.absentRevision = .base }
            if line.hasPrefix("deleted file mode ") { change.absentRevision = .head }
            guard let match = Pattern.groups(#"^@@ -([0-9]+)(?:,([0-9]+))? \+([0-9]+)(?:,([0-9]+))? @@"#, in: String(line)) else { continue }
            let oldStart = Int(match[0])!
            let oldCount = Int(match[1]) ?? 1
            let newStart = Int(match[2])!
            let newCount = Int(match[3]) ?? 1
            if oldCount > 0 {
                change.oldRegions.append(SourceRegion(path: path, startLine: oldStart, endLine: oldStart + oldCount - 1))
            }
            if newCount > 0 {
                change.newRegions.append(SourceRegion(path: path, startLine: newStart, endLine: newStart + newCount - 1))
            }
        }
        change.requiresFallback = change.oldRegions.isEmpty && change.newRegions.isEmpty
        return change
    }

    static func export(base: String, from root: URL, into destination: URL, paths: [String] = [], config: URL? = nil) throws {
        // An archive leaves the user's checkout and Git worktree registry untouched.
        let args = (config.map { ["-c", "include.path=" + $0.path] } ?? []) +
            ["--literal-pathspecs", "archive", "--format=tar", base, "--"]
        let archive: Data
        if paths.isEmpty {
            archive = try CommandRunner.run("git", args, at: root).stdout
        } else {
            // The paths come from the Git tree. Preserve their bytes through both
            // Foundation process launch and Git for macOS argument precomposition.
            let input = Data((paths.joined(separator: "\0") + "\0").utf8)
            archive = try CommandRunner.run("xargs", ["-0", "-s", "65536", "-n", String(paths.count),
                "git", "-c", "core.precomposeunicode=false"] + args, at: root, input: input).stdout
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        _ = try CommandRunner.run("tar", ["-xf", "-", "-C", destination.path], at: root, input: archive)
    }

    /// Keep each archive within Git's argument limit and give it its own directory
    /// so a previously extracted path cannot establish presence in a later batch.
    static func withExportedPaths(_ paths: Set<String>, revision: String, root: URL, config: URL? = nil,
                                  _ inspect: ([String], URL) throws -> Void) throws {
        var batch: [String] = [], bytes = 0
        func inspectBatch() throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            try export(base: revision, from: root, into: directory, paths: batch, config: config)
            try inspect(batch, directory)
        }
        for path in paths.sorted() {
            if bytes + path.utf8.count > 32_768 && !batch.isEmpty {
                try inspectBatch()
                batch.removeAll()
                bytes = 0
            }
            batch.append(path)
            bytes += path.utf8.count + 1
        }
        if !batch.isEmpty { try inspectBatch() }
    }
}
