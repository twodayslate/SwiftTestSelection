// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["version", "policy", "absolute", "parent", "empty-component", "glob", "source", "markdown", "duplicate", "consumers", "selector", "consumer-source", "rationale"])
func testFileInputContractsRejectAmbiguousConfiguration(failure: String) throws {
    var mapping = UIFeatureMappings(version: 3, features: [], runtimeDependencyPolicy: .declared)
    mapping.testFileInputs = [.init(path: "References/title.png", access: .testCaseReference,
        consumers: ["Tests/Pictures/title()": "Pictures.swift"], rationale: "Only this case reads the reference; no compilation, startup, discovery or shared-state readers.")]
    switch failure {
    case "version": mapping.version = 2
    case "policy": mapping.runtimeDependencyPolicy = .conservative
    case "absolute": mapping.testFileInputs?[0].path = "/References/title.png"
    case "parent": mapping.testFileInputs?[0].path = "References/../title.png"
    case "empty-component": mapping.testFileInputs?[0].path = "References//title.png"
    case "glob": mapping.testFileInputs?[0].path = "References/*.png"
    case "source": mapping.testFileInputs?[0].path = "Pictures.swift"
    case "markdown": mapping.testFileInputs?[0].path = "AGENTS.md"
    case "duplicate":
        var duplicate = try #require(mapping.testFileInputs?.first)
        duplicate.path = "references/TITLE.png"
        mapping.testFileInputs?.append(duplicate)
    case "consumers": mapping.testFileInputs?[0].consumers = [:]
    case "selector": mapping.testFileInputs?[0].consumers = ["Tests/Pictures": "Pictures.swift"]
    case "consumer-source": mapping.testFileInputs?[0].consumers = ["Tests/Pictures/title()": "../Pictures.swift"]
    default: mapping.testFileInputs?[0].rationale = " \n"
    }
    #expect(throws: (any Error).self) { try mapping.validate() }
}

@Test func nativeCaseReferenceContractsSelectAllDeclaredReadersAndPreserveIndependentScopes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("case-file-inputs-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Reference.png", sourcePath = "Pictures.swift"
    let tests = ["Pictures/Pictures/first()", "Pictures/Pictures/second()", "Pictures/Pictures/independent()"]
    let code = """
        import Foundation
        import Testing
        struct Pictures {
            @Test func first() throws {
                let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Reference.png")
                #expect(try Data(contentsOf: file) == Data([0x89, 0x50, 0x4e, 0x47, 0, 1]))
            }
            @Test func second() throws {
                let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Reference.png")
                #expect(try Data(contentsOf: file).count == 6)
            }
            @Test func independent() { #expect(2 + 2 == 4) }
        }
        """
    var mapping = UIFeatureMappings(version: 3, features: [], runtimeDependencyPolicy: .declared, ignoredDocumentation: ["**.md"])
    mapping.testFileInputs = [.init(path: path, access: .testCaseReference,
        consumers: [tests[0]: sourcePath, tests[1]: sourcePath], rationale: "Both named cases read the reference independently. The other case and all process/build/discovery code do not read or publish it.")]
    try mapping.validate()
    let compiler = URL(fileURLWithPath: try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines))
    let plugins = compiler.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing").path
    var current = try boundaryGraph([sourcePath: code], tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins], module: "Pictures", target: "Pictures", allowTestDiagnostics: true)
    // The source, emitted SIL, registrations, bundle and executable are native.
    // Only XCBuild's resource/build seals below are explicit test doubles.
    current.targets[0].productType = "com.apple.product-type.bundle.unit-test"
    current.mappings = mapping
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    _ = try git(["init", "-q"])
    func commit(_ paths: [String]) throws -> String {
        // git rm/mv already staged absent old paths. Do not feed their removed
        // names back to git add or include the untracked native build products.
        let existing = paths.filter { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
        if !existing.isEmpty { _ = try git(["add", "--"] + existing) }
        _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "case references"])
        return try git(["rev-parse", "HEAD"])
    }
    try JSONEncoder().encode(mapping).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    // Real repositories also contain Swift package manifests and maintenance
    // tools that are not compiler inputs of the test build.
    try Data("func maintenance() { print(\"not a test input\") }\n".utf8).write(to: root.appendingPathComponent("Maintenance.swift"))
    try Data([0x89, 0x50, 0x4e, 0x47, 0]).write(to: root.appendingPathComponent(path))
    let base = try commit([sourcePath, path, ".swift-test-selection.json", "Maintenance.swift"])
    try Data([0x89, 0x50, 0x4e, 0x47, 0, 1]).write(to: root.appendingPathComponent(path))
    let head = try commit([path])
    let exported = root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: root, into: exported)
    let receipt = try CapturedGitExport.capture(root: root, revision: head, baseRevision: base, source: exported)
    current.buildArtifact = .init(revision: head, context: [:], toolchain: "native fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Fixture.xctestrun", products: [:])
    current.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [],
        gitExport: receipt, resourceInputs: [], hasOnlySystemClangInputs: true)
    let changes = try GitChanges.readComparison(base: base, head: head, at: root)
    #expect(changes.count == 1 && changes[0].requiresFallback)
    #expect(changes[0].oldRegions.isEmpty && changes[0].newRegions.isEmpty)
    let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: root, mappingPath: ".swift-test-selection.json")
    #expect(source.unownedBaseSources.keys.sorted() == ["Maintenance.swift"])
    func select(_ candidate: XcodeTestGraph, old: XcodeHeadOnlySources? = nil, buildFailure: String? = nil) -> ImpactReport {
        XcodeHeadOnlySelector.select(current: candidate, source: old ?? source, changes: changes, baseRevision: base, buildEvidenceFailure: buildFailure)
    }
    let selected = select(current)
    #expect(selected.selectedTests == Array(tests.prefix(2)))
    #expect(selected.diagnostics.isEmpty, "\(selected.diagnostics.map { $0.code + ": " + $0.message })")
    #expect(selected.testFileInputDecisions?.map(\.status) == ["validated"])
    let archived = try JSONDecoder().decode(ImpactReport.self, from: JSONEncoder().encode(selected))
    #expect(archived.testFileInputDecisions == selected.testFileInputDecisions)
    let archivedMapping = try JSONDecoder().decode(UIFeatureMappings.self, from: JSONEncoder().encode(mapping))
    #expect(archivedMapping.testFileInputs == mapping.testFileInputs)
    #expect(MappingMaintenance.inspect(current).configurationValid == true)
    let generated = try referenceGraphWithAssetScaffolding(current, root: root)
    #expect(select(generated).selectedTests == Array(tests.prefix(2)))
    #expect(select(generated).testFileInputDecisions?.map(\.status) == ["validated"])
    var customGenerator = generated
    customGenerator.generatedSourceBoundaries?["Pictures"]?[0].generatorInputs?["generator"] = "custom-script"
    #expect(select(customGenerator).selectedTests == tests.sorted())
    #expect(select(customGenerator).testFileInputDecisions?.map(\.status) == ["unproven"])
    let scoped = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "none", paths: []), .init(name: "reference", paths: [path])]), changes: changes,
        baseRevision: base, headRevision: head, root: root, mappingPath: ".swift-test-selection.json", documentation: [], buildEvidenceFailure: nil)
    #expect(scoped.first { $0.scope.name == "none" }?.report.selectedTests == [])
    #expect(scoped.first { $0.scope.name == "none" }?.report.testFileInputDecisions == nil)
    #expect(scoped.first { $0.scope.name == "reference" }?.report.selectedTests == Array(tests.prefix(2)))

    for failure in ["missing-contract", "changed-contract", "wrong-source", "unknown-consumer", "changed-bytes", "missing-source", "missing-root", "unknown-diagnostic", "generated", "roles", "missing-export", "resource", "resource-directory", "resource-case", "resource-coverage", "clang", "old-audit", "uncertain-build", "build-failure", "stale-base", "omitted-code"] {
        var candidate = current, old = source
        switch failure {
        case "missing-contract": old.mappings?.testFileInputs = nil
        case "changed-contract": old.mappings?.testFileInputs?[0].rationale += " changed"
        case "wrong-source":
            candidate.mappings?.testFileInputs?[0].consumers[tests[0]] = "Other.swift"
            old.mappings = candidate.mappings
            #expect(MappingMaintenance.inspect(candidate).configurationValid == false)
        case "unknown-consumer":
            candidate.mappings?.testFileInputs?[0].consumers["Pictures/Pictures/missing()"] = sourcePath
            old.mappings = candidate.mappings
            #expect(MappingMaintenance.inspect(candidate).configurationValid == false)
        case "changed-bytes": candidate.sources["Pictures:" + sourcePath]?.sourceBlobIDs = ["different"]
        case "missing-source": candidate.sources.removeValue(forKey: "Pictures:" + sourcePath)
        case "missing-root": candidate.dependencies?.tests[tests[2]] = []
        case "unknown-diagnostic": candidate.dependencies?.testDiagnostics[tests[2], default: []].append("Unknown lifecycle")
        case "generated": candidate.unsupportedSourceInputs = ["Pictures": ["Unknown generated source"]]
        case "roles": candidate.unresolvedProductRoles = ["Pictures": "Unknown product"]
        case "missing-export": candidate.buildArtifact?.headOnlyBuildEvidence?.gitExport = nil
        case "resource": candidate.buildArtifact?.headOnlyBuildEvidence?.resourceInputs = [path]
        case "resource-directory": candidate.buildArtifact?.headOnlyBuildEvidence?.resourceInputs = ["."]
        case "resource-case": candidate.buildArtifact?.headOnlyBuildEvidence?.resourceInputs = [path.uppercased()]
        case "resource-coverage": candidate.buildArtifact?.headOnlyBuildEvidence?.resourceCoverage = .nativeCompilation
        case "clang": candidate.buildArtifact?.headOnlyBuildEvidence?.hasOnlySystemClangInputs = false
        case "old-audit": candidate.buildArtifact?.headOnlyBuildEvidence?.version = 1
        case "uncertain-build": candidate.buildArtifact?.headOnlyBuildEvidence?.uncertainty = "Unknown task"
        case "stale-base": break
        case "omitted-code":
            // A filtered reference query cannot hide a changed reader elsewhere
            // in the complete comparison, even if the reference contract agrees.
            try Data((code + "\nfunc addedReader() {}\n").utf8).write(to: root.appendingPathComponent(sourcePath))
            let changed = try commit([sourcePath])
            candidate.buildArtifact?.revision = changed
            old = try XcodeHeadOnlySources.read(current: candidate, changes: changes, base: base, root: root,
                mappingPath: ".swift-test-selection.json", allowHistoricalCallerProofs: false)
        default: break
        }
        let report = failure == "stale-base"
            ? XcodeHeadOnlySelector.select(current: candidate, source: old, changes: changes, baseRevision: "stale")
            : select(candidate, old: old, buildFailure: failure == "build-failure" ? "Missing build inputs" : nil)
        #expect(report.selectedTests == tests.sorted(), "\(failure): \(report.diagnostics.map(\.code))")
        #expect(report.testFileInputDecisions?.allSatisfy { $0.status == "unproven" } == true, "\(failure)")
    }
    _ = try git(["reset", "--hard", head])
    for scenario in ["deleted", "moved", "symlink", "added", "build-input", "uncompiled-source", "documentation"] {
        _ = try git(["reset", "--hard", head])
        var starting = head, candidate = current
        switch scenario {
        case "deleted": _ = try git(["rm", path])
        case "moved": _ = try git(["mv", path, "Renamed.png"])
        case "symlink":
            try FileManager.default.removeItem(at: root.appendingPathComponent(path))
            try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(path).path, withDestinationPath: sourcePath)
        case "added":
            _ = try git(["rm", path])
            starting = try commit([path])
            try Data([0x89, 0x50, 0x4e, 0x47, 0, 1]).write(to: root.appendingPathComponent(path))
        case "build-input":
            try Data("changed setting".utf8).write(to: root.appendingPathComponent("Build.xcconfig"))
            try Data([0x89, 0x50, 0x4e, 0x47, 0, 2]).write(to: root.appendingPathComponent(path))
        case "uncompiled-source":
            try Data("func maintenance() { print(\"changed input\") }\n".utf8).write(to: root.appendingPathComponent("Maintenance.swift"))
            try Data([0x89, 0x50, 0x4e, 0x47, 0, 2]).write(to: root.appendingPathComponent(path))
        default:
            try Data("Reviewed documentation\n".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
            try Data([0x89, 0x50, 0x4e, 0x47, 0, 2]).write(to: root.appendingPathComponent(path))
        }
        let revision = try commit(scenario == "moved" ? [path, "Renamed.png"] : scenario == "documentation" ? [path, "AGENTS.md"] : scenario == "build-input" ? [path, "Build.xcconfig"] : scenario == "uncompiled-source" ? [path, "Maintenance.swift"] : [path])
        let export = root.appendingPathComponent("export-" + scenario)
        try GitChanges.export(base: revision, from: root, into: export)
        let receipt = try CapturedGitExport.capture(root: root, revision: revision, baseRevision: starting, source: export)
        candidate.buildArtifact?.revision = revision
        candidate.buildArtifact?.headOnlyBuildEvidence?.gitExport = receipt
        candidate.buildArtifact?.headOnlyBuildEvidence?.documentation = scenario == "documentation" ? ["AGENTS.md"] : []
        let actual = try GitChanges.readComparison(base: starting, head: revision, at: root)
        let old = try XcodeHeadOnlySources.read(current: candidate, changes: actual, base: starting, root: root, mappingPath: ".swift-test-selection.json")
        // An empty scope must not acquire the primary comparison's candidates.
        let scopes = try XcodeHeadOnlySelector.scopedReports(current: candidate,
            requests: .init(scopes: [.init(name: "none", paths: []), .init(name: "reference", paths: [path])]), changes: actual,
            baseRevision: starting, headRevision: revision, root: root, mappingPath: ".swift-test-selection.json",
            documentation: scenario == "documentation" ? ["AGENTS.md"] : [], buildEvidenceFailure: nil)
        let reference = try #require(scopes.first { $0.scope.name == "reference" }?.report)
        if scenario == "documentation" {
            #expect(reference.selectedTests == Array(tests.prefix(2)))
            #expect(reference.testFileInputDecisions?.map(\.status) == ["validated"])
            let report = XcodeHeadOnlySelector.select(current: candidate, source: old, changes: actual, baseRevision: starting, documentation: ["AGENTS.md"])
            #expect(report.selectedTests == Array(tests.prefix(2)))
            #expect(report.ignoredChanges == ["AGENTS.md"])
        } else {
            let report = XcodeHeadOnlySelector.select(current: candidate, source: old, changes: actual, baseRevision: starting)
            #expect(report.selectedTests == tests.sorted(), "\(scenario): \(report.diagnostics.map(\.code))")
            if scenario == "build-input" || scenario == "uncompiled-source" {
                // Even a query omitting the configuration edit cannot use the
                // complete-consumer declaration to waive historical build work.
                #expect(reference.testFileInputDecisions?.map(\.status) == ["unproven"])
            }
        }
        #expect(scopes.first { $0.scope.name == "none" }?.report.selectedTests.isEmpty == true)
    }
    _ = try git(["reset", "--hard", head])
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let main = root.appendingPathComponent("Main.swift"), executable = root.appendingPathComponent("RunPictures")
    try Data("import Foundation\nimport Testing\n@main struct Main { static func main() async { exit(await Testing.__swiftPMEntryPoint()) } }".utf8).write(to: main)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-module-name", "Pictures", "-plugin-path", plugins, "-parse-as-library",
        "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", "-L", platform + "/Developer/usr/lib",
        "-Xlinker", "-rpath", "-Xlinker", platform + "/Developer/Library/Frameworks",
        "-Xlinker", "-rpath", "-Xlinker", platform + "/Developer/usr/lib", root.appendingPathComponent(sourcePath).path, main.path, "-o", executable.path], at: root)
    let execution = try CommandRunner.run(executable.path, [], at: root)
    let log = String(decoding: execution.stdout + execution.stderr, as: UTF8.self)
    for name in ["first", "second", "independent"] { #expect(log.contains("Test " + name + "() passed"), "\(log)") }
}

private func referenceGraphWithAssetScaffolding(_ original: XcodeTestGraph, root: URL) throws -> XcodeTestGraph {
    var graph = original
    let relative = "Build/Intermediates.noindex/Pictures.build/DerivedSources/GeneratedAssetSymbols.swift"
    let file = root.appendingPathComponent("DerivedData/" + relative)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let bytes = Data(GeneratedLaunchInputs.scaffolding.utf8)
    try bytes.write(to: file)
    let inputs = ["generator": "xcode-actool-symbols-v1\ninstalled-actool"]
    let repository = ["Assets.xcassets/Contents.json": "blob"]
    // Generated build seals are explicit doubles; source/SIL/entries and Git
    // comparison remain those of the compiled native reference fixture.
    graph.generatedSourceBoundaries = ["Pictures": [.init(module: "Pictures", logicalPath: "<DerivedData>/" + relative,
        contentDigest: XcodeGraphCache.digest(bytes), generatorIdentity: try XcodeGraphCache.key(inputs),
        repositoryInputs: try XcodeGraphCache.key(repository), repositoryInputFiles: repository,
        hasPhysicalLocations: true, generatorInputs: inputs)]]
    graph.buildArtifact?.productsDirectory = root.appendingPathComponent("DerivedData/Build/Products").path
    return graph
}
