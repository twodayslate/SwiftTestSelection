// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Git stores a symlink's destination as a blob. Its bytes are not Swift source.
struct GitSourceTree {
    private(set) var paths = Set<String>()
    private(set) var nonRegularPaths = Set<String>()
    private(set) var regularBlobs: [String: String] = [:]
    private(set) var regularSwiftBlobs: [String: String] = [:]

    static func read(revision: String, root: URL) throws -> Self? {
        let listing = try CommandRunner.run("git", ["ls-tree", "-r", "-z", revision, "--"], at: root, allowFailure: true)
        return listing.status == 0 ? Self(listing.stdout) : nil
    }

    private init?(_ listing: Data) {
        for record in listing.split(separator: 0) {
            guard let tab = record.firstIndex(of: 9),
                  let path = String(data: record.suffix(from: tab + 1), encoding: .utf8) else {
                return nil
            }
            let entry = record.prefix(upTo: tab)
            guard paths.insert(path).inserted else { return nil }
            if entry.starts(with: "100644 blob ".utf8) || entry.starts(with: "100755 blob ".utf8) {
                if let separator = entry.lastIndex(of: 32) {
                    let blob = String(decoding: entry.suffix(from: separator + 1), as: UTF8.self)
                    regularBlobs[path] = blob
                    if path.hasSuffix(".swift") { regularSwiftBlobs[path] = blob }
                }
            } else {
                nonRegularPaths.insert(path)
            }
        }
    }
}

struct GitArchiveInputs {
    var omitted = Set<String>()
    var transformed = Set<String>()
    // Substitution and external filters can change exported bytes across commits
    // even if the blob and its attributes are identical.
    var revisionDependent = Set<String>()

    func verifies(_ path: String) -> Bool { !omitted.contains(path) && !transformed.contains(path) }
}

/// Owned by one synchronous selection invocation. Only immutable Git evidence
/// and native syntax are shared; scope policy and diagnostics are never cached.
/// The repository and resolved commit bind every entry. Parser identity is the
/// running executable: this cache is neither serialized nor reused across runs.
final class XcodeBaseSourceCache {
    struct Counts: Equatable {
        var blobReads = 0
        var blobHits = 0
        var treeReads = 0
        var treeHits = 0
        var parses = 0
        var parseHits = 0
        var headSyntaxReuse = 0

        var detail: String {
            "blobReads=\(blobReads), blobHits=\(blobHits), treeReads=\(treeReads), treeHits=\(treeHits), parses=\(parses), parseHits=\(parseHits), headSyntaxReuse=\(headSyntaxReuse)"
        }
    }
    private struct SyntaxKey: Hashable {
        let path: String
        let module: String
    }
    private enum Evidence<Value> {
        case available(Value)
        case unavailable
        var value: Value? { if case .available(let value) = self { value } else { nil } }
    }
    private let root: URL
    private let requestedRevision: String
    private let revision: String?
    private var blobs: [String: Evidence<Data>] = [:]
    private var tree: Evidence<GitSourceTree>?
    private var syntax: [SyntaxKey: SwiftSourceSnapshot] = [:]
    private var archiveInputs: GitArchiveInputs?
    private var ownershipComparisons: [String: (CapturedGitExport?, HeadOnlyRuntimeSourceEvidence)] = [:]
    private var macroDeclarations: Evidence<Set<String>>?
    private var runtimeComparisons: [String: HeadOnlyRuntimeSourceEvidence] = [:]
    private(set) var counts = Counts()
    var resolvedRevision: String? { revision }
    func recordHeadSyntaxReuse() { counts.headSyntaxReuse += 1 }

    /// Any historical source can re-export a binary macro or declare a macro
    /// missing from the head inventory. Search the pinned commit independently
    /// of the requested paths. An unknown owner widens the candidate set.
    func historicalMacroNames() throws -> Set<String>? {
        if let macroDeclarations { return macroDeclarations.value }
        guard let revision else { return nil }
        let matches = try CommandRunner.run("git", ["grep", "--no-textconv", "--text", "-l", "-z",
            "-e", "_exported", "-e", "macro", revision, "--", "*.swift"], at: root, allowFailure: true)
        guard matches.status == 0 || matches.status == 1 else { macroDeclarations = .unavailable; return nil }
        var names = Set<String>()
        for record in matches.stdout.split(separator: 0) {
            let prefix = revision + ":"
            guard let entry = String(data: record, encoding: .utf8), entry.hasPrefix(prefix),
                  let data = try content(path: String(entry.dropFirst(prefix.count))),
                  let source = String(data: data, encoding: .utf8),
                  let declared = AttachedMacroInputs.historicalDeclarations(source) else {
                macroDeclarations = .unavailable
                return nil
            }
            names.formUnion(declared)
        }
        macroDeclarations = .available(names)
        return names
    }

    func runtimeEvidence(headRevision: String) throws -> HeadOnlyRuntimeSourceEvidence {
        if let result = runtimeComparisons[headRevision] { return result }
        let result = try HeadOnlyRuntimeSourceEvidence.read(head: headRevision, root: root, cache: self)
        runtimeComparisons[headRevision] = result
        return result
    }

    func ownershipEvidence(headRevision: String, capturedExport: CapturedGitExport?) throws -> HeadOnlyRuntimeSourceEvidence {
        if let (receipt, result) = ownershipComparisons[headRevision], receipt == capturedExport { return result }
        var result = try runtimeEvidence(headRevision: headRevision)
        if let pair = capturedExport?.comparison {
            if let inputs = pair.buildInputs, pair.baseRevision == result.baseRevision {
                result.unverifiedArchiveSources = Set(pair.unverifiedSources)
                result.archiveBuildInputs = Set(inputs)
            } else if pair.buildInputs == nil {
                result.archiveFailure = "The original Git export could not be verified. Recapture the head to check ownership."
            } else {
                result.archiveFailure = "The original export comparison used a different base. Recapture with the requested base."
            }
        } else if let capturedExport {
            do { try applyLegacyArchiveEvidence(capturedExport, headRevision: headRevision, to: &result) }
            catch { result.archiveFailure = "Cannot verify the historical Git export: " + String(describing: error) }
        } else {
            result.archiveFailure = "Missing the original source export for the captured head. Retain the original build bundle or recapture the head."
        }
        ownershipComparisons[headRevision] = (capturedExport, result)
        return result
    }

    private func applyLegacyArchiveEvidence(_ capturedExport: CapturedGitExport, headRevision: String,
                                            to result: inout HeadOnlyRuntimeSourceEvidence) throws {
        let base = try exportedInputs()
        let headCache = try XcodeBaseSourceCache(root: root, base: headRevision)
        let head = try headCache.exportedInputs()
        let transformed = base.transformed.union(head.transformed)
        result.unverifiedArchiveSources = base.omitted.union(head.omitted).union(transformed).filter { $0.hasSuffix(".swift") }
        result.archiveBuildInputs = result.baseRevision == result.headRevision ? [] :
            base.revisionDependent.union(head.revisionDependent).union(base.omitted.symmetricDifference(head.omitted))
        let omitted = Set(capturedExport.omitted)
        result.unverifiedArchiveSources.formUnion(omitted.filter { $0.hasSuffix(".swift") })
        result.unverifiedArchiveSources.formUnion(capturedExport.modified.filter { $0.hasSuffix(".swift") })
        if result.baseRevision != result.headRevision {
            result.archiveBuildInputs?.formUnion(capturedExport.revisionDependent ?? [])
        }
        result.archiveBuildInputs?.formUnion(capturedExport.modified)
        if let headTree = try headCache.sourceTree() {
            result.archiveBuildInputs?.formUnion(omitted.symmetricDifference(head.omitted.intersection(headTree.regularBlobs.keys)))
        }
        // Old receipts did not record attributes of the requested base. A clone can hide an
        // export-subst rule whose only marker disappeared before the head was captured.
        if result.baseRevision != result.headRevision, let tree = try sourceTree() {
            let markers = try archiveMarkerPaths("$Format:", candidates: Set(tree.regularBlobs.keys), revision: result.baseRevision)
            result.archiveBuildInputs?.formUnion(markers)
        }
    }

    init(root: URL, base: String) throws {
        self.root = root.standardizedFileURL
        requestedRevision = base
        // Pin symbolic references once, including a failed resolution. Later
        // ref movement must not mix revisions inside one evidence set.
        let resolved = try CommandRunner.run("git", ["rev-parse", "--verify", "--end-of-options", base + "^{commit}"], at: root, allowFailure: true)
        revision = resolved.status == 0 ? resolved.text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    func validate(root: URL, base: String) throws {
        guard root.standardizedFileURL == self.root, base == requestedRevision else {
            throw ImpactError("Base source cache belongs to a different repository or comparison")
        }
    }

    func sourceTree() throws -> GitSourceTree? {
        if let tree { counts.treeHits += 1; return tree.value }
        guard let revision else { tree = .unavailable; return nil }
        counts.treeReads += 1
        guard let snapshot = try GitSourceTree.read(revision: revision, root: root) else {
            tree = .unavailable
            return nil
        }
        tree = .available(snapshot)
        return snapshot
    }

    func paths() throws -> Set<String>? { try sourceTree()?.paths }

    /// A raw historical blob cannot establish declarations in a source that Git
    /// rewrites or omits on export. Query attributes against the pinned tree,
    /// even when the working checkout has different attributes.
    func exportedInputs() throws -> GitArchiveInputs {
        if let archiveInputs { return archiveInputs }
        guard let revision, let tree = try sourceTree() else { throw ImpactError("Missing historical Git source inventory") }
        // Git evaluates export-ignore on each directory while descending the tree.
        // check-attr on a leaf alone does not report an ignored ancestor.
        var entries = tree.paths
        for path in tree.paths {
            var entry = path[...]
            while let slash = entry.lastIndex(of: "/") {
                entry = entry[..<slash]
                if !entries.insert(String(entry)).inserted { break }
            }
        }
        let paths = entries.sorted()
        guard !paths.isEmpty else { return GitArchiveInputs() }
        // The trailing slash selects directory-only patterns, just as git archive does.
        let queries = paths.map { tree.paths.contains($0) ? $0 : $0 + "/" }
        let input = Data((queries.joined(separator: "\0") + "\0").utf8)
        let flags = ["--all", "-z", "--stdin"]
        var result = try CommandRunner.run("git", ["check-attr", "--source=" + revision] + flags,
                                           at: root, input: input, allowFailure: true)
        if result.status != 0 {
            // Older Git releases support reading attributes from a separate index.
            let index = FileManager.default.temporaryDirectory.appendingPathComponent("swift-test-impact-index-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: index) }
            let git = ["GIT_INDEX_FILE=" + index.path, "git"]
            _ = try CommandRunner.run("env", git + ["read-tree", revision], at: root)
            result = try CommandRunner.run("env", git + ["check-attr", "--cached"] + flags, at: root, input: input)
        }
        var inputs = GitArchiveInputs()
        guard !result.stdout.isEmpty else { archiveInputs = inputs; return inputs }
        let fields = result.stdout.dropLast().split(separator: 0, omittingEmptySubsequences: false)
        guard result.stdout.last == 0, fields.count.isMultiple(of: 3) else {
            throw ImpactError("Incomplete historical Git attributes")
        }
        var markerCandidates: [String: Set<String>] = [:]
        var ambiguousFilters = Set<String>()
        for offset in stride(from: 0, to: fields.count, by: 3) {
            let value = String(decoding: fields[offset + 2], as: UTF8.self)
            let query = String(decoding: fields[offset], as: UTF8.self)
            let path = query.hasSuffix("/") ? String(query.dropLast()) : query
            let attribute = String(decoding: fields[offset + 1], as: UTF8.self)
            if value == "unset" || value == "unspecified" {
                // check-attr also prints these strings for identically named filter drivers.
                if attribute == "filter", tree.regularBlobs[path] != nil { ambiguousFilters.insert(path) }
                continue
            }
            if attribute == "export-ignore" {
                if value == "set" { inputs.omitted.insert(path) }
                continue
            }
            guard tree.paths.contains(path), !tree.nonRegularPaths.contains(path) else { continue }
            if attribute == "export-subst" || attribute == "ident" {
                if value == "set" {
                    markerCandidates[attribute == "export-subst" ? "$Format:" : "$Id", default: []].insert(path)
                }
            } else if attribute == "filter" || attribute == "working-tree-encoding" {
                inputs.transformed.insert(path)
                if attribute == "filter" { inputs.revisionDependent.insert(path) }
            }
        }
        if !ambiguousFilters.isEmpty {
            let drivers = try CommandRunner.run("git", ["config", "--get-regexp", #"^filter\.(unset|unspecified)\.(smudge|process)$"#],
                                                at: root, allowFailure: true)
            if drivers.status != 1 {
                inputs.transformed.formUnion(ambiguousFilters)
                inputs.revisionDependent.formUnion(ambiguousFilters)
            }
        }
        for path in paths {
            if let slash = path.lastIndex(of: "/"), inputs.omitted.contains(String(path[..<slash])) {
                inputs.omitted.insert(path)
            }
        }
        inputs.omitted.formIntersection(tree.paths)
        for (marker, candidates) in markerCandidates {
            let matches = try archiveMarkerPaths(marker, candidates: candidates.subtracting(inputs.omitted), revision: revision)
            inputs.transformed.formUnion(matches)
            if marker == "$Format:" { inputs.revisionDependent.formUnion(matches) }
        }
        inputs.transformed.subtract(inputs.omitted)
        inputs.revisionDependent.subtract(inputs.omitted)
        archiveInputs = inputs
        return inputs
    }

    /// Git searches blobs directly, so a repository-wide attribute does not
    /// load every matching binary or resource into the Swift source cache.
    private func archiveMarkerPaths(_ marker: String, candidates: Set<String>, revision: String) throws -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        // Limit the argument list; intersect the full-tree result for large queries.
        let paths = candidates.reduce(0, { $0 + $1.utf8.count + 1 }) < 32_768 ? candidates.sorted() : []
        let result = try CommandRunner.run("git", ["--literal-pathspecs", "grep", "--no-textconv", "--text", "-F", "-l", "-z",
                                                   "-e", marker, revision, "--"] + paths, at: root, allowFailure: true)
        guard result.status == 0 || result.status == 1 else { return candidates }
        let prefix = Data((revision + ":").utf8)
        var matches = Set<String>()
        for record in result.stdout.split(separator: 0) {
            guard record.starts(with: prefix), let path = String(data: record.dropFirst(prefix.count), encoding: .utf8) else {
                return candidates
            }
            if candidates.contains(path) { matches.insert(path) }
        }
        return matches
    }

    func regularSnapshot(path: String, module: String) throws -> SwiftSourceSnapshot? {
        guard try sourceTree()?.regularSwiftBlobs[path] != nil else { return nil }
        return try snapshot(path: path, module: module)
    }

    func content(path: String) throws -> Data? {
        if let blob = blobs[path] { counts.blobHits += 1; return blob.value }
        guard let revision else { blobs[path] = .unavailable; return nil }
        counts.blobReads += 1
        let output = try CommandRunner.run("git", ["show", revision + ":" + path], at: root, allowFailure: true)
        let blob: Evidence<Data> = output.status == 0 ? .available(output.stdout) : .unavailable
        blobs[path] = blob
        return blob.value
    }

    func snapshot(path: String, module: String) throws -> SwiftSourceSnapshot? {
        let key = SyntaxKey(path: path, module: module)
        if let snapshot = syntax[key] { counts.parseHits += 1; return snapshot }
        guard let data = try content(path: path), let text = String(data: data, encoding: .utf8) else { return nil }
        counts.parses += 1
        let snapshot = SwiftSourceSnapshot.parse(text, path: path, module: module)
        syntax[key] = snapshot
        return snapshot
    }
}
