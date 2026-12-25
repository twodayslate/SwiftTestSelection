// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func closedRuntimePackagesRequireExactPinnedNativeCompilerSources() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("closed-package-" + UUID().uuidString)
        .standardizedFileURL.resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let derived = root.appendingPathComponent("DerivedData")
    let checkout = derived.appendingPathComponent("SourcePackages/checkouts/fixture")
    let source = checkout.appendingPathComponent("Value.swift")
    let list = derived.appendingPathComponent("Build/Intermediates.noindex/Fixture.build/Fixture.SwiftFileList")
    try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
    let code = "public func packageValue() -> Int { 42 }\n"
    try Data(code.utf8).write(to: source)
    try Data("// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Fixture\")\n".utf8)
        .write(to: checkout.appendingPathComponent("Package.swift"))
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", args, at: checkout).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    _ = try git(["init", "-q"])
    _ = try git(["add", "."])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "immutable package"])
    let revision = try git(["rev-parse", "HEAD"])
    try Data((source.path + "\n").utf8).write(to: list)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let sil = root.appendingPathComponent("Fixture.sil"), object = root.appendingPathComponent("Fixture.o")
    _ = try CommandRunner.run(compiler, ["-module-name", "Fixture", "-g", "-Onone", "-emit-sil", "-whole-module-optimization",
        "@" + list.path, "-o", sil.path], at: root)
    let graph = try SILParser.parse(file: sil, module: "Fixture", sourceRoot: root)
    #expect(graph.functions.values.contains { $0.module == "Fixture" && $0.name == "packageValue()" })
    _ = try CommandRunner.run(compiler, ["-module-name", "Fixture", "-parse-as-library", "-emit-module", "-emit-module-path",
        root.appendingPathComponent("Fixture.swiftmodule").path, "-c", "@" + list.path, "-o", object.path], at: root)
    let main = root.appendingPathComponent("main.swift"), executable = root.appendingPathComponent("Run")
    try Data("import Fixture\nprint(packageValue())\n".utf8).write(to: main)
    _ = try CommandRunner.run(compiler, ["-I", root.path, main.path, object.path, "-o", executable.path], at: root)
    #expect(try CommandRunner.run(executable.path, [], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines) == "42")
    let log = "builtin-SwiftDriver -- " + compiler + " -module-name Fixture @" + list.path + "\n"
    let artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "native sources; explicit capture-seal unit double",
        buildLogDigest: XcodeGraphCache.digest(Data(log.utf8)), buildSettingsDigest: "settings",
        productsDirectory: derived.appendingPathComponent("Build/Products").path, xctestrun: "Tests.xctestrun", products: [:])
    func verify(_ candidateLog: String = log, pins: [String: Set<String>] = ["fixture": [revision]]) throws {
        try ClosedRuntimePackageInputs.verify(modules: ["Fixture"], log: candidateLog, root: root, derived: derived, pins: pins, artifact: artifact)
    }
    try verify()
    try verifyCapturedPackageSeal(root: root, derived: derived, log: log, packageRevision: revision)
    for mutation in ["changed-source", "changed-manifest", "new-file", "deleted-file", "symlink", "wrong-pin", "no-pin", "ambiguous-pin", "wrong-module", "conflicting-invocation", "shared-file-list", "duplicate-source", "outside-source", "unknown-generated", "symlink-list"] {
        let originalList = try Data(contentsOf: list)
        defer {
            _ = try? git(["reset", "--hard", revision])
            _ = try? git(["clean", "-fd"])
            try? FileManager.default.removeItem(at: list)
            try? originalList.write(to: list)
        }
        var candidateLog = log, pins: [String: Set<String>] = ["fixture": [revision]]
        switch mutation {
        case "changed-source": try Data("public func packageValue() -> Int { 7 }\n".utf8).write(to: source)
        case "changed-manifest": try Data("// substituted manifest\n".utf8).write(to: checkout.appendingPathComponent("Package.swift"))
        case "new-file": try Data("let extra = 1\n".utf8).write(to: checkout.appendingPathComponent("Extra.swift"))
        case "deleted-file": try FileManager.default.removeItem(at: source)
        case "symlink":
            try FileManager.default.removeItem(at: source)
            try FileManager.default.createSymbolicLink(at: source, withDestinationURL: main)
        case "wrong-pin": pins = ["fixture": [String(repeating: "f", count: 40)]]
        case "no-pin": pins = [:]
        case "ambiguous-pin": pins["fixture"]?.insert(String(repeating: "f", count: 40))
        case "wrong-module": candidateLog = log.replacingOccurrences(of: "-module-name Fixture", with: "-module-name Other")
        case "conflicting-invocation": candidateLog += log.replacingOccurrences(of: " @", with: " -D OTHER @")
        case "shared-file-list": candidateLog += log.replacingOccurrences(of: "-module-name Fixture", with: "-module-name Other")
        case "duplicate-source": try Data((source.path + "\n" + source.path + "\n").utf8).write(to: list)
        case "outside-source": try Data((source.path + "\n" + main.path + "\n").utf8).write(to: list)
        case "unknown-generated":
            let generated = list.deletingLastPathComponent().appendingPathComponent("Generated.swift")
            try Data("let raw = 1\n".utf8).write(to: generated)
            try Data((source.path + "\n" + generated.path + "\n").utf8).write(to: list)
        default:
            let original = root.appendingPathComponent("Original.SwiftFileList")
            try originalList.write(to: original)
            try FileManager.default.removeItem(at: list)
            try FileManager.default.createSymbolicLink(at: list, withDestinationURL: original)
        }
        #expect(throws: (any Error).self, "\(mutation)") { try verify(candidateLog, pins: pins) }
    }
}

private func verifyCapturedPackageSeal(root: URL, derived: URL, log: String, packageRevision: String) throws {
    let repository = root.appendingPathComponent("review"), exported = root.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    let pins = "{\"pins\":[{\"identity\":\"fixture\",\"state\":{\"revision\":\"" + packageRevision + "\"}}],\"version\":3}"
    try Data(pins.utf8).write(to: repository.appendingPathComponent("Package.resolved"))
    try Data("let value = 1\n".utf8).write(to: repository.appendingPathComponent("App.swift"))
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", args, at: repository).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    _ = try git(["init", "-q"])
    _ = try git(["add", "."])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"])
    let base = try git(["rev-parse", "HEAD"])
    try Data("let value = 2\n".utf8).write(to: repository.appendingPathComponent("App.swift"))
    _ = try git(["add", "App.swift"])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "head"])
    let head = try git(["rev-parse", "HEAD"])
    try GitChanges.export(base: head, from: repository, into: exported)
    let receipt = try CapturedGitExport.capture(root: repository, revision: head, baseRevision: base, source: exported)
    try Data(log.utf8).write(to: root.appendingPathComponent("build.log"))
    var artifact = XcodeBuildArtifact(revision: head, context: [:], toolchain: "native sources; explicit SDK/build-seal test doubles",
        buildLogDigest: XcodeGraphCache.digest(Data(log.utf8)), buildSettingsDigest: "settings",
        productsDirectory: derived.appendingPathComponent("Build/Products").path, xctestrun: "Tests.xctestrun", products: [:])
    artifact.helperBindingBuild = .init(sourceInputs: try XcodeGraphCache.key(ArtifactFiles.sourceInputs(log: log, directory: exported)),
        inputFiles: ["SDK": "explicit unit double"], importedModules: ["Fixture": ["Swift"]],
        buildLogDigest: artifact.buildLogDigest, buildSettingsDigest: artifact.buildSettingsDigest,
        productsDigest: try XcodeGraphCache.key(artifact.products))
    artifact.helperBindingInputs = artifact.helperBindingBuild?.fingerprint
    artifact.headOnlyBuildEvidence = .init(buildLogDigest: artifact.buildLogDigest, buildSettingsDigest: artifact.buildSettingsDigest,
        documentation: [], gitExport: receipt)
    let manifest = try JSONSerialization.data(withJSONObject: ["revision": head, "files": ArtifactFiles.manifest(at: exported)])
    try manifest.write(to: root.appendingPathComponent("source-export.json"))
    try FileManager.default.createDirectory(at: root.appendingPathComponent("SILCapture"), withIntermediateDirectories: true)
    let seal: [String: Any] = ["schemaVersion": 1, "root": exported.path, "revision": head, "toolchain": artifact.toolchain,
        "buildLogDigest": artifact.buildLogDigest, "buildSettingsDigest": artifact.buildSettingsDigest,
        "products": artifact.products, "manifests": [:], "inventory": [:], "sourceExportDigest": XcodeGraphCache.digest(manifest)]
    try JSONSerialization.data(withJSONObject: seal).write(to: root.appendingPathComponent("SILCapture/build.json"))
    let review = try TestingReviewFiles(root: repository, base: XcodeBaseSourceCache(root: repository, base: base), artifact: artifact)
    let source = XcodeHeadOnlySources(base: [:], mappings: nil, reviewFiles: review)
    var current = XcodeTestGraph(targets: [], tests: [])
    current.buildArtifact = artifact
    try ClosedRuntimePackageInputs.verify(modules: ["Fixture"], current: current, source: source)
    for mutation in ["missing-binding", "stale-binding", "source-seal", "log-seal", "export-seal", "revision", "missing-review", "review-failure"] {
        var candidate = current, old = source
        let originalManifest = try Data(contentsOf: root.appendingPathComponent("source-export.json"))
        defer { try? originalManifest.write(to: root.appendingPathComponent("source-export.json")) }
        switch mutation {
        case "missing-binding": candidate.buildArtifact?.helperBindingBuild = nil
        case "stale-binding": candidate.buildArtifact?.helperBindingInputs = "another build"
        case "source-seal":
            candidate.buildArtifact?.helperBindingBuild?.sourceInputs = "another source inventory"
            let fingerprint = candidate.buildArtifact?.helperBindingBuild?.fingerprint
            candidate.buildArtifact?.helperBindingInputs = fingerprint
        case "log-seal": candidate.buildArtifact?.buildLogDigest = "another log"
        case "export-seal": try Data("{}".utf8).write(to: root.appendingPathComponent("source-export.json"))
        case "revision": candidate.buildArtifact?.revision = base
        case "missing-review": old.reviewFiles = nil
        default: old.reviewFailure = "Unverified export"
        }
        #expect(throws: (any Error).self, "\(mutation)") {
            try ClosedRuntimePackageInputs.verify(modules: ["Fixture"], current: candidate, source: old)
        }
    }
}

@Test func closedRuntimePackageResolutionRequiresUnchangedRegularGitAndExportBytes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("closed-pins-" + UUID().uuidString)
        .standardizedFileURL.resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let resolution = #"{"pins":[{"identity":"fixture","state":{"revision":"0123456789012345678901234567890123456789"}}],"version":3}"#
    try Data(resolution.utf8).write(to: root.appendingPathComponent("Package.resolved"))
    try Data("let value = 1\n".utf8).write(to: root.appendingPathComponent("App.swift"))
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    _ = try git(["init", "-q"])
    _ = try git(["add", "."])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"])
    let base = try git(["rev-parse", "HEAD"])
    try Data("let value = 2\n".utf8).write(to: root.appendingPathComponent("App.swift"))
    _ = try git(["add", "App.swift"])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "head"])
    let head = try git(["rev-parse", "HEAD"]), exported = root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: root, into: exported)
    let receipt = try CapturedGitExport.capture(root: root, revision: head, baseRevision: base, source: exported)
    var artifact = XcodeBuildArtifact(revision: head, context: [:], toolchain: "Git fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Tests.xctestrun", products: [:])
    artifact.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [], gitExport: receipt)
    let review = try TestingReviewFiles(root: root, base: XcodeBaseSourceCache(root: root, base: base), artifact: artifact)
    let files = try ArtifactFiles.manifest(at: exported)
    #expect(try ClosedRuntimePackageInputs.verifiedPins(root: exported, exported: files, review: review) == ["fixture": ["0123456789012345678901234567890123456789"]])
    var wrong = files; wrong["Package.resolved"] = "different"
    #expect(throws: (any Error).self) { try ClosedRuntimePackageInputs.verifiedPins(root: exported, exported: wrong, review: review) }
    #expect(throws: (any Error).self) { try ClosedRuntimePackageInputs.verifiedPins(root: exported, exported: [:], review: review) }
    try Data((resolution + "\n").utf8).write(to: exported.appendingPathComponent("Package.resolved"))
    #expect(throws: (any Error).self) { try ClosedRuntimePackageInputs.verifiedPins(root: exported, exported: files, review: review) }
    try FileManager.default.removeItem(at: exported.appendingPathComponent("Package.resolved"))
    try FileManager.default.createSymbolicLink(at: exported.appendingPathComponent("Package.resolved"), withDestinationURL: root.appendingPathComponent("Package.resolved"))
    #expect(throws: (any Error).self) { try ClosedRuntimePackageInputs.verifiedPins(root: exported, exported: files, review: review) }
    try Data(resolution.replacingOccurrences(of: "0123456789", with: "abcdef0123").utf8).write(to: root.appendingPathComponent("Package.resolved"))
    _ = try git(["add", "Package.resolved"])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "changed pin"])
    artifact.revision = try git(["rev-parse", "HEAD"])
    let changedExport = root.appendingPathComponent("changed-export")
    try GitChanges.export(base: artifact.revision, from: root, into: changedExport)
    artifact.headOnlyBuildEvidence?.gitExport = try CapturedGitExport.capture(root: root, revision: artifact.revision, baseRevision: base, source: changedExport)
    let changed = try TestingReviewFiles(root: root, base: XcodeBaseSourceCache(root: root, base: base), artifact: artifact)
    #expect(throws: (any Error).self) { try ClosedRuntimePackageInputs.verifiedPins(root: changedExport,
        exported: ArtifactFiles.manifest(at: changedExport), review: changed) }
}
