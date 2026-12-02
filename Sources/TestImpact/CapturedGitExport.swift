// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Differences between regular Git blobs and the source directory actually exported for the head build.
/// Store only exceptions so review can move to another checkout with different Git attributes.
struct CapturedGitExport: Codable, Equatable, Sendable {
    var omitted: [String] = []
    var modified: [String] = []
    /// Keep writing the head exceptions for readers of the earlier receipt format.
    var revisionDependent: [String]?

    /// Evidence observed in the original checkout, including attributes that affected only the base.
    struct Comparison: Codable, Equatable, Sendable {
        // Version 5 also records directory entries exported without any files.
        static let currentVersion = 5
        var version: Int? = currentVersion
        let baseRevision: String
        let unverifiedSources: [String]
        /// Nil when the original export could not be verified.
        let buildInputs: [String]?
        /// Changed Git paths that were absent from both archives.
        var omittedTreeChanges: [String]?
    }
    var comparison: Comparison?

    func omittedChanges(in evidence: HeadOnlyRuntimeSourceEvidence, comparison: Comparison, buildInputs: Set<String>) -> Set<String> {
        guard let changes = evidence.membershipChanges else { return [] }
        let captured = Set(comparison.omittedTreeChanges ?? []).intersection(evidence.changedPaths).subtracting(buildInputs)
        var absent = captured.union(changes.added.intersection(omitted))
        if comparison.omittedTreeChanges == nil {
            // A transformed base-only source contributed a build input. The
            // other reason v3 marked a deleted source unverified was omission.
            absent.formUnion(changes.deleted.intersection(comparison.unverifiedSources).subtracting(buildInputs))
        }
        guard !changes.directoryReplacements.isEmpty else { return absent }
        absent.subtract(changes.directoryReplacements)
        guard (comparison.version ?? 0) >= 5, comparison.omittedTreeChanges != nil else { return absent }

        // V5 checks the exported directory as well as the leaf. Early v5
        // writers left replacements out even when both were absent.
        absent.formUnion(captured.intersection(changes.directoryReplacements))
        let hiddenLeaves = changes.directoryReplacements.intersection(Set(omitted).union(comparison.unverifiedSources))
            .subtracting(buildInputs).subtracting(absent)
        guard !hiddenLeaves.isEmpty else { return absent }
        // A transformed replacement leaf necessarily changed the build input.
        // An exported directory contributed a visible descendant or a "/" entry.
        let possibleDirectories = GitSourceTree.ancestorDirectories(of: changes.added.union(changes.deleted).subtracting(captured))
        absent.formUnion(hiddenLeaves.filter { !possibleDirectories.contains($0) && !buildInputs.contains($0 + "/") })
        return absent
    }

    static func unavailable(baseRevision: String) -> Self {
        Self(comparison: Comparison(baseRevision: baseRevision, unverifiedSources: [], buildInputs: nil))
    }

    static func capture(root: URL, revision: String, baseRevision: String, source: URL) throws -> Self {
        let cache = try XcodeBaseSourceCache(root: root, base: revision)
        guard let tree = try cache.sourceTree() else { throw ImpactError("Missing Git source inventory for capture") }
        let entries = Set(try FileManager.default.subpathsOfDirectory(atPath: source.path))
        var result = try read(blobs: tree.regularBlobs, source: source, present: entries)
        let historical = try XcodeBaseSourceCache(root: root, base: baseRevision)
        guard let baseTree = try historical.sourceTree() else { throw ImpactError("Missing base export inventory") }
        let omitted = Set(result.omitted)
        let present = Set(tree.regularBlobs.keys).subtracting(omitted)
        let headOmitted = tree.paths.subtracting(entries)
        let head = try cache.exportedInputs(capturedOmissions: headOmitted)
        // For paths present under the same spelling in both trees, identical attribute
        // files select the same directory and file exclusions in this checkout.
        let basePresent: Set<String>
        if tree.attributeFiles == baseTree.attributeFiles {
            basePresent = Set(baseTree.regularBlobs.keys.filter { path in
                guard let index = present.firstIndex(of: path) else { return false }
                return present[index].utf8.elementsEqual(path.utf8)
            })
        } else { basePresent = [] }
        let base = try historical.exportedInputs(knownPresent: basePresent)
        let headModified = Set(result.modified)
        let dependent = base.revisionDependent.union(head.revisionDependent)
        var unverified = base.omitted.union(headOmitted).union(headModified).union(dependent)
        // Raw additions and deletions are checked by the Git comparison. An
        // omission changes visibility only if the other revision exported the path.
        let baseVisible = baseTree.paths.subtracting(base.omitted), headVisible = tree.paths.subtracting(headOmitted)
        var invisibleFiles = base.omitted.union(headOmitted).subtracting(baseVisible).subtracting(headVisible)
        var inputs = base.omitted.intersection(headVisible)
        inputs.formUnion(headOmitted.intersection(baseVisible))
        if baseRevision != revision {
            inputs.formUnion(dependent)
            // A visible leaf already accounts for its ancestors. Git can also emit
            // directories whose children were all ignored. Compare those entries
            // against the actual head export before dismissing the hidden files.
            let parents = GitSourceTree.ancestorDirectories(of: baseVisible.union(headVisible))
            let baseDirectories = baseTree.directories.subtracting(parents)
            let headDirectories = tree.directories.intersection(entries).subtracting(parents)
            let roots = baseDirectories.filter { path in
                GitSourceTree.parent(of: path).map(baseDirectories.contains) != true
            }
            var exportedAtBase = Set<String>()
            try GitChanges.withExportedPaths(roots, revision: baseRevision, root: root) { _, directory in
                let exported = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
                exportedAtBase.formUnion(baseDirectories.intersection(exported))
            }
            var changed = exportedAtBase.symmetricDifference(headDirectories)
            changed.formUnion(baseTree.respelledDirectories(comparedWith: tree).intersection(exportedAtBase).intersection(headDirectories))
            inputs.formUnion(changed.map { $0 + "/" })
            // A hidden leaf may replace a directory. Only record the path as
            // absent if neither archive contained a directory there either.
            invisibleFiles.subtract(parents)
            invisibleFiles.subtract(exportedAtBase)
            invisibleFiles.subtract(headDirectories)
        }

        // Ordinary conversions depend on the blob and its attributes. Reuse a raw head
        // export only for the same spelling, blob and attribute files. An encoding can
        // introduce a format marker, so check those candidates even with identical blobs.
        let candidates = baseTree.regularBlobs.filter { path, blob in
            !base.omitted.contains(path) && !dependent.contains(path) &&
                (!basePresent.contains(path) || tree.regularBlobs[path] != blob ||
                 base.transformed.contains(path) || headModified.contains(path))
        }
        let comparison = try compareBaseExport(blobs: candidates, base: baseRevision, root: root,
                                               headSource: source, present: present, headModified: headModified)
        unverified.formUnion(comparison.modified)
        inputs.formUnion(headModified.union(comparison.modified).subtracting(comparison.identical))
        result.revisionDependent = head.revisionDependent.sorted()
        var omittedChanges: [String] = []
        if !invisibleFiles.isEmpty, baseRevision != revision {
            let changed = try GitChanges.changedPaths(base: baseRevision, head: revision, at: root)
            omittedChanges = invisibleFiles.intersection(changed).sorted()
        }
        result.comparison = Comparison(baseRevision: baseRevision, unverifiedSources: unverified.filter { $0.hasSuffix(".swift") }.sorted(),
                                       buildInputs: inputs.sorted(), omittedTreeChanges: omittedChanges)
        return result
    }

    /// Versions 3 and 4 recorded leaf exceptions only. Replay cannot recover the
    /// capture checkout's directory attributes. A verified leaf establishes its
    /// directory's presence, and an unchanged tree shape and attribute scope
    /// preserve directory visibility even where all the leaves were hidden.
    func legacyDirectoryInputs(base: GitSourceTree, head: GitSourceTree, comparison: Comparison,
                               changedPaths: Set<String>) -> Set<String> {
        let headFiles = Set(head.regularBlobs.keys).subtracting(omitted)
        let baseFiles = Set(base.regularSwiftBlobs.keys).subtracting(comparison.unverifiedSources)
        let known = GitSourceTree.ancestorDirectories(of: headFiles.union(baseFiles))
        let directories = base.directories.union(head.directories).subtracting(known)
        guard !directories.isEmpty else { return [] }

        // Git emits pending directory entries when it visits a leaf, even an
        // export-ignored one. An ignored subtree can prevent that visit.
        let baseParents = Set(base.paths.compactMap(GitSourceTree.parent))
        let headParents = Set(head.paths.compactMap(GitSourceTree.parent))
        let respelled = base.respelledDirectories(comparedWith: head)
        let shape = baseParents.symmetricDifference(headParents).union(base.directories.symmetricDifference(head.directories)).union(respelled)
        let attributes = changedPaths.filter(GitSourceTree.isAttributeFile)
        let affected = shape.union(GitSourceTree.ancestorDirectories(of: shape.union(attributes)))
        return Set(directories.compactMap { path in
            if respelled.contains(path) || GitSourceTree.hasChangedAttributes(above: path, in: attributes) { return path + "/" }
            if baseParents.contains(path), headParents.contains(path) { return nil }
            return affected.contains(path) ? path + "/" : nil
        })
    }

    private static func compareBaseExport(blobs: [String: String], base: String, root: URL, headSource: URL,
                                          present: Set<String>, headModified: Set<String>) throws
        -> (modified: Set<String>, identical: Set<String>) {
        var modified = Set<String>(), identical = Set<String>()
        try GitChanges.withExportedPaths(Set(blobs.keys), revision: base, root: root) { batch, directory in
            let subset = Dictionary(uniqueKeysWithValues: batch.map { ($0, blobs[$0]!) })
            let presentAtBase = Set(try FileManager.default.subpathsOfDirectory(atPath: directory.path))
            let exported = try read(blobs: subset, source: directory, present: presentAtBase)
            // Missing entries cannot authenticate historical syntax or establish equality.
            modified.formUnion(exported.omitted)
            modified.formUnion(exported.modified)
            let compare = Set(exported.modified).union(headModified.intersection(batch))
                .intersection(present).subtracting(exported.omitted)
            for path in compare {
                let old = directory.appendingPathComponent(path), new = headSource.appendingPathComponent(path)
                if try ArtifactFiles.digest(old) == ArtifactFiles.digest(new) { identical.insert(path) }
            }
        }
        return (modified, identical)
    }

    private static func read(blobs: [String: String], source: URL, present: Set<String>, sealedFiles: [String: String]? = nil) throws -> Self {
        #if canImport(CryptoKit)
        let source = source.standardizedFileURL.resolvingSymlinksInPath()
        // A lookup by name on a case-insensitive volume can open a different
        // archived file. Establish presence from the directory entries themselves.
        var result = Self(revisionDependent: [])
        for (path, blob) in blobs.sorted(by: { $0.key < $1.key }) {
            if !present.contains(path) { result.omitted.append(path); continue }
            let url = source.appendingPathComponent(path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  url.resolvingSymlinksInPath().path == url.path else {
                throw ImpactError("Unexpected file type in Git export: " + path)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            if let sealedFiles, XcodeGraphCache.digest(data) != sealedFiles[path] {
                throw ImpactError("Retained source differs from the original export: " + path)
            }
            func matches<H: HashFunction>(_ algorithm: H.Type) -> Bool {
                var hash = H()
                hash.update(data: Data("blob \(data.count)\0".utf8))
                hash.update(data: data)
                return hash.finalize().map { String(format: "%02x", $0) }.joined() == blob
            }
            if !(blob.count == 40 ? matches(Insecure.SHA1.self) : matches(SHA256.self)) { result.modified.append(path) }
        }
        return result
        #else
        throw ImpactError("Xcode archive verification requires CryptoKit")
        #endif
    }

    private static func sealedFiles(artifact: XcodeBuildArtifact, workspace: URL) throws -> [String: String] {
        struct Manifest: Decodable { let revision: String; let files: [String: String] }
        let sealFile = workspace.appendingPathComponent("SILCapture/build.json")
        let seal = try JSONDecoder().decode(CapturedSIL.Seal.self, from: Data(contentsOf: sealFile))
        let data = try Data(contentsOf: workspace.appendingPathComponent("source-export.json"))
        guard seal.schemaVersion == 1, seal.toolchain == artifact.toolchain,
              seal.revision == artifact.revision, seal.buildLogDigest == artifact.buildLogDigest,
              seal.buildSettingsDigest == artifact.buildSettingsDigest, seal.products == artifact.products,
              seal.sourceExportDigest == XcodeGraphCache.digest(data) else { throw ImpactError("Unverified retained source export") }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.revision == artifact.revision else { throw ImpactError("Retained export revision differs from capture") }
        return manifest.files
    }

    /// The sealed manifest lists symlinks, including dangling links. It omits
    /// directories, so a missing entry cannot establish a gitlink's absence.
    func legacyOmittedSymlinks(among addedLinks: Set<String>, artifact: XcodeBuildArtifact, head: XcodeBaseSourceCache) throws -> Set<String> {
        guard comparison?.omittedTreeChanges == nil, !addedLinks.isEmpty, head.resolvedRevision == artifact.revision, let workspace = artifact.retainedWorkspace,
              let tree = try head.sourceTree(), let files = try? Self.sealedFiles(artifact: artifact, workspace: workspace) else { return [] }
        return addedLinks.intersection(tree.symlinks).subtracting(files.keys)
    }

    /// Older graphs stored the original export manifest alongside their sealed SIL capture.
    static func recover(artifact: XcodeBuildArtifact, root: URL) throws -> Self {
        guard let workspace = artifact.retainedWorkspace, let tree = try GitSourceTree.read(revision: artifact.revision, root: root) else {
            throw ImpactError("Missing Git inventory for retained source export")
        }
        let files = try sealedFiles(artifact: artifact, workspace: workspace)
        var result = try read(blobs: tree.regularBlobs, source: workspace.appendingPathComponent("source"),
                              present: Set(files.keys), sealedFiles: files)
        result.modified += Set(files.keys).subtracting(tree.paths).sorted()
        return result
    }
}
