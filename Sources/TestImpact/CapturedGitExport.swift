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
    var revisionDependent: [String]?

    static func capture(root: URL, revision: String, source: URL) throws -> Self {
        let cache = try XcodeBaseSourceCache(root: root, base: revision)
        guard let tree = try cache.sourceTree() else { throw ImpactError("Missing Git source inventory for capture") }
        var result = try read(tree: tree, source: source)
        result.revisionDependent = try cache.exportedInputs().revisionDependent.sorted()
        return result
    }

    static func read(tree: GitSourceTree, source: URL, sealedFiles: [String: String]? = nil) throws -> Self {
        #if canImport(CryptoKit)
        let source = source.standardizedFileURL.resolvingSymlinksInPath()
        var result = Self(revisionDependent: [])
        for (path, blob) in tree.regularBlobs.sorted(by: { $0.key < $1.key }) {
            if let sealedFiles, sealedFiles[path] == nil { result.omitted.append(path); continue }
            let url = source.appendingPathComponent(path)
            let values: URLResourceValues
            do { values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile && sealedFiles == nil {
                result.omitted.append(path)
                continue
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  url.resolvingSymlinksInPath().path == url.path else {
                throw ImpactError("Unexpected file type in Git export: " + path)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            if let sealedFiles, XcodeGraphCache.digest(data) != sealedFiles[path] {
                throw ImpactError("Retained source differs from the original export: " + path)
            }
            // A legacy seal records bytes, not the original checkout's attribute settings.
            // A substitution may reproduce its own marker at head and expand differently at base.
            if sealedFiles != nil, data.range(of: Data("$Format:".utf8)) != nil {
                result.revisionDependent?.append(path)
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
        guard !artifact.productsDirectory.isEmpty else { throw ImpactError("Missing retained products directory") }
        let workspace = URL(fileURLWithPath: artifact.productsDirectory, isDirectory: true)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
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
        var result = try read(tree: tree, source: workspace.appendingPathComponent("source"), sealedFiles: manifest.files)
        result.modified += Set(manifest.files.keys).subtracting(tree.paths).sorted()
        return result
    }
}
