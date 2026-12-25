// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Historical source identity for external modules in an already validated
/// hostless runtime contract. This supplies no purity, startup or import proof.
/// The one captured head build must compile the exact unchanged SwiftPM pins.
enum ClosedRuntimePackageInputs {
    static func verify(modules: Set<String>, current: XcodeTestGraph,
                       source: XcodeHeadOnlySources) throws {
        guard !modules.isEmpty else { return }
        guard let artifact = current.buildArtifact, let workspace = artifact.retainedWorkspace,
              let binding = artifact.helperBindingBuild, binding.matches(artifact),
              binding.fingerprint == artifact.helperBindingInputs,
              let review = source.reviewFiles, source.reviewFailure == nil,
              review.evidence.headRevision == artifact.revision,
              review.evidence.archiveFailure == nil,
              review.evidence.archiveBuildInputs?.isEmpty == true else {
            throw ImpactError("Missing sealed external package source comparison")
        }
        let root = workspace.appendingPathComponent("source")
        let logData = try Data(contentsOf: workspace.appendingPathComponent("build.log"))
        guard XcodeGraphCache.digest(logData) == artifact.buildLogDigest,
              let log = String(data: logData, encoding: .utf8),
              try XcodeGraphCache.key(ArtifactFiles.sourceInputs(log: log, directory: root)) == binding.sourceInputs else {
            throw ImpactError("External package compiler inputs differ from captured build")
        }
        let exported = try CapturedGitExport.sealedFiles(artifact: artifact, workspace: workspace)
        let pins = try verifiedPins(root: root, exported: exported, review: review)
        try verify(modules: modules, log: log, root: root,
                   derived: workspace.appendingPathComponent("DerivedData"), pins: pins, artifact: artifact)
    }

    static func verifiedPins(root: URL, exported: [String: String], review: TestingReviewFiles) throws -> [String: Set<String>] {
        guard let before = try review.base.sourceTree(), let after = try review.head.sourceTree() else {
            throw ImpactError("Missing historical package-resolution trees")
        }
        let resolutions = exported.filter { ($0.key as NSString).lastPathComponent == "Package.resolved" }
        guard !resolutions.isEmpty else { throw ImpactError("Missing captured SwiftPM pins") }
        for (path, digest) in resolutions {
            guard let blob = before.regularBlobs[path], after.regularBlobs[path] == blob,
                  let bytes = try review.head.content(path: path), XcodeGraphCache.digest(bytes) == digest,
                  PackageClangInputs.regular(root.appendingPathComponent(path).path),
                  try ArtifactFiles.digest(root.appendingPathComponent(path)) == digest else {
                throw ImpactError("Changed, substituted or unverified package resolution: " + path)
            }
        }
        return try XcodeResourceInputs.pins(root: root, files: resolutions)
    }

    /// The caller authenticates this native log and every active source/file
    /// list against the capture seal. Kept separate for native compiler fixtures.
    static func verify(modules: Set<String>, log: String, root: URL, derived: URL,
                       pins: [String: Set<String>], artifact: XcodeBuildArtifact) throws {
        let derived = derived.standardizedFileURL.resolvingSymlinksInPath()
        var invocations: [String: [String]] = [:]
        for line in log.components(separatedBy: .newlines) {
            guard let marker = line.range(of: "builtin-SwiftDriver -- ") else { continue }
            let args = try XcodeSourceFileList.parse(String(line[marker.upperBound...]))
            let indices = args.indices.filter { args[$0] == "-module-name" }
            guard indices.count == 1, let index = indices.first, index + 1 < args.count else {
                throw ImpactError("Missing package compiler module identity")
            }
            let module = args[index + 1]
            guard invocations[module] == nil || invocations[module] == args else {
                throw ImpactError("Conflicting package compiler invocations: " + module)
            }
            invocations[module] = args
        }
        var authenticated = Set<String>(), lists = Set<String>()
        var build: XcodeBuildEvidence?
        for module in modules.sorted() {
            guard let args = invocations[module] else { throw ImpactError("No native package compiler invocation: " + module) }
            let responses = args.filter { $0.hasPrefix("@") }
            guard responses.count == 1, let response = responses.first,
                  response.hasPrefix("@/"), response.hasSuffix(".SwiftFileList") else {
                throw ImpactError("Missing unique native package file list: " + module)
            }
            let rawList = URL(fileURLWithPath: String(response.dropFirst())).standardizedFileURL
            let list = rawList.resolvingSymlinksInPath()
            let owners = invocations.values.filter { invocation in invocation.contains { argument in
                argument.hasPrefix("@/") && URL(fileURLWithPath: String(argument.dropFirst())).standardizedFileURL.resolvingSymlinksInPath() == list
            } }
            guard list.path.hasPrefix(derived.path + "/Build/Intermediates.noindex/"),
                  PackageClangInputs.regular(rawList.path), owners.count == 1, lists.insert(list.path).inserted else {
                throw ImpactError("Unverified or multiply owned package file list: " + module)
            }
            let entries = try XcodeSourceFileList.parse(String(contentsOf: list, encoding: .utf8))
            guard !entries.isEmpty, Set(entries).count == entries.count else { throw ImpactError("Empty or duplicate package sources: " + module) }
            let checkouts = derived.appendingPathComponent("SourcePackages/checkouts").path + "/"
            var packageNames = Set<String>(), generated: [URL] = []
            for path in entries {
                guard path.hasPrefix("/"), path.hasSuffix(".swift"), PackageClangInputs.regular(path) else {
                    throw ImpactError("Missing, redirected or non-Swift package source: " + path)
                }
                let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
                if file.path.hasPrefix(checkouts) {
                    guard let package = file.path.dropFirst(checkouts.count).split(separator: "/").first else {
                        throw ImpactError("Missing package checkout identity")
                    }
                    packageNames.insert(String(package))
                } else if file.path.hasPrefix(derived.path + "/Build/Intermediates.noindex/") {
                    generated.append(file)
                } else { throw ImpactError("Package module has source outside its pinned checkout: " + path) }
            }
            guard packageNames.count == 1, let package = packageNames.first,
                  let revisions = pins[package.lowercased()], revisions.count == 1, let revision = revisions.first else {
                throw ImpactError("Missing or ambiguous immutable package pin: " + module)
            }
            if authenticated.insert(package).inserted {
                try authenticateCheckout(derived.appendingPathComponent("SourcePackages/checkouts/" + package), revision: revision)
            }
            for file in generated {
                if build == nil { build = try XcodeBuildEvidence(log: log, root: root, derived: derived) }
                let repository = try XcodeBuildEvidence.repositoryInputFiles(root: root, derived: derived)
                guard let build else { throw ImpactError("Missing package generator evidence") }
                let boundary = try build.boundary(file: file, module: module, list: list, arguments: args,
                    repositoryInputs: try XcodeGraphCache.key(repository), repositoryInputFiles: repository)
                try GeneratedReferenceInputs.validate(boundary, artifact: artifact)
            }
        }
    }

    static func authenticateCheckout(_ root: URL, revision: String) throws {
        guard [40, 64].contains(revision.utf8.count), revision.allSatisfy(\.isHexDigit),
              root.resolvingSymlinksInPath() == root.standardizedFileURL else {
            throw ImpactError("Invalid or redirected pinned package checkout")
        }
        let listing = try CommandRunner.run("git", ["--no-replace-objects", "ls-tree", "-rz", revision, "--"], at: root)
        var expected: [String: String] = [:]
        for record in listing.stdout.split(separator: 0) {
            guard let tab = record.firstIndex(of: 9), let path = String(data: record[(tab + 1)...], encoding: .utf8),
                  !path.split(separator: "/").contains("..") else { throw ImpactError("Invalid pinned package tree") }
            let fields = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, ["100644", "100755"].contains(fields[0]), fields[1] == "blob",
                  PackageClangInputs.regular(root.appendingPathComponent(path).path) else {
                throw ImpactError("Missing or nonregular pinned package source: " + path)
            }
            let bytes = try Data(contentsOf: root.appendingPathComponent(path))
            #if canImport(CryptoKit)
            let object = Data("blob \(bytes.count)\0".utf8) + bytes
            let blob = fields[2].count == 40 ? Insecure.SHA1.hash(data: object).map { String(format: "%02x", $0) }.joined() : SHA256.hash(data: object).map { String(format: "%02x", $0) }.joined()
            guard blob == fields[2] else { throw ImpactError("Package checkout differs from immutable pin: " + path) }
            #else
            throw ImpactError("Pinned package authentication requires CryptoKit")
            #endif
            expected[path] = XcodeGraphCache.digest(bytes)
        }
        guard !expected.isEmpty, try PackageClangInputs.inventory(root) == expected else {
            throw ImpactError("Added, missing or substituted pinned package input")
        }
    }
}
