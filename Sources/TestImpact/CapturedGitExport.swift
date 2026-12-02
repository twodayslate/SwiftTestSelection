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
        // Earlier comparisons could miss conversions when the head export matched its raw blob.
        static let currentVersion = 3
        var version: Int? = currentVersion
        let baseRevision: String
        let unverifiedSources: [String]
        /// Nil when the original export could not be verified.
        let buildInputs: [String]?
    }
    var comparison: Comparison?

    static func unavailable(baseRevision: String) -> Self {
        Self(comparison: Comparison(baseRevision: baseRevision, unverifiedSources: [], buildInputs: nil))
    }

    static func capture(root: URL, revision: String, baseRevision: String, source: URL) throws -> Self {
        let cache = try XcodeBaseSourceCache(root: root, base: revision)
        guard let tree = try cache.sourceTree() else { throw ImpactError("Missing Git source inventory for capture") }
        var result = try read(blobs: tree.regularBlobs, source: source)
        let historical = try XcodeBaseSourceCache(root: root, base: baseRevision)
        guard let baseTree = try historical.sourceTree() else { throw ImpactError("Missing base export inventory") }
        let omitted = Set(result.omitted)
        let present = Set(tree.regularBlobs.keys).subtracting(omitted)
        let head = try cache.exportedInputs(knownPresent: present)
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
        var unverified = base.omitted.union(omitted).union(headModified).union(dependent)
        var inputs = base.omitted.intersection(baseTree.regularBlobs.keys).symmetricDifference(omitted)
        inputs.formUnion(base.omitted.intersection(baseTree.nonRegularPaths).symmetricDifference(head.omitted.intersection(tree.nonRegularPaths)))
        if baseRevision != revision { inputs.formUnion(dependent) }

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
        result.comparison = Comparison(baseRevision: baseRevision, unverifiedSources: unverified.filter { $0.hasSuffix(".swift") }.sorted(),
                                       buildInputs: inputs.sorted())
        return result
    }

    private static func compareBaseExport(blobs: [String: String], base: String, root: URL, headSource: URL,
                                          present: Set<String>, headModified: Set<String>) throws
        -> (modified: Set<String>, identical: Set<String>) {
        var modified = Set<String>(), identical = Set<String>()
        var batch: [String: String] = [:], bytes = 0
        func compareBatch() throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            try GitChanges.export(base: base, from: root, into: directory, paths: batch.keys.sorted())
            let exported = try read(blobs: batch, source: directory)
            // Missing entries cannot authenticate historical syntax or establish equality.
            modified.formUnion(exported.omitted)
            modified.formUnion(exported.modified)
            let compare = Set(exported.modified).union(headModified.intersection(batch.keys))
                .intersection(present).subtracting(exported.omitted)
            for path in compare {
                let old = directory.appendingPathComponent(path), new = headSource.appendingPathComponent(path)
                if try ArtifactFiles.digest(old) == ArtifactFiles.digest(new) { identical.insert(path) }
            }
        }
        for (path, blob) in blobs.sorted(by: { $0.key < $1.key }) {
            if bytes + path.utf8.count > 32_768 && !batch.isEmpty {
                try compareBatch()
                batch.removeAll()
                bytes = 0
            }
            batch[path] = blob
            bytes += path.utf8.count + 1
        }
        if !batch.isEmpty { try compareBatch() }
        return (modified, identical)
    }

    private static func read(blobs: [String: String], source: URL, sealedFiles: [String: String]? = nil) throws -> Self {
        #if canImport(CryptoKit)
        let source = source.standardizedFileURL.resolvingSymlinksInPath()
        // A lookup by name on a case-insensitive volume can open a different
        // archived file. Establish presence from the directory entries themselves.
        let present = try sealedFiles.map { Set($0.keys) } ?? Set(FileManager.default.subpathsOfDirectory(atPath: source.path))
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

    /// Older graphs stored the original export manifest alongside their sealed SIL capture.
    static func recover(artifact: XcodeBuildArtifact, root: URL) throws -> Self {
        struct Manifest: Decodable { var revision: String; var files: [String: String] }
        guard let workspace = artifact.retainedWorkspace else { throw ImpactError("Missing retained products directory") }
        let sealFile = workspace.appendingPathComponent("SILCapture/build.json")
        let seal = try JSONDecoder().decode(CapturedSIL.Seal.self, from: Data(contentsOf: sealFile))
        let data = try Data(contentsOf: workspace.appendingPathComponent("source-export.json"))
        guard seal.revision == artifact.revision, seal.buildLogDigest == artifact.buildLogDigest,
              seal.buildSettingsDigest == artifact.buildSettingsDigest, seal.products == artifact.products,
              seal.sourceExportDigest == XcodeGraphCache.digest(data) else { throw ImpactError("Unverified retained source export") }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.revision == artifact.revision, let tree = try GitSourceTree.read(revision: artifact.revision, root: root) else {
            throw ImpactError("Missing Git inventory for retained source export")
        }
        var result = try read(blobs: tree.regularBlobs, source: workspace.appendingPathComponent("source"), sealedFiles: manifest.files)
        result.modified += Set(manifest.files.keys).subtracting(tree.paths).sorted()
        return result
    }
}
