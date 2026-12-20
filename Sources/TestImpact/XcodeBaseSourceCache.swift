// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Git stores a symlink's destination as a blob. Its bytes are not Swift source.
struct GitSourceTree {
    private(set) var paths = Set<String>()
    private(set) var directories = Set<String>()
    private(set) var nonRegularPaths = Set<String>()
    private(set) var symlinks = Set<String>()
    var gitlinks: Set<String> { nonRegularPaths.subtracting(symlinks) }
    private(set) var regularBlobs: [String: String] = [:]
    private(set) var regularSwiftBlobs: [String: String] = [:]

    /// Keep the original path bytes and entry mode as well as the blob ID.
    private(set) var attributeFiles: [Data: Data] = [:]

    static func parent(of path: String) -> String? {
        // Git separates components by byte. A leading combining mark can make
        // the slash part of a longer Swift Character.
        let bytes = path.utf8
        return bytes.lastIndex(of: 47).map { String(decoding: bytes[..<$0], as: UTF8.self) }
    }

    static func isAttributeFile(_ path: String) -> Bool {
        let suffix = "/.gitattributes".utf8
        return path == ".gitattributes" || path.utf8.suffix(suffix.count).elementsEqual(suffix)
    }

    static func hasChangedAttributes(above path: String, in attributes: Set<String>) -> Bool {
        if attributes.isEmpty { return false }
        if attributes.contains(".gitattributes") { return true }
        var parent = parent(of: path)
        while let directory = parent {
            if attributes.contains(directory + "/.gitattributes") { return true }
            parent = Self.parent(of: directory)
        }
        return false
    }

    static func ancestorDirectories(of paths: Set<String>) -> Set<String> {
        var directories = Set<String>()
        for path in paths {
            var parent = parent(of: path)
            while let directory = parent, directories.insert(directory).inserted {
                parent = Self.parent(of: directory)
            }
        }
        return directories
    }

    /// Swift considers canonically equivalent strings equal. Git's attribute
    /// patterns and tree entries distinguish their original UTF-8 spellings.
    func respelledDirectories(comparedWith other: Self) -> Set<String> {
        directories.filter { path in
            guard let index = other.directories.firstIndex(of: path) else { return false }
            return !path.utf8.elementsEqual(other.directories[index].utf8)
        }
    }

    static func read(revision: String, root: URL) throws -> Self? {
        let listing = try CommandRunner.run("git", ["ls-tree", "-r", "-t", "-z", revision, "--"], at: root, allowFailure: true)
        return listing.status == 0 ? Self(listing.stdout) : nil
    }

    private init?(_ listing: Data) {
        for record in listing.split(separator: 0) {
            guard let tab = record.firstIndex(of: 9),
                  let path = String(data: record.suffix(from: tab + 1), encoding: .utf8) else {
                return nil
            }
            let entry = record.prefix(upTo: tab)
            if entry.starts(with: "040000 tree ".utf8) {
                guard !paths.contains(path), directories.insert(path).inserted else { return nil }
                continue
            }
            guard !directories.contains(path), paths.insert(path).inserted else { return nil }
            if Self.isAttributeFile(path) {
                attributeFiles[Data(record.suffix(from: tab + 1))] = Data(entry)
            }
            if entry.starts(with: "100644 blob ".utf8) || entry.starts(with: "100755 blob ".utf8) {
                if let separator = entry.lastIndex(of: 32) {
                    let blob = String(decoding: entry.suffix(from: separator + 1), as: UTF8.self)
                    regularBlobs[path] = blob
                    if path.hasSuffix(".swift") { regularSwiftBlobs[path] = blob }
                }
            } else {
                nonRegularPaths.insert(path)
                if entry.starts(with: "120000 blob ".utf8) { symlinks.insert(path) }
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
    private var reviewExport: (revision: String, original: CapturedGitExport, checked: CapturedGitExport)?

    // A single cache belongs to one resolved base and is shared with scoped reports.
    func reviewReceipt(for revision: String, original: CapturedGitExport) throws -> CapturedGitExport {
        guard let base = resolvedRevision, base != original.comparison?.baseRevision else { return original }
        if let entry = reviewExport, entry.revision == revision, entry.original == original { return entry.checked }
        guard original.modified.isEmpty, original.omitted.isEmpty, original.revisionDependent == [] else {
            throw ImpactError("Cannot project an incomplete or transformed Git export onto a different base")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try GitChanges.export(base: revision, from: root, into: directory)
        let checked = try CapturedGitExport.capture(root: root, revision: revision, baseRevision: base, source: directory)
        guard checked.modified.isEmpty, checked.omitted.isEmpty, checked.revisionDependent == [] else {
            throw ImpactError("The replayed head export differs from the captured Git files")
        }
        reviewExport = (revision, original, checked)
        return checked
    }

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
        if let capturedExport, let pair = capturedExport.comparison {
            if !(3...CapturedGitExport.Comparison.currentVersion).contains(pair.version ?? 0) {
                result.archiveFailure = "Recapture with the requested base to verify the original Git export paths."
            } else if let inputs = pair.buildInputs, pair.baseRevision == result.baseRevision {
                result.unverifiedArchiveSources = Set(pair.unverifiedSources)
                let buildInputs = Set(inputs)
                result.omittedTreeChanges = capturedExport.omittedChanges(in: result, comparison: pair, buildInputs: buildInputs)
                result.archiveBuildInputs = buildInputs.subtracting(result.omittedTreeChanges)
                if pair.version == 3, let changes = result.membershipChanges {
                    result.archiveBuildInputs?.subtract(changes.gitlinksWithStableVisibility)
                    result.archiveBuildInputs?.formUnion(changes.legacyGitlinkInputs.subtracting(result.omittedTreeChanges))
                }
                if pair.version == 3 || pair.version == 4 {
                    guard let base = try sourceTree(), let head = try GitSourceTree.read(revision: headRevision, root: root) else {
                        throw ImpactError("Missing Git directory inventory for the historical export")
                    }
                    result.archiveBuildInputs?.formUnion(capturedExport.legacyDirectoryInputs(base: base, head: head,
                        comparison: pair, changedPaths: result.changedPaths))
                }
            } else if pair.buildInputs == nil {
                result.archiveFailure = "The original Git export could not be verified. Recapture the head to check ownership."
            } else {
                result.archiveFailure = "The original export comparison used a different base. Recapture with the requested base."
            }
        } else {
            result.archiveFailure = HeadOnlyRuntimeSourceEvidence.missingExportComparison
        }
        ownershipComparisons[headRevision] = (capturedExport, result)
        return result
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
    func exportedInputs(knownPresent: Set<String> = [], capturedOmissions: Set<String>? = nil) throws -> GitArchiveInputs {
        guard let revision, let tree = try sourceTree() else { throw ImpactError("Missing historical Git source inventory") }
        // Git evaluates export-ignore on each directory while descending the tree.
        // check-attr on a leaf alone does not report an ignored ancestor.
        let paths = tree.paths.union(tree.directories).sorted()
        guard !paths.isEmpty else { return GitArchiveInputs() }
        // git archive applies directory-only attributes to trees and submodule entries.
        let archiveDirectories = tree.directories.union(tree.gitlinks)
        let queries = paths.map { archiveDirectories.contains($0) ? $0 + "/" : $0 }
        let input = Data((queries.joined(separator: "\0") + "\0").utf8)
        let flags = ["--all", "-z", "--stdin"]
        var result = try CommandRunner.run("git", ["check-attr", "--source=" + revision] + flags,
                                           at: root, input: input, allowFailure: true)
        if result.status != 0 {
            // Older Git releases support reading attributes from a separate index.
            let index = FileManager.default.temporaryDirectory.appendingPathComponent("swift-test-impact-index-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: index) }
            let git = try loadTemporaryIndex(index, revision: revision)
            result = try CommandRunner.run("env", git + ["check-attr", "--cached"] + flags, at: root, input: input)
        }
        var inputs = GitArchiveInputs(omitted: capturedOmissions ?? [])
        guard !result.stdout.isEmpty else { return inputs }
        let fields = result.stdout.dropLast().split(separator: 0, omittingEmptySubsequences: false)
        guard result.stdout.last == 0, fields.count.isMultiple(of: 3) else {
            throw ImpactError("Incomplete historical Git attributes")
        }
        var markerCandidates: [ArchiveMarker: Set<String>] = [:]
        // Git compares driver names byte-for-byte, including Unicode normalization.
        var filterPaths: [Data: Set<String>] = [:]
        for offset in stride(from: 0, to: fields.count, by: 3) {
            let value = String(decoding: fields[offset + 2], as: UTF8.self)
            let query = fields[offset]
            let path = String(decoding: query.last == 47 ? query.dropLast() : query, as: UTF8.self)
            let attribute = String(decoding: fields[offset + 1], as: UTF8.self)
            if attribute == "filter", tree.regularBlobs[path] != nil {
                filterPaths[Data(fields[offset + 2]), default: []].insert(path)
                continue
            }
            if attribute == "export-ignore" {
                if capturedOmissions == nil, value == "set" { inputs.omitted.insert(path) }
                continue
            }
            guard tree.paths.contains(path), !tree.nonRegularPaths.contains(path) else { continue }
            if attribute == "export-subst" || attribute == "ident" {
                if value == "set" {
                    markerCandidates[attribute == "export-subst" ? .format : .ident, default: []].insert(path)
                }
            } else if attribute == "working-tree-encoding", value != "unset", value != "unspecified" {
                inputs.transformed.insert(path)
            }
        }
        let active = filterPaths.isEmpty ? [] : try configuredExportFilters().intersection(filterPaths.keys)
        if !active.isEmpty {
            let reservedNames = ["set", "unset", "unspecified"].filter { active.contains(Data($0.utf8)) }
            // check-attr prints the same bytes for boolean states and these literal values.
            let literalPaths = try pathsMatchingAttributes(reservedNames.map { "filter=" + $0 }, revision: revision)
            for driver in active {
                var paths = filterPaths[driver] ?? []
                if reservedNames.contains(String(decoding: driver, as: UTF8.self)) {
                    paths.formIntersection(literalPaths)
                }
                inputs.transformed.formUnion(paths)
                inputs.revisionDependent.formUnion(paths)
            }
        }
        if capturedOmissions == nil {
            for path in paths {
                if let parent = GitSourceTree.parent(of: path), inputs.omitted.contains(parent) {
                    inputs.omitted.insert(path)
                }
            }
            // check-attr prints "set" for both a boolean and the literal string.
            // Ask the archiver about the remaining candidates, including children
            // of directories matched by directory-only rules.
            let candidates = inputs.omitted.intersection(tree.paths).subtracting(knownPresent)
            let drivers = active.filter { !(filterPaths[$0] ?? []).isDisjoint(with: candidates) }
            inputs.omitted = try archiveOmissions(candidates, revision: revision, disabling: drivers)
        }
        for (marker, candidates) in markerCandidates {
            let matches = try archiveMarkerPaths(marker, candidates: candidates.subtracting(inputs.omitted), tree: tree)
            guard !matches.isEmpty else { continue }
            let attribute = marker == .format ? "export-subst" : "ident"
            let literals = try pathsMatchingAttributes([attribute + "=set"], revision: revision)
            let enabled = matches.subtracting(literals)
            inputs.transformed.formUnion(enabled)
            if marker == .format { inputs.revisionDependent.formUnion(enabled) }
        }
        inputs.transformed.subtract(inputs.omitted)
        inputs.revisionDependent.subtract(inputs.omitted)
        return inputs
    }

    /// File presence depends on export-ignore before any content conversion.
    /// Disable external drivers for this inventory. An active driver on a
    /// surviving file is still recorded as opaque by exportedInputs.
    private func archiveOmissions(_ candidates: Set<String>, revision: String, disabling drivers: Set<Data>) throws -> Set<String> {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { if !drivers.isEmpty { try? FileManager.default.removeItem(at: config) } }
        if !drivers.isEmpty {
            var settings = Data()
            for driver in drivers {
                guard !driver.contains(10), !driver.contains(13) else {
                    throw ImpactError("Cannot isolate a multiline Git export filter name")
                }
                settings.append(contentsOf: "[filter \"".utf8)
                for byte in driver {
                    if byte == 34 || byte == 92 { settings.append(92) }
                    settings.append(byte)
                }
                settings.append(contentsOf: "\"]\n\tsmudge =\n\tprocess =\n\trequired = false\n".utf8)
            }
            try settings.write(to: config)
        }
        var omitted = candidates
        try GitChanges.withExportedPaths(candidates, revision: revision, root: root, config: drivers.isEmpty ? nil : config) { batch, directory in
            let entries = Set(try FileManager.default.subpathsOfDirectory(atPath: directory.path))
            omitted.subtract(entries.intersection(batch))
        }
        return omitted
    }

    /// An optional filter without an export command passes its input through. A required
    /// filter may instead prevent export, even if it only has a clean command.
    private func configuredExportFilters() throws -> Set<Data> {
        var drivers = Set<Data>()
        for setting in ["smudge", "process", "required"] {
            let flags = setting == "required" ? ["--bool"] : []
            let query = #"^filter\..*\."# + setting + "$"
            let result = try CommandRunner.run("git", ["config", "--null"] + flags + ["--get-regexp", query],
                                               at: root, allowFailure: true)
            if result.status == 1 { continue }
            guard result.status == 0, result.stdout.last == 0 else { throw ImpactError("Cannot read Git export filter configuration") }
            // Read raw subsection names from Git. Looking them up as command-line arguments
            // on macOS can normalize their spelling. For each key the last assignment wins.
            var enabled = Set<Data>()
            for record in result.stdout.split(separator: 0) {
                let key = record.prefix { $0 != 10 }
                let driver = Data(key.dropFirst("filter.".utf8.count).dropLast(1 + setting.utf8.count))
                let value = record.dropFirst(key.count + 1)
                if setting == "required" ? value.elementsEqual("true".utf8) : !value.isEmpty || key.count == record.count {
                    enabled.insert(driver)
                } else { enabled.remove(driver) }
            }
            drivers.formUnion(enabled)
        }
        return drivers
    }

    private func loadTemporaryIndex(_ index: URL, revision: String) throws -> [String] {
        let git = ["GIT_INDEX_FILE=" + index.path, "GIT_LITERAL_PATHSPECS=0", "git",
                   "-c", "core.splitIndex=false", "-c", "core.sparseCheckout=false", "-c", "core.hooksPath=/dev/null"]
        _ = try CommandRunner.run("env", git + ["read-tree", revision], at: root)
        return git
    }

    /// Match typed attribute requirements in the pinned index. An empty work tree lets
    /// Git read nested .gitattributes from that index even on versions without --attr-source.
    private func pathsMatchingAttributes(_ requirements: [String], revision: String) throws -> Set<String> {
        guard !requirements.isEmpty else { return [] }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workTree = directory.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: workTree, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let git = try loadTemporaryIndex(directory.appendingPathComponent("index"), revision: revision)
        let query = ["ls-files", "--cached", "-z", "--"] + requirements.map { ":(attr:" + $0 + ")" }
        var result = try CommandRunner.run("env", git + ["--attr-source=" + revision] + query, at: root, allowFailure: true)
        if result.status != 0 {
            let gitDir = try CommandRunner.run("git", ["rev-parse", "--absolute-git-dir"], at: root).text
            var options = ["--git-dir=" + String(gitDir.dropLast()), "--work-tree=" + workTree.path]
            // Git resolves a relative core.attributesFile in the original working directory.
            let file = try CommandRunner.run("git", ["config", "-z", "--path", "--get", "core.attributesFile"], at: root,
                                             allowFailure: true)
            if file.status == 0 {
                guard file.stdout.last == 0, let path = String(data: file.stdout.dropLast(), encoding: .utf8)
                else { throw ImpactError("Cannot resolve the Git attributes file") }
                if !path.isEmpty && !path.hasPrefix("/") {
                    options += ["-c", "core.attributesFile=" + root.appendingPathComponent(path).path]
                }
            } else if file.status != 1 { throw ImpactError("Cannot read Git attributes file configuration") }
            result = try CommandRunner.run("env", git + options + query, at: workTree)
        }
        return Set(result.stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
    }

    private enum ArchiveMarker: String {
        case format = "$Format:"
        case ident = "$Id"

        // Recognize common single-line markers in one Git query for the entire batch.
        var singleLinePattern: String {
            switch self {
            case .format: return #"[$]Format:[^$]*[$]"#
            case .ident: return #"[$]Id[$]"#
            }
        }

        func isComplete(in blob: Data) -> Bool {
            let prefix = Data(rawValue.utf8)
            let dollar = UInt8(ascii: "$")
            var start = blob.startIndex
            while let match = blob.range(of: prefix, in: start..<blob.endIndex) {
                start = match.upperBound
                let suffix = blob[start...]
                // Git permits newlines and NULs between the format prefix and its closing dollar.
                if self == .format { return suffix.contains(dollar) }
                if suffix.first == dollar { return true }
                if suffix.first == UInt8(ascii: ":"),
                   let end = suffix.dropFirst().firstIndex(where: { $0 == dollar || $0 == 10 }),
                   blob[end] == dollar {
                    // Git leaves foreign expanded IDs with embedded spaces unchanged.
                    let value = blob[(start + 1)..<end]
                    if !value.dropFirst().dropLast().contains(UInt8(ascii: " ")) { return true }
                }
            }
            return false
        }
    }

    /// Ask Git to search the pinned blobs by object ID. Path arguments can change
    /// Unicode normalization on macOS, making a missing path look like a missing marker.
    private func archiveMarkerPaths(_ marker: ArchiveMarker, candidates: Set<String>, tree: GitSourceTree) throws -> Set<String> {
        let blobs = Set(candidates.compactMap { tree.regularBlobs[$0] }).sorted()
        func grep(_ pattern: String, in ids: [String], fixed: Bool) throws -> Set<String> {
            let arguments = ["git", "grep", "--no-color", "--no-textconv", "--text", fixed ? "-F" : "-E", "-l", "-z", "-e", pattern]
            let result = try CommandRunner.run("env", ["LC_ALL=C"] + arguments + ids + ["--"], at: root, allowFailure: true)
            let found = Set(result.stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
            guard result.status == 0 || result.status == 1, found.isSubset(of: ids) else {
                throw ImpactError("Cannot verify Git archive markers in the requested blobs")
            }
            return found
        }
        var matches = Set<String>()
        for start in stride(from: 0, to: blobs.count, by: 512) {
            let batch = Array(blobs[start..<min(start + 512, blobs.count)])
            let prefixes = try grep(marker.rawValue, in: batch, fixed: true)
            guard !prefixes.isEmpty else { continue }
            let complete = try grep(marker.singleLinePattern, in: prefixes.sorted(), fixed: false)
            matches.formUnion(complete)
            // A complete format may span lines, and a stored Id may already be expanded.
            for id in prefixes.subtracting(complete) {
                let blob = try CommandRunner.run("git", ["cat-file", "blob", id], at: root)
                if marker.isComplete(in: blob.stdout) { matches.insert(id) }
            }
        }
        return candidates.filter { path in tree.regularBlobs[path].map(matches.contains) == true }
    }

    func regularSnapshot(path: String, module: String) throws -> SwiftSourceSnapshot? {
        guard try sourceTree()?.regularSwiftBlobs[path] != nil else { return nil }
        return try snapshot(path: path, module: module)
    }

    func content(path: String) throws -> Data? {
        if let blob = blobs[path] { counts.blobHits += 1; return blob.value }
        guard let revision else { blobs[path] = .unavailable; return nil }
        counts.blobReads += 1
        let object: String
        if path.utf8.contains(where: { $0 >= 128 }) {
            guard let blob = try sourceTree()?.regularBlobs[path] else { blobs[path] = .unavailable; return nil }
            object = blob
        } else { object = revision + ":" + path }
        let output = try CommandRunner.run("git", ["show", object], at: root, allowFailure: true)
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
