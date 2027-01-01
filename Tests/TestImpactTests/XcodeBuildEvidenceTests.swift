// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private final class EvidenceFixture {
    let folder: URL
    var root: URL { folder.appendingPathComponent("source") }
    var derived: URL { folder.appendingPathComponent("DerivedData") }
    var description: URL { derived.appendingPathComponent("Build/Intermediates.noindex/XCBuildData/session.xcbuilddata") }
    var metadata: URL { description.deletingLastPathComponent().appendingPathComponent("PIFCache/target/TARGET@v12_hash=fixture-json") }
    var list: URL { derived.appendingPathComponent("Build/Intermediates.noindex/Core.build/Core.SwiftFileList") }
    var generated: URL { derived.appendingPathComponent("Build/Intermediates.noindex/Core.build/DerivedSources/resource_bundle_accessor.swift") }
    var log: String { "Build description path: \(description.path)\n" }
    var args: [String] { ["/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc", "-module-name", "Core", "@" + list.path, "-Onone", "-g"] }
    var record: [String: Any] = ["name": "Core", "guid": "package-core", "type": "standard", "productTypeIdentifier": "org.swift.product-type.library.static",
        "buildConfigurations": [["guid": "config-id", "name": "Debug", "buildSettings": ["PRODUCT_MODULE_NAME": "Core", "GENERATE_RESOURCE_ACCESSORS": "YES", "PACKAGE_RESOURCE_BUNDLE_NAME": "Core_Core"]]]]
    var commands: [String: [String: Any]] { [
        "P0:target-Core-package-core-:Debug:SwiftDriver Compilation Core normal arm64": ["tool": "swift-driver-compilation", "inputs": [list.path], "outputs": []],
        "P2:target-Core-package-core-:Debug:WriteAuxiliaryFile " + generated.path: ["tool": "auxiliary-file", "inputs": ["<target-Core-package-core--immediate>"], "outputs": [generated.path]]
    ] }
    init(parent: URL = FileManager.default.temporaryDirectory) throws {
        folder = parent.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try write("public func value() -> Int { 42 }", to: root.appendingPathComponent("Core.swift"))
        try write("package resource settings", to: root.appendingPathComponent("Package.swift"))
        try write("resource", to: root.appendingPathComponent("Resources/value.txt"))
        try write("extension Bundle { static let module = Bundle.main }", to: generated)
        try write(root.appendingPathComponent("Core.swift").path + "\n" + generated.path, to: list)
        try save()
    }
    deinit { try? FileManager.default.removeItem(at: folder) }
    func write(_ value: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try value.write(to: file, atomically: true, encoding: .utf8)
    }
    func save(commands: [String: [String: Any]]? = nil) throws {
        try write(String(decoding: JSONSerialization.data(withJSONObject: record), as: UTF8.self), to: metadata)
        try write(String(decoding: JSONSerialization.data(withJSONObject: ["commands": commands ?? self.commands]), as: UTF8.self), to: description.appendingPathComponent("manifest.json"))
    }
    func evidence() throws -> XcodeBuildEvidence { try .init(log: log, root: root, derived: derived, captureResourceDependencies: true) }
    func boundary(arguments: [String]? = nil) throws -> GeneratedSourceBoundary {
        try evidence().boundary(file: generated, module: "Core", list: list, arguments: arguments ?? args,
            repositoryInputs: XcodeBuildEvidence.repositoryInputs(root: root, derived: derived))
    }
}

@Test func activeMetadataProvesProductionRoleWithoutGuessingFromName() throws {
    let f = try EvidenceFixture()
    let role = try f.evidence().role(module: "Core", list: f.list)
    #expect(role.targetName == "Core" && role.productType == "org.swift.product-type.library.static")
    var target = XcodeTarget(name: "Compiler module: Core", productType: "compiler-module", sourceFiles: ["Core.swift"])
    #expect(!target.hasProductionRole)
    target.recoveredRole = role
    #expect(target.hasProductionRole && !target.isTest)
    let inputs = try ArtifactFiles.sourceInputs(log: f.log + "builtin-SwiftDriver -- " + f.args.joined(separator: " "), directory: f.root)
    #expect(inputs.keys.contains { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() == f.metadata.standardizedFileURL.resolvingSymlinksInPath() }, "\(inputs.keys.sorted())")
    #expect(inputs[f.description.appendingPathComponent("manifest.json").path] != nil)
}

@Test(arguments: ["test", "unknown", "host", "module", "duplicate", "inactive", "missing", "changed"])
func recoveredRoleRejectsIncompleteOrContradictoryEvidence(scenario: String) throws {
    let f = try EvidenceFixture()
    switch scenario {
    case "test": f.record["productTypeIdentifier"] = "com.apple.product-type.bundle.unit-test"
    case "unknown": f.record["productTypeIdentifier"] = "unknown"
    case "host": f.record["buildConfigurations"] = [["buildSettings": ["TEST_HOST": "/App.app/App"]]]
    case "module": f.record["buildConfigurations"] = [["buildSettings": ["PRODUCT_MODULE_NAME": "Other"]]]
    case "inactive": f.record["guid"] = "other-build"
    default: break
    }
    try f.save()
    if scenario == "duplicate" { try FileManager.default.copyItem(at: f.metadata, to: f.metadata.deletingLastPathComponent().appendingPathComponent("stale-json")) }
    if scenario == "missing" { try FileManager.default.removeItem(at: f.metadata) }
    let evidence = try f.evidence()
    if scenario == "changed" {
        try f.write("{}", to: f.metadata)
        #expect(throws: (any Error).self) { try evidence.validate(log: f.log) }
    } else { #expect(throws: (any Error).self) { try evidence.role(module: "Core", list: f.list) } }
}

// Xcode's JSON project reader can assign the same build-file GUIDs to
// different package references on each settings query in one DerivedData.
@Test(arguments: ["permutation", "settings", "product", "reference", "order", "newID", "duplicateID",
                  "reusedID", "flags", "phase", "thirdConflict", "duplicateSnapshot"])
func packageFrameworkPIFSnapshotsRequireEquivalentEvidence(scenario: String) throws {
    let f = try EvidenceFixture()
    let ids = ["a", "b", "c", "d"].map { String(repeating: $0, count: 64) }
    func phase(_ order: [Int]) -> [String: Any] {
        let files = order.enumerated().map { index, id in
            ["targetReference": "PACKAGE-PRODUCT:Pkg.Library\(index)", "guid": ids[id]]
        }
        return ["guid": "frameworks", "type": "com.apple.buildphase.frameworks", "buildFiles": files]
    }
    func add(_ snapshot: [String: Any], named name: String) throws {
        let url = f.metadata.deletingLastPathComponent().appendingPathComponent("TARGET@v11_hash=\(name)-json")
        try JSONSerialization.data(withJSONObject: snapshot).write(to: url)
    }
    f.record["buildPhases"] = [phase([0, 1, 2])]
    if scenario == "reusedID" { f.record["otherReference"] = ids[0] }
    try f.save()
    let original = try f.boundary()
    var snapshot = f.record
    var frameworks = phase([1, 2, 0])
    var files = try #require(frameworks["buildFiles"] as? [[String: String]])
    switch scenario {
    case "settings": snapshot["buildConfigurations"] = [["buildSettings": ["OTHER_SWIFT_FLAGS": "-DNEW"]]]
    case "product": snapshot["productTypeIdentifier"] = "com.apple.product-type.app-extension"
    case "reference": files[1]["targetReference"] = "PACKAGE-PRODUCT:Other.Library"
    case "order": files.swapAt(0, 1)
    case "newID": files[1]["guid"] = ids[3]
    case "duplicateID": files[1]["guid"] = ids[1]
    case "flags": files[0]["settings"] = "optional"
    case "phase": frameworks["type"] = "com.apple.buildphase.sources"
    default: break
    }
    frameworks["buildFiles"] = files
    snapshot["buildPhases"] = [frameworks]
    try add(snapshot, named: "second")
    if scenario != "duplicateSnapshot" { snapshot["buildPhases"] = [phase([2, 0, 1])] }
    if scenario == "thirdConflict" { snapshot["buildRules"] = ["different"] }
    try add(snapshot, named: "third")
    let evidence = try f.evidence()
    if scenario == "permutation" {
        #expect(try evidence.role(module: "Core", list: f.list).targetName == "Core")
        #expect(try f.boundary() == original)
        try evidence.validate(log: f.log)
        try add(f.record, named: "second")
        #expect(throws: (any Error).self) { try evidence.validate(log: f.log) }
    } else {
        #expect(throws: (any Error).self) { try evidence.role(module: "Core", list: f.list) }
        #expect(throws: (any Error).self) { try f.boundary() }
    }
}

@Test func generatedBoundaryIsStableAcrossBuildDirectoriesAndSwiftOnlyEdits() throws {
    let a = try EvidenceFixture(), b = try EvidenceFixture()
    #expect(try a.boundary() == b.boundary())
    try b.write("// comment\npublic func value() -> Int { 43 }", to: b.root.appendingPathComponent("Core.swift"))
    #expect(try a.boundary() == b.boundary())
    try FileManager.default.moveItem(at: b.root.appendingPathComponent("Core.swift"), to: b.root.appendingPathComponent("Moved.swift"))
    #expect(try a.boundary() == b.boundary())
}

@Test(arguments: ["content", "resource", "membership", "package", "settings", "flags"])
func generatedBoundaryChangesWithItsInputs(change: String) throws {
    let f = try EvidenceFixture(), before = try f.boundary()
    switch change {
    case "content": try f.write("extension Bundle { static let module = Bundle() }", to: f.generated)
    case "resource": try f.write("new resource", to: f.root.appendingPathComponent("Resources/value.txt"))
    case "membership": try f.write("new resource", to: f.root.appendingPathComponent("Resources/new.txt"))
    case "package": try f.write("changed bundle declaration", to: f.root.appendingPathComponent("Package.swift"))
    case "settings":
        f.record["buildConfigurations"] = [["name": "Debug", "buildSettings": ["PRODUCT_MODULE_NAME": "Core", "PACKAGE_RESOURCE_BUNDLE_NAME": "Other"]]]
        try f.save()
    default: break
    }
    #expect(try before != f.boundary(arguments: change == "flags" ? f.args + ["-D", "OTHER"] : nil))
}

@Test func arbitraryGeneratedFilesAndConflictingProducersStayUnsupported() throws {
    let f = try EvidenceFixture()
    var commands = f.commands
    let key = try #require(commands.keys.first { $0.contains("WriteAuxiliaryFile") })
    commands[key]?["tool"] = "shell"
    try f.save(commands: commands)
    #expect(throws: (any Error).self) { try f.boundary() }
    commands = f.commands
    commands["another-producer"] = commands[key]
    try f.save(commands: commands)
    #expect(throws: (any Error).self) { try f.boundary() }
}

/// Optional development replay. Does not label retained inputs a fresh build.
@Test func retainedBuildEvidenceReplay() throws {
    guard let path = ProcessInfo.processInfo.environment["IMPACT_BUILD_EVIDENCE_REPLAY"] else { return }
    let directory = URL(fileURLWithPath: path), root = directory.appendingPathComponent("source"), derived = directory.appendingPathComponent("DerivedData")
    let log = try String(contentsOf: directory.appendingPathComponent("build.log"), encoding: .utf8)
    var graph = try GraphArchive.decode(Data(contentsOf: directory.appendingPathComponent("head-graph.json")))
    var unsupported: [String: [String]] = [:], generated: [String: [GeneratedSourceBoundary]] = [:], roles: [String: String] = [:]
    var diagnostics: [String] = [], classified = Set<URL>()
    graph.targets.removeAll { $0.productType == XcodeSourceOwnership.productType }
    graph.modules = graph.modules.filter { !($0.key.hasPrefix("Compiler module:")) }
    try XcodeSourceOwnership.recover(log: log, sourceRoot: root, derived: derived, activeInputs: nil,
        targets: &graph.targets, modules: &graph.modules, listOwners: [:], unsupportedInputs: &unsupported, classifiedLists: &classified,
        diagnostics: &diagnostics, evidence: XcodeBuildEvidence(log: log, root: root, derived: derived), generated: &generated, roleDiagnostics: &roles)
    print("EVIDENCE", "roles", roles, "unsupported", unsupported, "generated", generated.keys.sorted())
    #expect(diagnostics.isEmpty && roles.isEmpty && unsupported.isEmpty)
    #expect(generated["ChainOfCustodyCore"]?.count == 1)
    #expect(graph.targets.first { graph.modules[$0.name] == "ShareExtension" }?.hasProductionRole == true)
    if let document = ProcessInfo.processInfo.environment["IMPACT_EXPECT_IGNORED_DOCUMENTATION"] {
        #expect(Set(generated.keys) == Set(graph.generatedSourceBoundaries?.keys ?? [:].keys))
        for (module, boundaries) in generated {
            for boundary in boundaries {
                #expect(boundary.documentationEvidenceVersion == 3)
                #expect(boundary.documentationInputs?.contains(document) == true)
                let prior = graph.generatedSourceBoundaries?[module]?.first { $0.logicalPath == boundary.logicalPath }
                #expect(boundary.documentationInputs == prior?.documentationInputs)
            }
        }
        graph.generatedSourceBoundaries = generated
        let report = XcodeFineSelector.select(current: graph, previous: graph, changes: [.init(path: document)], baseRevision: "replayed-evidence")
        #expect(report.ignoredChanges == [document] && report.selectedTests.isEmpty)
        #expect(report.diagnostics.isEmpty)
    }
}

@Test func generatedFilePathValuesRemainSemanticAcrossDerivedDataRoots() throws {
    let a = try EvidenceFixture(), b = try EvidenceFixture()
    for f in [a, b] { try f.write("func path() -> String { #filePath }", to: f.generated) }
    #expect(try a.boundary() != b.boundary())
    for f in [a, b] { try f.write("func path() -> String { #fileID }", to: f.generated) }
    #expect(try a.boundary() == b.boundary())
}

@Test func generatedInputSealRejectsChangesDuringCapture() throws {
    let f = try EvidenceFixture(), evidence = try f.evidence(), boundary = try f.boundary()
    try evidence.validate(log: f.log, boundaries: [boundary])
    try f.write("changed", to: f.root.appendingPathComponent("Resources/value.txt"))
    #expect(throws: (any Error).self) { try evidence.validate(log: f.log, boundaries: [boundary]) }
}

@Test func generatedEvidenceNormalizesPOSIXTemporaryDirectoryAliases() throws {
    let f = try EvidenceFixture(parent: URL(fileURLWithPath: "/tmp"))
    var args = f.args
    let resolved = try #require(realpath(f.derived.path, nil))
    defer { free(resolved) }
    let physical = String(cString: resolved)
    args = args.map { $0.replacingOccurrences(of: f.derived.path, with: physical) }
    #expect(try f.boundary() == f.boundary(arguments: args))
}

private extension EvidenceFixture {
    var resourceCommands: [String: [String: Any]] {
        var tasks = commands
        tasks["source-list"] = ["tool": "auxiliary-file", "outputs": [list.path]]
        return tasks
    }
}

private let resourceSettings = Data(#"[{"buildSettings":{"DEVELOPER_DIR":"/Applications/Xcode.app/Contents/Developer"}}]"#.utf8)

private func legacyResourceArtifact(_ f: EvidenceFixture) throws -> XcodeBuildArtifact {
    let log = f.log + "builtin-SwiftDriver -- " + f.args.joined(separator: " ") + "\n"
    try f.write(log, to: f.folder.appendingPathComponent("build.log"))
    try resourceSettings.write(to: f.folder.appendingPathComponent("build-settings.json"))
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "swift",
        buildLogDigest: XcodeGraphCache.digest(Data(log.utf8)), buildSettingsDigest: XcodeGraphCache.digest(resourceSettings),
        productsDirectory: f.derived.appendingPathComponent("Build/Products").path, xctestrun: "", products: [:])
    let binding = HelperBindingBuildEvidence(sourceInputs: try XcodeGraphCache.key(ArtifactFiles.sourceInputs(log: log, directory: f.root)),
        inputFiles: ["sdk": "digest"], importedModules: ["UI": ["XCTest"]], buildLogDigest: artifact.buildLogDigest,
        buildSettingsDigest: artifact.buildSettingsDigest, productsDigest: try XcodeGraphCache.key(artifact.products))
    artifact.helperBindingBuild = binding
    artifact.helperBindingInputs = binding.fingerprint
    let export = try JSONSerialization.data(withJSONObject: ["revision": artifact.revision, "files": try ArtifactFiles.manifest(at: f.root)])
    try export.write(to: f.folder.appendingPathComponent("source-export.json"))
    let seal: [String: Any] = ["schemaVersion": 1, "revision": artifact.revision, "root": f.root.path, "toolchain": artifact.toolchain,
        "buildLogDigest": artifact.buildLogDigest, "buildSettingsDigest": artifact.buildSettingsDigest, "products": artifact.products,
        "manifests": [:], "inventory": [:], "sourceExportDigest": XcodeGraphCache.digest(export)]
    try f.write(String(decoding: JSONSerialization.data(withJSONObject: seal), as: UTF8.self), to: f.folder.appendingPathComponent("SILCapture/build.json"))
    return artifact
}

@Test func copyTasksPreserveTheirRepositoryInputsForHelperOwnership() throws {
    let f = try EvidenceFixture()
    var commands = f.resourceCommands
    commands["folder"] = ["tool": "file-copy", "inputs": ["Resources/", "<order>"], "working-directory": f.root.path]
    commands["file"] = ["tool": "file-copy", "inputs": [f.root.appendingPathComponent("Core.swift").path, f.generated.path]]
    commands["catalog"] = ["tool": "shell", "inputs": ["Images.xcassets/"], "args": ["/Applications/Xcode.app/Contents/Developer/usr/bin/actool"]]
    commands["processor"] = ["tool": "other-resource-processor", "inputs": ["Other.data/"]]
    try f.save(commands: commands)
    var proof = HeadOnlyBuildEvidence(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [],
        resourceInputs: try f.evidence().resourceInputs(settings: resourceSettings)?.paths, hasOnlySystemClangInputs: true)
    #expect(proof.resourceInputs == ["Core.swift", "Images.xcassets", "Other.data", "Resources"])
    for file in ["Core.swift", "resources/\u{0301}Fixture.swift", "Images.xcassets/Fixture.dataset/Helper.swift", "Other.data/Helper.swift"] {
        #expect(proof.resourceValidationFailure(for: [file])?.contains(file) == true)
    }
    #expect(proof.resourceValidationFailure(for: ["ResourcesTests/UI.swift"]) == nil)
    let artifact = try legacyResourceArtifact(f)
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(artifact)?.paths == proof.resourceInputs)
    try f.save()
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(artifact)?.paths == nil)
    commands["opaque"] = ["tool": "file-copy", "inputs": ["<order>"]]
    try f.save(commands: commands)
    proof.resourceInputs = try f.evidence().resourceInputs(settings: resourceSettings)?.paths
    #expect(proof.resourceValidationFailure(for: ["UI.swift"]) != nil)
}

@Test func externalResourceAliasKeepsFallbackAcrossReplay() throws {
    let f = try EvidenceFixture(), fm = FileManager.default
    let alias = f.folder.appendingPathComponent("shared")
    try fm.createSymbolicLink(at: alias, withDestinationURL: f.root)
    var commands = f.resourceCommands
    commands["resource"] = ["tool": "file-copy", "inputs": [alias.appendingPathComponent("Core.swift").path]]
    try f.save(commands: commands)
    let artifact = try legacyResourceArtifact(f)
    #expect(try f.evidence().resourceInputs(settings: resourceSettings)?.paths == nil)
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(artifact)?.paths == nil)
    try fm.removeItem(at: alias)
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(artifact)?.paths == nil)
    try f.write("unrelated", to: alias.appendingPathComponent("Core.swift"))
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(artifact)?.paths == nil)
}

@Test func directoryResourcesUseTheExportedSymlinkInventory() throws {
    let f = try EvidenceFixture(), fm = FileManager.default
    let link = f.root.appendingPathComponent("Resources/linked")
    try fm.createSymbolicLink(at: link, withDestinationURL: f.root.appendingPathComponent("Core.swift"))
    var commands = f.resourceCommands
    commands["catalog"] = ["tool": "resource-processor", "inputs": ["Resources"]]
    try f.save(commands: commands)
    let artifact = try legacyResourceArtifact(f)
    #expect(try f.evidence().resourceInputs(settings: resourceSettings)?.paths == nil)
    try fm.removeItem(at: link)
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(artifact)?.paths == nil)
    #expect(try f.evidence().resourceInputs(settings: resourceSettings)?.paths == ["Resources"])
}

@Test func swiftBuildPrerequisitesDoNotHideASecondContentConsumer() throws {
    let f = try EvidenceFixture(), file = f.root.appendingPathComponent("Core.swift").path
    var commands = f.resourceCommands
    commands["compile"] = ["tool": "swift-driver-compilation", "inputs": [file]]
    commands["requirements"] = ["tool": "swift-driver-compilation-requirement", "inputs": [file]]
    commands["sign"] = ["tool": "code-sign-task", "inputs": [file + "/"]]
    commands["metadata"] = ["tool": "shell", "inputs": [file],
        "args": ["/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/appintentsmetadataprocessor"]]
    try f.save(commands: commands)
    #expect(try f.evidence().resourceInputs(settings: resourceSettings)?.paths == [])
    commands["processor"] = ["tool": "shell", "inputs": [file], "args": ["/other/appintentsmetadataprocessor"]]
    try f.save(commands: commands)
    #expect(try f.evidence().resourceInputs(settings: resourceSettings)?.paths == ["Core.swift"])
}

@Test func swiftClangImporterRequiresSystemModulesAndNoInjectedHeader() throws {
    let developer = "/Xcode/Contents/Developer"
    let compiler = developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    let sdk = developer + "/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk"
    let map = sdk + "/System/Library/Frameworks/Foundation.framework/Modules/module.modulemap"
    let clang: [String: Any] = ["moduleName": "Foundation", "clangModuleMapPath": map, "clangModulePath": "/build/Foundation.pcm"]
    func allows(_ arguments: [String], _ entry: [String: Any]) -> Bool {
        XcodeResourceInputs.systemClangRoots(compiler: compiler, arguments: ["-sdk", sdk] + arguments,
            imports: [entry], derived: URL(fileURLWithPath: "/derived")) != nil
    }
    #expect(allows([], clang))
    #expect(allows([], ["moduleName": "SwiftProject", "modulePath": "/build/SwiftProject.swiftmodule"]))
    for flag in ["-import-objc-header", "-import-bridging-header", "-internal-import-bridging-header", "-import-pch", "-internal-import-pch"] {
        #expect(!allows([flag, "/project/Bridge"], clang))
    }
    #expect(allows(["-include-spi-symbols"], clang))
    #expect(allows(["-Xfrontend", "-include-spi-symbols"], clang))
    #expect(!allows(["-Xfrontend", "-import-objc-header", "-Xfrontend", "/project/Bridge.h"], clang))
    #expect(!allows(["-Xcc", "-include", "-Xcc", "/project/Forced.h"], clang))
    #expect(!allows(["-Xcc", "-include/project/Forced.h"], clang))
    #expect(!allows(["-Xcc", "--include=/project/Forced.h"], clang))
    #expect(!allows(["-Xcc", "--include/project/Forced.h"], clang))
    #expect(!allows(["-Xcc", "--include-directory=/project/Headers"], clang))
    #expect(allows(["-Xcc", "--include-directory=" + sdk + "/usr/include"], clang))
    #expect(!allows(["-Xcc", "-include-pch", "-Xcc", "/project/Forced.pch"], clang))
    #expect(!allows(["-Xcc", "-fmodule-map-file=/project/module.modulemap"], clang))
    #expect(!allows(["-Xcc", "-Wp,-include,/project/Forced.h"], clang))
    #expect(!allows(["-Xcc", "-Wp,@/project/preprocessor.rsp"], clang))
    #expect(!allows(["-Xfrontend", "-Xcc", "-Xfrontend", "-include/project/Forced.h"], clang))
    #expect(!allows(["-vfsoverlay", "/project/overlay.yaml"], clang))
    #expect(!allows(["-Xcc", "-isystem", "-Xcc", "/project/headers"], clang))
    #expect(allows(["-I/derived/Build/Products/Debug/include"], clang))
    let literalDefinitions = [["-DFEATURE"], ["-D", "DEBUG=1"], ["-DEMPTY="], ["-DCOUNT=0xffUL"],
        ["--define-macro=OFFSET=-1"], ["--define-macro", "COUNT=2"],
        ["-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG"]]
    for definitions in literalDefinitions {
        #expect(allows(definitions.flatMap { ["-Xcc", $0] }, clang))
        #expect(allows(["-Xcc", "-Wp," + definitions.joined(separator: ",")], clang))
    }
    let unsupportedDefinitions = [["-DVALUE(x)=x"], ["-D", "ALIAS=OTHER"], ["-DTEXT=\"fixture\""],
        ["--define-macro=ALIAS=OTHER"], ["--define-macro", "VALUE(x)=1"],
        ["-DINVALID-NAME=1"], ["-DCOUNT=(1)"], ["-D"], ["--define-macro"]]
    for definitions in unsupportedDefinitions {
        #expect(!allows(definitions.flatMap { ["-Xcc", $0] }, clang))
        #expect(!allows(["-Xcc", "-Wp," + definitions.joined(separator: ",")], clang))
    }
    #expect(!allows(["-Xfrontend", "-Xcc", "-Xfrontend", "-DVALUE(x)=x"], clang))
    #expect(!allows([], clang.merging(["isBridgingHeaderDependency": true]) { _, new in new }))
    #expect(!allows([], clang.merging(["clangModuleMapPath": "/project/EmbeddedBytes/module.modulemap"]) { _, new in new }))
    #expect(!allows([], ["moduleName": "Unverified", "clangModulePath": "/build/Unverified.pcm"]))

    var proof = HeadOnlyBuildEvidence(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [], resourceInputs: [])
    for evidence: Bool? in [false, nil, true] {
        proof.hasOnlySystemClangInputs = evidence
        let data = try JSONEncoder().encode(proof)
        let saved = try JSONDecoder().decode(HeadOnlyBuildEvidence.self, from: data)
        #expect((saved.resourceValidationFailure(for: ["Reviewed.swift"]) == nil) == (evidence == true))
    }
    for version in 5..<HeadOnlyBuildEvidence.currentVersion {
        proof.version = version
        proof.hasOnlySystemClangInputs = true
        #expect(proof.resourceValidationFailure(for: ["Reviewed.swift"]) != nil)
    }
}

@Test func emptyClangDriverOverlayCannotRedirectHeadersOrHideRealFiles() throws {
    let f = try EvidenceFixture()
    let developer = "/Xcode/Contents/Developer"
    let sdk = developer + "/Platforms/iPhoneSimulator.platform/Developer/SDKs/Test.sdk"
    let compiler = developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    let overlay = f.derived.appendingPathComponent("Build/Intermediates.noindex/all-product-headers.yaml")
    let entry: [String: Any] = ["moduleName": "Swift", "modulePath": "/build/Swift.swiftmodule"]
    func allows(_ path: URL) -> Bool {
        XcodeResourceInputs.systemClangRoots(compiler: compiler,
            arguments: ["-sdk", sdk, "-Xcc", "-ivfsoverlay", "-Xcc", path.path], imports: [entry], derived: f.derived) != nil
    }
    for contents in [#"{"version":0,"roots":[]}"#, #"{"case-sensitive":"false","roots":[],"version":0}"#] {
        try f.write(contents, to: overlay)
        #expect(allows(overlay))
    }
    for contents in [#"{"version":false,"roots":[]}"#, #"{"version":1,"roots":[]}"#,
                     #"{"version":0,"roots":[],"fallthrough":false}"#,
                     #"{"version":0,"roots":[{"type":"file","name":"/sdk/Header.h","external-contents":"/project/Header.h"}]}"#,
                     #"{"version":0,"roots":[],"case-sensitive":"invalid"}"#, ""] {
        try f.write(contents, to: overlay)
        #expect(!allows(overlay))
    }
    try FileManager.default.removeItem(at: overlay)
    #expect(!allows(overlay))
    let repositoryOverlay = f.root.appendingPathComponent("Overlay.md")
    try f.write(#"{"version":0,"roots":[]}"#, to: repositoryOverlay)
    #expect(!allows(repositoryOverlay))
    try FileManager.default.createSymbolicLink(at: overlay, withDestinationURL: repositoryOverlay)
    #expect(!allows(overlay))
}

#if os(macOS)
@Test func clangSDKTraversalMustStayInsideAuthenticatedRoots() throws {
    let f = try EvidenceFixture()
    let canonical = try #require(realpath(f.folder.path, nil))
    let folder = URL(fileURLWithPath: String(cString: canonical))
    free(canonical)
    let developer = folder.appendingPathComponent("Developer")
    let platform = developer.appendingPathComponent("Platforms/iPhoneSimulator.platform/Developer")
    let roots = XcodeResourceInputs.ClangSystemRoots(compilerDeveloper: developer.path,
        developer: developer.path, platform: platform.path + "/")
    let framework = platform.appendingPathComponent("SDKs/Simulator.sdk/System/Library/Frameworks/Accelerate.framework")
    let headers = framework.appendingPathComponent("Headers")
    try FileManager.default.createDirectory(at: headers, withIntermediateDirectories: true)
    let sibling = framework.appendingPathComponent("Frameworks/vecLib.framework/Headers/vecLib.h")
    try f.write("SDK header", to: sibling)
    #expect(roots.containsTraversal(headers.path + "/../Frameworks/vecLib.framework/Headers/vecLib.h"))
    #expect(!roots.containsTraversal(headers.path + "/missing/../Header.h"))

    let external = folder.appendingPathComponent("project")
    try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
    let projectAlias = external.appendingPathComponent("sdk")
    try FileManager.default.createSymbolicLink(at: projectAlias, withDestinationURL: framework)
    #expect(!roots.containsTraversal(projectAlias.path + "/Headers/../Frameworks/vecLib.framework/Headers/vecLib.h"))
    // The final file resolves into the SDK, but the traversal first visits
    // project-controlled storage. Its current symlink cannot authenticate it.
    let escape = headers.appendingPathComponent("escape")
    try FileManager.default.createSymbolicLink(at: escape, withDestinationURL: external)
    let returning = external.appendingPathComponent("return")
    try FileManager.default.createSymbolicLink(at: returning, withDestinationURL: headers)
    let reentry = escape.path + "/return/../Frameworks/vecLib.framework/Headers/vecLib.h"
    let returned = try #require(realpath(reentry, nil))
    #expect(roots.contains(String(cString: returned)))
    free(returned)
    #expect(!roots.containsTraversal(reentry))
    #expect(!roots.containsTraversal(platform.path + "/../../../../Developer/Platforms/iPhoneSimulator.platform/Developer"))
}

@Test func clangImporterVerifiesTheHeadersInEachCompiledModule() throws {
    let f = try EvidenceFixture()
    let developer = f.folder.appendingPathComponent("Xcode.app/Contents/Developer")
    let sdk = developer.appendingPathComponent("Platforms/iPhoneSimulator.platform/Developer/SDKs/Test.sdk")
    let compiler = developer.appendingPathComponent("Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc")
    let map = sdk.appendingPathComponent("module.modulemap"), header = sdk.appendingPathComponent("Reviewed.h")
    let projectHeader = f.root.appendingPathComponent("Configuration.h")
    try FileManager.default.createDirectory(at: compiler.deletingLastPathComponent(), withIntermediateDirectories: true)
    let clang = compiler.deletingLastPathComponent().appendingPathComponent("clang")
    let realClang = try CommandRunner.run("/usr/bin/xcrun", ["--find", "clang"], at: f.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    try FileManager.default.createSymbolicLink(atPath: clang.path, withDestinationPath: realClang)
    try f.write("module Reviewed [system] { header \"Reviewed.h\" export * }", to: map)
    try f.write("#ifdef CONFIG_HEADER\n#include CONFIG_HEADER\n#endif\nint reviewed(void);", to: header)
    try f.write("typedef int ConfigValue;", to: projectHeader)

    func compile(_ name: String, options: [String] = []) throws -> URL {
        let module = f.derived.appendingPathComponent(name + ".pcm")
        let command = ["clang", "-cc1", "-emit-module", "-fmodules", "-fmodule-name=Reviewed", "-x", "c"]
        _ = try CommandRunner.run("/usr/bin/xcrun", command + options + ["-o", module.path, map.path], at: f.root)
        return module
    }
    func verified(_ module: URL, driverOptions: [String] = [], dependencies: [[String: Any]] = []) -> Bool {
        let importer = XcodeResourceInputs.ClangImporter(derived: f.derived)
        importer.record(compiler.path, ["-sdk", sdk.path] + driverOptions, [
            ["moduleName": "Reviewed", "clangModulePath": module.path, "clangModuleMapPath": map.path]
        ] + dependencies)
        return importer.onlySystemInputs
    }
    let stock = try compile("stock")
    let configured = try compile("configured", options: ["-DCONFIG_HEADER=\"" + projectHeader.path + "\""])
    let overlay = f.root.appendingPathComponent("headers.json")
    let vfs: [String: Any] = ["version": 0, "use-external-names": false, "roots": [
        ["type": "file", "name": header.path, "external-contents": projectHeader.path]
    ]]
    try JSONSerialization.data(withJSONObject: vfs).write(to: overlay)
    let redirected = try compile("redirected", options: ["-ivfsoverlay", overlay.path])
    #expect(verified(stock))
    #expect(!verified(configured))
    #expect(!verified(redirected))
    let mapping = header.path + ";" + projectHeader.path
    let remapped = try compile("remapped", options: ["-remap-file", mapping])
    #expect(!verified(remapped, driverOptions: ["-Xcc", "-Wp,-remap-file," + mapping]))
    #expect(!verified(remapped, driverOptions: ["-Xcc", "-Xpreprocessor", "-Xcc", "-remap-file",
                                               "-Xcc", "-Xpreprocessor", "-Xcc", mapping]))
    let otherMap = sdk.appendingPathComponent("other.modulemap")
    let other = f.derived.appendingPathComponent("Other.pcm")
    try f.write("module Other { header \"Other.h\" }", to: otherMap)
    try f.write("int other(void);", to: sdk.appendingPathComponent("Other.h"))
    _ = try CommandRunner.run("/usr/bin/xcrun", ["clang", "-cc1", "-emit-module", "-fmodules", "-fmodule-name=Other",
        "-x", "objective-c", "-o", other.path, otherMap.path], at: f.root)
    try f.write("@import Other;", to: header)
    let importing = try compile("importing", options: ["-x", "objective-c", "-fmodule-file=Other=" + other.path])
    #expect(!verified(importing))
    #expect(verified(importing, dependencies: [
        ["moduleName": "Other", "clangModulePath": other.path, "clangModuleMapPath": otherMap.path]
    ]))
    try FileManager.default.removeItem(at: projectHeader)
    try FileManager.default.createSymbolicLink(at: projectHeader, withDestinationURL: header)
    #expect(!verified(configured))
    try FileManager.default.removeItem(at: stock)
    #expect(!verified(stock))
    try FileManager.default.removeItem(at: clang)
    #expect(!verified(importing, dependencies: [
        ["moduleName": "Other", "clangModulePath": other.path, "clangModuleMapPath": otherMap.path]
    ]))
}
#endif

@Test func nativeDependencyFilesProveInputsButCannotRuleOutAssemblyReads() throws {
    let f = try EvidenceFixture()
    let source = f.root.appendingPathComponent("Fixture.c")
    let dependency = f.derived.appendingPathComponent("Fixture.d")
    try f.write("#embed \"Core.swift\"", to: source)
    try f.write("dependencies: " + source.path + " " + f.root.appendingPathComponent("Core.swift").path, to: dependency)
    var commands = f.resourceCommands
    commands["compile"] = ["tool": "shell", "args": ["/usr/bin/clang", "-c", source.path],
        "inputs": [source.path], "deps-style": "makefile", "deps": [dependency.path]]
    try f.save(commands: commands)
    let capture = try f.evidence()
    let inputs = try #require(capture.resourceInputs(settings: resourceSettings))
    let proof = HeadOnlyBuildEvidence(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [],
        resourceInputs: inputs.paths, resourceCoverage: inputs.coverage, hasOnlySystemClangInputs: true)
    #expect(proof.resourceValidationFailure(for: ["Core.swift"])?.contains("Core.swift") == true)
    // The assembler can read any other file with .incbin, outside the preprocessor depfile.
    #expect(proof.resourceValidationFailure(for: ["Other.swift"])?.contains("Native compilation") == true)
    var incomplete = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(proof)) as? [String: Any])
    incomplete.removeValue(forKey: "resourceCoverage")
    let missing = try JSONDecoder().decode(HeadOnlyBuildEvidence.self, from: JSONSerialization.data(withJSONObject: incomplete))
    #expect(missing.resourceValidationFailure(for: ["Other.swift"]) != nil)
    // The source-input seal in older artifacts did not include the Clang depfile.
    let legacy = try legacyResourceArtifact(f)
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(legacy) == nil)
    try f.write("dependencies: " + source.path, to: dependency)
    #expect(capture.resourceInputs(settings: resourceSettings) == nil)
    #expect(throws: (any Error).self) { try capture.validate(log: f.log) }
    try FileManager.default.removeItem(at: dependency)
    #expect(try f.evidence().resourceInputs(settings: resourceSettings) == nil)
}

@Test func linkerInputsSurviveCaptureAndConservativeHistoricalReplay() throws {
    let f = try EvidenceFixture()
    var commands = f.resourceCommands
    let product = f.derived.appendingPathComponent("product").path
    let info = f.derived.appendingPathComponent("link.dat")
    let records = Data(("\0ld-test\0\u{10}Core.swift\0\u{11}missing.swift\0\u{40}" + product + "\0").utf8)
    try records.write(to: info)
    commands["compile"] = ["tool": "shell", "args": ["/usr/bin/clang", "-Wl,@section.rsp", "-o", product],
        "inputs": [f.list.path], "outputs": [product], "deps-style": "dependency-info", "deps": [info.path]]
    try f.save(commands: commands)
    let linkEvidence = try f.evidence()
    let link = try #require(linkEvidence.resourceInputs(settings: resourceSettings))
    #expect(link.coverage == .unverifiedLinkCommand)
    #expect(link.paths == ["Core.swift"])
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(legacyResourceArtifact(f)) == nil)
    for invalid in [Data(records.dropLast()), Data(records.dropFirst(8)), records + Data([0x55, 65, 0]),
                    Data(("\0ld-test\0\u{10}Core.swift\0\u{40}other\0").utf8)] {
        try invalid.write(to: info)
        #expect(try f.evidence().resourceInputs(settings: resourceSettings) == nil)
        #expect(linkEvidence.resourceInputs(settings: resourceSettings) == nil)
    }
    #expect(throws: (any Error).self) { try linkEvidence.validate(log: f.log) }
    try records.write(to: info)
    let packageBinary = f.derived.appendingPathComponent("PackageFrameworks/Support.framework/Support").path
    commands["package"] = ["tool": "auxiliary-file", "outputs": [packageBinary]]
    commands["compile"]?["args"] = ["/usr/bin/clang", "-Wl,-sectcreate,__TEXT,__fixture,Core.swift", packageBinary, "-o", product]
    try f.save(commands: commands)
    let legacy = try legacyResourceArtifact(f)
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(legacy)?.paths == ["Core.swift"])
    #expect(try f.evidence().resourceInputs(settings: resourceSettings)?.coverage == .complete)
    let map = f.derived.appendingPathComponent("product-LinkMap.txt").path
    commands["compile"]?["outputs"] = [map, product]
    commands["compile"]?["args"] = ["/usr/bin/clang", "-ObjC", "-Xlinker", "-map", "-Xlinker", map,
                                    "-Wl,-sectcreate,__TEXT,__fixture,Core.swift", "-o", product]
    try f.save(commands: commands)
    func linkRecords(outputs: [String]) -> Data {
        Data(("\0ld-test\0\u{10}Core.swift\0" + outputs.map { "\u{40}" + $0 + "\0" }.joined()).utf8)
    }
    for outputs in [[map, product], [product, map]] {
        try linkRecords(outputs: outputs).write(to: info)
        let captured = try #require(try f.evidence().resourceInputs(settings: resourceSettings))
        #expect(captured.paths == ["Core.swift"])
        #expect(captured.coverage == .complete)
    }
    let recovered = try #require(try HeadOnlyBuildEvidence.recoverResourceInputs(legacyResourceArtifact(f)))
    #expect(recovered.paths == ["Core.swift"])
    #expect(recovered.coverage == .complete)
    for outputs in [[map], [product, map + ".unknown"]] {
        try linkRecords(outputs: outputs).write(to: info)
        #expect(try f.evidence().resourceInputs(settings: resourceSettings) == nil)
    }
    try records.write(to: info)
    for unverified in [map + ".unknown", "@map.rsp"] {
        commands["compile"]?["args"] = ["/usr/bin/clang", "-ObjC", "-Wl,-map," + unverified, "-o", product]
        try f.save(commands: commands)
        #expect(try f.evidence().resourceInputs(settings: resourceSettings)?.coverage == .unverifiedLinkCommand)
        #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(legacyResourceArtifact(f)) == nil)
    }
    let developer = f.folder.appendingPathComponent("Developer").path
    let platform = developer + "/Platforms/iPhoneSimulator.platform"
    let sdk = platform + "/Developer/SDKs/iPhoneSimulator.sdk"
    let settings = try JSONSerialization.data(withJSONObject: [["buildSettings": [
        "DEVELOPER_DIR": developer, "PLATFORM_DIR": platform, "SDKROOT": sdk]]])
    let stub = sdk + "/usr/lib/libsqlite3.tbd"
    for path in [stub, sdk + "/usr/lib/libother.tbd", platform + "/usr/lib/libsqlite3.tbd"] {
        try f.write("fixture stub", to: URL(fileURLWithPath: path))
    }
    for flags in [["-lsqlite3"], ["-Xlinker", "-l", "-Xlinker", "sqlite3"], ["-Wl,-lsqlite3"],
                  ["-weak-lsqlite3"], ["-Xlinker", "-weak-lsqlite3"], ["-Wl,-weak-lsqlite3"]] {
        commands["compile"]?["args"] = ["/usr/bin/clang", "-isysroot", sdk] + flags + ["-o", product]
        try f.save(commands: commands)
        for input in ["\u{10}" + stub, "\u{11}" + stub, "\u{10}" + sdk + "/usr/lib/libother.tbd",
                      "\u{10}" + platform + "/usr/lib/libsqlite3.tbd"] {
            try Data(("\0ld-test\0\u{10}Core.swift\0" + input + "\0\u{40}" + product + "\0").utf8).write(to: info)
            let inventory = try #require(try f.evidence().resourceInputs(settings: settings))
            #expect(inventory.paths == ["Core.swift"])
            #expect(inventory.coverage == (input == "\u{10}" + stub ? .complete : .unverifiedLinkCommand))
        }
        #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(legacyResourceArtifact(f)) == nil)
    }
    // An open in another target's SDK cannot resolve this link job's library.
    let otherSDK = platform + "/Developer/SDKs/Other.sdk"
    let bothSDKs = try JSONSerialization.data(withJSONObject: [sdk, otherSDK].map {
        ["buildSettings": ["DEVELOPER_DIR": developer, "PLATFORM_DIR": platform, "SDKROOT": $0]]
    })
    try Data(("\0ld-test\0\u{10}" + stub + "\0\u{40}" + product + "\0").utf8).write(to: info)
    for rootFlags in [[], ["-isysroot", otherSDK]] {
        for library in ["-lsqlite3", "-weak-lsqlite3"] {
            commands["compile"]?["args"] = ["/usr/bin/clang"] + rootFlags + [library, "-o", product]
            try f.save(commands: commands)
            #expect(try f.evidence().resourceInputs(settings: bothSDKs)?.coverage == .unverifiedLinkCommand)
        }
    }
    let frameworks = sdk + "/System/Library/Frameworks/"
    let framework = frameworks + "StoreKit.framework/"
    let publicStub = URL(fileURLWithPath: framework + "StoreKit.tbd")
    let versioned = URL(fileURLWithPath: framework + "Versions/A/StoreKit.tbd")
    try f.write("StoreKit", to: versioned)
    try FileManager.default.createSymbolicLink(atPath: publicStub.path, withDestinationPath: "Versions/A/StoreKit.tbd")
    let unrelated = frameworks + "Other.framework/StoreKit.tbd"
    try f.write("other framework", to: URL(fileURLWithPath: unrelated))
    for flags in [["-weak_framework", "StoreKit"], ["-Xlinker", "-weak_framework", "-Xlinker", "StoreKit"],
                  ["-Wl,-weak_framework,StoreKit"]] {
        commands["compile"]?["args"] = ["/usr/bin/clang", "-isysroot", sdk] + flags + ["-o", product]
        try f.save(commands: commands)
        for (input, verified) in [("\u{10}" + publicStub.path, true), ("\u{10}" + versioned.path, true),
                                  ("\u{11}" + publicStub.path, false), ("\u{10}" + unrelated, false)] {
            try Data(("\0ld-test\0\u{10}Core.swift\0" + input + "\0\u{40}" + product + "\0").utf8).write(to: info)
            let inventory = try #require(try f.evidence().resourceInputs(settings: settings))
            #expect(inventory.paths == ["Core.swift"])
            #expect(inventory.coverage == (verified ? .complete : .unverifiedLinkCommand))
        }
        #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(legacyResourceArtifact(f)) == nil)
    }
    try Data(("\0ld-test\0\u{10}" + publicStub.path + "\0\u{40}" + product + "\0").utf8).write(to: info)
    for flags in [["-weak_framework", "StoreKit"], ["-isysroot", otherSDK, "-weak_framework", "StoreKit"],
                  ["-isysroot", sdk, "-weak_framework"]] {
        commands["compile"]?["args"] = ["/usr/bin/clang"] + flags + ["-o", product]
        try f.save(commands: commands)
        #expect(try f.evidence().resourceInputs(settings: bothSDKs)?.coverage == .unverifiedLinkCommand)
    }
    try records.write(to: info)
    for operand in ["Fixture.c", "@driver.rsp", "-xc"] {
        commands["compile"]?["args"] = ["/usr/bin/clang", operand, "-o", product]
        try f.save(commands: commands)
        #expect(try f.evidence().resourceInputs(settings: resourceSettings)?.coverage == .nativeCompilation)
    }
    try FileManager.default.removeItem(at: info)
    #expect(try f.evidence().resourceInputs(settings: resourceSettings) == nil)
}

@Test func packageResourcesRequireRegularEntriesAtTheSealedRevision() throws {
    let f = try EvidenceFixture()
    let package = f.derived.appendingPathComponent("SourcePackages/checkouts/MyPackage")
    let regular = package.appendingPathComponent("Assets/data.txt"), alias = package.appendingPathComponent("Assets/link")
    try f.write("package resource", to: regular)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.root)
    func git(_ arguments: [String]) throws -> String {
        try CommandRunner.run("git", arguments, at: package).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    _ = try git(["init", "-q"])
    _ = try git(["add", "."])
    _ = try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "Package inputs"])
    let revision = try git(["rev-parse", "HEAD"])
    let resolution = f.root.appendingPathComponent("Package.resolved")
    try f.write(#"{"pins":[{"identity":"mypackage","state":{"revision":"\#(revision)"}}]}"#, to: resolution)
    func inventory(_ input: URL) throws -> [String]? {
        var commands = f.resourceCommands
        commands["resource"] = ["tool": "file-copy", "inputs": [input.path]]
        try f.save(commands: commands)
        return try f.evidence().resourceInputs(settings: resourceSettings)?.paths
    }
    #expect(try inventory(regular) == [])
    let artifact = try legacyResourceArtifact(f)
    #expect(try HeadOnlyBuildEvidence.recoverResourceInputs(artifact)?.paths == [])
    let pins = try Data(contentsOf: resolution)
    try f.write(#"{"pins":[]}"#, to: resolution)
    #expect(try inventory(regular) == nil)
    #expect((try? HeadOnlyBuildEvidence.recoverResourceInputs(artifact)?.paths) == nil)
    try pins.write(to: resolution)
    try FileManager.default.removeItem(at: alias)
    try f.write("replacement", to: alias)
    #expect(try inventory(alias) == nil)
    #expect(try inventory(alias.appendingPathComponent("Core.swift")) == nil)
    #expect(try inventory(regular.deletingLastPathComponent()) == nil)
}

@Test(arguments: ["documentation", "resource", "relative", "directory", "argument", "relativeArgument", "script"])
func generatedDocumentationEvidenceProtectsBuildInputs(scenario: String) throws {
    let f = try EvidenceFixture()
    let doc = f.root.appendingPathComponent("Docs/Guide.md")
    try f.write("documentation", to: doc)
    var commands = f.commands
    switch scenario {
    case "resource": commands["copy-resource"] = ["tool": "file-copy", "inputs": [doc.path]]
    case "relative": commands["copy-resource"] = ["tool": "file-copy", "inputs": ["Docs/Guide.md"]]
    case "relativeArgument": commands["resource-argument"] = ["tool": "file-copy", "args": ["Docs/Guide.md"]]
    case "directory": commands["copy-directory"] = ["tool": "file-copy", "inputs": [doc.deletingLastPathComponent().path]]
    case "argument": commands["resource-argument"] = ["tool": "file-copy", "args": [doc.path]]
    case "script": commands["script"] = ["tool": "shell", "args": ["/bin/sh", "build.sh"], "inputs": []]
    default: break
    }
    try f.save(commands: commands)
    let boundary = try f.boundary()
    #expect(boundary.repositoryInputFiles?["Docs/Guide.md"] != nil)
    #expect(boundary.documentationInputs?.contains("Docs/Guide.md") == (scenario == "documentation"))
    if scenario != "documentation" {
        let reasons = try #require(boundary.documentationBlockers?["Docs/Guide.md"])
        #expect(reasons.contains { $0.contains(scenario == "script" ? "/bin/sh" : "Docs") })
    }
}

@Test(arguments: ["copypng", "xcstringstool", "metal", "metallib"],
      ["unrelated", "input", "directory", "argument", "impostor", "wrongXcode", "missingToolchain", "script"])
func standardXcodeTasksPreserveDocumentationPrecision(tool: String, scenario: String) throws {
    let f = try EvidenceFixture()
    try f.write("documentation", to: f.root.appendingPathComponent("AGENTS.md"))
    let developer = "/Applications/Xcode.app/Contents/Developer"
    let metal = ["metal", "metallib"].contains(tool)
    let installed = metal ? "/var/run/com.apple.security.cryptexd/mnt/com.apple.MobileAsset.MetalToolchain-v1/Metal.xctoolchain/usr/bin/" + tool : developer + "/usr/bin/" + tool
    var executable = installed
    if scenario == "impostor" { executable = developer + "/CustomTools/" + tool }
    if scenario == "wrongXcode" { executable = "/Applications/OtherXcode.app/Contents/Developer/usr/bin/" + tool }
    var commands = f.commands
    commands["standard-task"] = ["tool": "shell", "args": [executable, scenario == "argument" ? "AGENTS.md" : "resource"],
        "inputs": scenario == "input" ? ["AGENTS.md"] : scenario == "directory" ? [f.root.path] : [metal ? "Resources/value.air" : "Resources/value.txt"]]
    if scenario == "script" { commands["custom-script"] = ["tool": "shell", "args": ["/bin/sh", "build.sh"]] }
    try f.save(commands: commands)
    var lookups: [String] = []
    let evidence = try XcodeBuildEvidence(log: f.log, root: f.root, derived: f.derived, resolveMetalTool: { name, activeDeveloper in
        #expect(activeDeveloper == developer)
        lookups.append(name)
        return scenario == "missingToolchain" ? nil : installed
    })
    let boundary = try evidence.boundary(file: f.generated, module: "Core", list: f.list, arguments: f.args,
        repositoryInputs: XcodeBuildEvidence.repositoryInputs(root: f.root, derived: f.derived))
    let excluded = scenario == "unrelated" || (scenario == "missingToolchain" && !metal)
    #expect(boundary.documentationInputs == (excluded ? ["AGENTS.md"] : []))
    #expect((boundary.documentationBlockers?["AGENTS.md"] != nil) == !excluded)
    #expect(lookups.count == (metal ? 1 : 0))
    if ["impostor", "wrongXcode"].contains(scenario) {
        #expect(boundary.documentationBlockers?["AGENTS.md"]?.contains { $0.contains(executable) && $0.contains("standard-task") } == true)
    }
}

/// Optional integration with Xcode's installed (potentially cryptex-mounted)
/// toolchain. The table above remains deterministic on machines without Metal.
@Test func installedAppleMetalProvenance() throws {
    guard let developer = ProcessInfo.processInfo.environment["IMPACT_METAL_DEVELOPER"] else { return }
    let metal = try #require(XcodeBuildEvidence.installedMetalTool("metal", developer: developer))
    let f = try EvidenceFixture()
    try f.write("documentation", to: f.root.appendingPathComponent("AGENTS.md"))
    var commands = f.commands
    let deps = f.derived.appendingPathComponent("example.dat")
    try f.write("kernel void example() {}", to: f.root.appendingPathComponent("Shaders/example.metal"))
    try f.write("dependencies: Shaders/example.metal\n", to: deps)
    commands["CompileMetalFile"] = ["tool": "shell", "args": [metal, "-c", "-MD", "-MT", "dependencies", "-MF", deps.path, "Shaders/example.metal"],
        "inputs": ["Shaders/example.metal"], "deps": [deps.path], "deps-style": "makefile"]
    try f.save(commands: commands)
    var arguments = f.args
    arguments[0] = developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    #expect(try f.boundary(arguments: arguments).documentationInputs == ["AGENTS.md"])
}

@Test(arguments: ["unrelated", "includedMarkdown", "missing", "malformed", "changed", "unsupportedInvocation"])
func metalIncludesAreSealedBuildInputs(scenario: String) throws {
    let f = try EvidenceFixture()
    try f.write("documentation", to: f.root.appendingPathComponent("Docs/Guide.md"))
    let deps = f.derived.appendingPathComponent("shader.dat")
    try f.write("kernel void example() {}", to: f.root.appendingPathComponent("Shaders/shader.metal"))
    let included = scenario == "includedMarkdown" ? "../Docs/Guide.md" : "shader.metal"
    if scenario != "missing" { try f.write(scenario == "malformed" ? "unknown format" : "dependencies: " + included + "\n", to: deps) }
    var commands = f.commands
    commands["CompileMetalFile"] = ["tool": "shell", "args": ["/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/metal", "-c", "-MD", "-MT", "dependencies", "-MF", deps.path],
        "inputs": ["shader.metal"], "deps": [deps.path], "deps-style": "makefile", "working-directory": f.root.appendingPathComponent("Shaders").path]
    if scenario == "unsupportedInvocation" {
        commands["CompileMetalFile"]?["args"] = ["/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/metal", "-E", "shader.metal"]
        commands["CompileMetalFile"]?.removeValue(forKey: "deps")
    }
    try f.save(commands: commands)
    let evidence = try f.evidence(), boundary = try f.boundary()
    #expect(boundary.documentationInputs == (["unrelated", "changed"].contains(scenario) ? ["Docs/Guide.md"] : []))
    if scenario == "includedMarkdown" {
        #expect(boundary.documentationBlockers?["Docs/Guide.md"]?.contains { $0.contains("CompileMetalFile") && $0.contains("../Docs/Guide.md") } == true)
    }
    if scenario == "changed" {
        try f.write("dependencies: ../Docs/Guide.md\n", to: deps)
        #expect(throws: ImpactError.self) { try evidence.validate(log: f.log, boundaries: [boundary]) }
    }
}

@Test func metalMakefileDependenciesHandleEscapesAndRejectUnknownSyntax() {
    #expect(XcodeBuildEvidence.makefileDependencies("dependencies: /path/with\\ space/a.metal \\\n/path/Guide.md\n") == ["/path/with space/a.metal", "/path/Guide.md"])
    for text in ["dependencies:", "wrong: file", "dependencies: file\nsecond: other", "dependencies: $(FILE)", "dependencies: file # comment", "dependencies: file\\"] {
        #expect(XcodeBuildEvidence.makefileDependencies(text) == nil)
    }
}

@Test(arguments: ["scalar", "array"])
func unrelatedBuiltInDependencyFormatsPreserveGeneratedEvidence(format: String) throws {
    let f = try EvidenceFixture()
    try f.write("documentation", to: f.root.appendingPathComponent("AGENTS.md"))
    var commands = f.commands
    commands["CopySwiftLibs"] = ["tool": "copy-swiftlib", "deps": format == "scalar" ? "libraries.dep" as Any : ["libraries.dep"] as Any]
    try f.save(commands: commands)
    #expect(try f.boundary().documentationInputs == ["AGENTS.md"])
    #expect(try f.evidence().role(module: "Core", list: f.list).targetName == "Core")
}

@Test func metalDependencyCompletenessRequiresExplicitUnambiguousFlags() throws {
    let cases: [([String], Bool)] = [
        ([], false), (["-MMD"], false), (["-MD", "-MMD"], false), (["-MMD", "-MD"], false),
        (["-MD"], true), (["-MMD", "-Xclang", "-sys-header-deps"], true),
        (["-Xclang", "-sys-header-deps"], false),
        (["-MD", "@flags.rsp"], false), (["-MD", "-Wp,-MMD"], false),
        (["-MD", "-Xpreprocessor", "-MMD"], false), (["-MD", "-MM"], false),
        (["-MMD", "-Xclang", "-sys-header-deps", "-Xclang", "@flags.rsp"], false),
        (["-MD", "--config=flags.cfg"], false), (["-MD", "-ivfsoverlay", "overlay.json"], false),
        (["-MD", "-ivfsoverlay/path/overlay.json"], false), (["-MD", "-ivfsoverlay=overlay.json"], false),
        (["-MD", "-vfsoverlay", "overlay.json"], false), (["-MD", "-vfsoverlay=overlay.json"], false)
    ]
    for (flags, complete) in cases {
        let f = try EvidenceFixture()
        try f.write("documentation", to: f.root.appendingPathComponent("AGENTS.md"))
        try f.write("kernel void example() {}", to: f.root.appendingPathComponent("shader.metal"))
        let deps = f.derived.appendingPathComponent("shader.dat")
        try f.write("dependencies: shader.metal\n", to: deps)
        var commands = f.commands
        commands["CompileMetalFile"] = ["tool": "shell", "args":
            ["/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/metal", "-c"] + flags + ["-MT", "dependencies", "-MF", deps.path],
            "inputs": ["shader.metal"], "deps": [deps.path], "deps-style": "makefile"]
        try f.save(commands: commands)
        let boundary = try f.boundary()
        #expect(boundary.documentationInputs == (complete ? ["AGENTS.md"] : []), "\(flags)")
        if !complete {
            #expect(boundary.documentationBlockers?["AGENTS.md"]?.contains { $0.contains("Incomplete Metal dependencies") } == true)
        }
    }
}

/// Compile real system includes, rather than fabricating a complete depfile.
/// Exercise both system search paths and a header that marks itself as system.
@Test(arguments: ["systemPath", "pragma"], ["-MMD", "-MD", "systemHeaders"])
func compiledMetalSystemHeadersRemainSelectionInputs(kind: String, mode: String) throws {
    guard let developer = ProcessInfo.processInfo.environment["IMPACT_METAL_DEVELOPER"] else { return }
    let metal = try #require(XcodeBuildEvidence.installedMetalTool("metal", developer: developer))
    let f = try EvidenceFixture()
    let header = f.root.appendingPathComponent("Docs/Guide.md"), shader = f.root.appendingPathComponent("shader.metal")
    let deps = f.derived.appendingPathComponent("shader.dat"), product = f.derived.appendingPathComponent("shader.air")
    // The header containing the pragma is recorded; its nested includes are
    // classified as system headers and omitted by -MMD.
    try f.write("#pragma clang system_header\n#include \"Guide.md\"\n", to: f.root.appendingPathComponent("Docs/System.h"))
    try f.write("#define VALUE 1\n", to: header)
    try f.write("documentation", to: f.root.appendingPathComponent("AGENTS.md"))
    let include = kind == "pragma" ? "System.h" : "Guide.md"
    try f.write("#include <\(include)>\nkernel void example(device int* result [[buffer(0)]]) { result[0] = VALUE; }\n", to: shader)
    let flags = mode == "systemHeaders" ? ["-MMD", "-Xclang", "-sys-header-deps"] : [mode]
    let args = [metal, "-c", "-target", "air64-apple-ios26.0-simulator", kind == "pragma" ? "-I" : "-isystem", header.deletingLastPathComponent().path] +
        flags + ["-MT", "dependencies", "-MF", deps.path, shader.path, "-o", product.path]
    var commands = f.commands
    commands["CompileMetalFile"] = ["tool": "shell", "args": args, "inputs": [shader.path],
        "deps": [deps.path], "deps-style": "makefile", "working-directory": f.root.path]
    try f.save(commands: commands)
    var compiler = f.args
    compiler[0] = developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    func buildBoundary() throws -> GeneratedSourceBoundary {
        _ = try CommandRunner.run(metal, Array(args.dropFirst()), at: f.root)
        #expect(try String(contentsOf: deps, encoding: .utf8).contains("Guide.md") == (mode != "-MMD"))
        let boundary = try f.boundary(arguments: compiler)
        #expect(boundary.documentationInputs?.contains("Docs/Guide.md") == false)
        #expect(boundary.documentationInputs?.contains("AGENTS.md") == (mode != "-MMD"))
        return boundary
    }
    var before = XcodeTestGraph(targets: [], tests: ["Tests/Shaders/testShader()"])
    before.dependencies = DependencyGraph(functions: [:], tests: [:])
    before.mappings = UIFeatureMappings(features: [], ignoredDocumentation: ["**.md"])
    before.generatedSourceBoundaries = ["Core": [try buildBoundary()]]
    let oldProduct = try ArtifactFiles.digest(product)
    try f.write("#define VALUE 2\n", to: header)
    var after = before
    after.generatedSourceBoundaries = ["Core": [try buildBoundary()]]
    #expect(try ArtifactFiles.digest(product) != oldProduct)
    let report = XcodeFineSelector.select(current: after, previous: before, changes: [.init(path: "Docs/Guide.md")], baseRevision: "base")
    #expect(report.selectedTests == before.tests)
    #expect(report.ignoredChanges.isEmpty)
    #expect(report.diagnostics.contains { $0.code == "documentation_exclusion_blocked" })
}

@Test(arguments: ["file", "missing", "directory", "danglingSymlink", "backslashCollision"])
func metalDependenciesRequireResolvedFiles(kind: String) throws {
    let f = try EvidenceFixture()
    let document = kind == "backslashCollision" ? #"Docs/Guide\file.md"# : "Docs/Guide.md"
    try f.write("documentation", to: f.root.appendingPathComponent(document))
    let input = f.root.appendingPathComponent("Docs/Guide/file.md")
    switch kind {
    case "file", "backslashCollision": try f.write("input", to: input)
    case "directory": try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
    case "danglingSymlink":
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("missing-link"), withDestinationURL: input)
    default: break
    }
    // The repository manifest is supplied separately so the dangling-symlink
    // case reaches dependency validation rather than the repository symlink gate.
    let deps = f.derived.appendingPathComponent("shader.dat")
    let path = kind == "danglingSymlink" ? f.root.appendingPathComponent("missing-link").path : input.path
    try f.write("dependencies: " + path + "\n", to: deps)
    var commands = f.commands
    commands["CompileMetalFile"] = ["tool": "shell", "args": [
        "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/metal", "-c", "-MD", "-MT", "dependencies", "-MF", deps.path],
        "deps": [deps.path], "deps-style": "makefile"]
    try f.save(commands: commands)
    let files = [document: "content"]
    let boundary = try f.evidence().boundary(file: f.generated, module: "Core", list: f.list, arguments: f.args,
        repositoryInputs: XcodeGraphCache.key(files), repositoryInputFiles: files)
    #expect(boundary.documentationInputs == (kind == "file" ? [document] : []))
    if kind != "file" {
        #expect(boundary.documentationBlockers?[document]?.contains { $0.contains("Metal") && $0.contains("unsupported") || $0.contains("Unsupported repository path") } == true)
    }
}

/// Both the virtual path and the slash-spelled collision can exist on disk.
/// Existence alone must not turn lossy dependency evidence into an exclusion.
@Test(arguments: ["overlay", "joinedOverlay", "backslash", "backslashCollision"])
func compiledMetalPathAliasesCannotHideRepositoryInputs(kind: String) throws {
    guard let developer = ProcessInfo.processInfo.environment["IMPACT_METAL_DEVELOPER"] else { return }
    let metal = try #require(XcodeBuildEvidence.installedMetalTool("metal", developer: developer))
    let f = try EvidenceFixture()
    let isOverlay = kind == "overlay" || kind == "joinedOverlay"
    let document = isOverlay ? "Docs/Guide.md" : #"Docs/Guide\file.md"#
    let header = f.root.appendingPathComponent(document), shader = f.root.appendingPathComponent("shader.metal")
    let deps = f.derived.appendingPathComponent("shader.dat"), product = f.derived.appendingPathComponent("shader.air")
    var flags: [String] = [], inputs = [shader.path]
    if isOverlay {
        let overlay = f.root.appendingPathComponent("overlay.json"), virtual = f.root.appendingPathComponent("Virtual.h")
        let vfs: [String: Any] = ["version": 0, "use-external-names": false, "roots": [
            ["type": "file", "name": virtual.path, "external-contents": header.path]]]
        try f.write(String(decoding: JSONSerialization.data(withJSONObject: vfs), as: UTF8.self), to: overlay)
        try f.write("#define VALUE 99\n", to: virtual)
        flags = kind == "joinedOverlay" ? ["-ivfsoverlay" + overlay.path] : ["-ivfsoverlay", overlay.path]
        inputs.append(overlay.path)
    } else if kind == "backslashCollision" {
        try f.write("#define VALUE 99\n", to: f.root.appendingPathComponent("Docs/Guide/file.md"))
    }
    try f.write("#define VALUE 1\n", to: header)
    let include = isOverlay ? "Virtual.h" : document
    try f.write("#include \"\(include)\"\nkernel void example(device int* result [[buffer(0)]]) { result[0] = VALUE; }\n", to: shader)
    let args = [metal, "-c", "-target", "air64-apple-ios26.0-simulator"] + flags +
        ["-MMD", "-Xclang", "-sys-header-deps", "-MT", "dependencies", "-MF", deps.path, shader.path, "-o", product.path]
    var commands = f.commands
    commands["CompileMetalFile"] = ["tool": "shell", "args": args, "inputs": inputs,
        "deps": [deps.path], "deps-style": "makefile", "working-directory": f.root.path]
    try f.save(commands: commands)
    var compiler = f.args
    compiler[0] = developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    func buildBoundary() throws -> GeneratedSourceBoundary {
        _ = try CommandRunner.run(metal, Array(args.dropFirst()), at: f.root)
        #expect(try !String(contentsOf: deps, encoding: .utf8).contains(document))
        let boundary = try f.boundary(arguments: compiler)
        #expect(boundary.documentationInputs?.contains(document) == false)
        return boundary
    }
    var before = XcodeTestGraph(targets: [], tests: ["Tests/Shaders/testShader()"])
    before.dependencies = DependencyGraph(functions: [:], tests: [:])
    before.mappings = UIFeatureMappings(features: [], ignoredDocumentation: ["**.md"])
    before.generatedSourceBoundaries = ["Core": [try buildBoundary()]]
    let oldProduct = try ArtifactFiles.digest(product)
    try f.write("#define VALUE 2\n", to: header)
    var after = before
    after.generatedSourceBoundaries = ["Core": [try buildBoundary()]]
    #expect(try ArtifactFiles.digest(product) != oldProduct)
    let report = XcodeFineSelector.select(current: after, previous: before, changes: [.init(path: document)], baseRevision: "base")
    #expect(report.selectedTests == before.tests)
    #expect(report.ignoredChanges.isEmpty)
    #expect(report.diagnostics.contains { $0.code == "documentation_exclusion_blocked" })
}

@Test func iOSResourceInventoryAuthenticatesMacOSMacroSDKAndDriverOptions() throws {
    let f = try EvidenceFixture()
    func query(_ args: [String]) throws -> String {
        try CommandRunner.run("xcrun", args, at: f.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let developer = try CommandRunner.run("xcode-select", ["-p"], at: f.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let hostSDK = try query(["--sdk", "macosx", "--show-sdk-path"])
    let targetSDK = try query(["--sdk", "iphonesimulator", "--show-sdk-path"])
    let targetPlatform = try query(["--sdk", "iphonesimulator", "--show-sdk-platform-path"])
    let settings = try JSONSerialization.data(withJSONObject: [["buildSettings": ["DEVELOPER_DIR": developer,
        "PLATFORM_DIR": targetPlatform, "SDKROOT": targetSDK, "TOOLCHAIN_DIR": developer + "/Toolchains/XcodeDefault.xctoolchain"]]])
    let product = f.derived.appendingPathComponent("Build/Products/Debug/FixtureMacros").path
    let info = f.derived.appendingPathComponent("macro.dat")
    let stub = hostSDK + "/System/Library/Frameworks/CFNetwork.framework/CFNetwork.tbd"
    let compiler = developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    let target = "arm64-apple-macosx13.0"
    var commands = f.resourceCommands
    let arguments = [compiler, "-sdk", hostSDK, "-target", target, "-emit-executable", "-suppress-warnings", "-no-stdlib-rpath", "-o", product]
    commands["macro-link"] = ["tool": "shell", "args": arguments, "inputs": [f.list.path], "outputs": [product],
        "deps-style": "dependency-info", "deps": [info.path]]
    func writeRecords(_ input: String = "") throws {
        try Data(("\0ld-test\0\u{10}" + (input.isEmpty ? stub : input) + "\0\u{40}" + product + "\0").utf8).write(to: info)
    }
    try writeRecords()
    try f.save(commands: commands)
    let evidence = try f.evidence()
    var positiveFailure: String?
    #expect(evidence.resourceInputs(settings: settings, diagnostic: { positiveFailure = $0 })?.coverage == .complete, "\(positiveFailure ?? "")")
    try writeRecords(URL(fileURLWithPath: stub).resolvingSymlinksInPath().path)
    #expect(try f.evidence().resourceInputs(settings: settings)?.coverage == .complete)
    try writeRecords()
    for flags in [["-emit-executable=yes"], ["-suppress-warnings=yes"], ["-no-stdlib-rpath=yes"], ["-Xlinker", "-emit-executable"],
                  ["-fobjc-arc"], ["-unknown-link-option"], ["-Xlinker", "@hidden.rsp"]] {
        commands["macro-link"]?["args"] = [compiler, "-sdk", hostSDK, "-target", target] + flags + ["-o", product]
        try f.save(commands: commands)
        var failure: String?
        #expect(try f.evidence().resourceInputs(settings: settings, diagnostic: { failure = $0 })?.coverage == .unverifiedLinkCommand)
        #expect(failure?.contains("macro-link") == true)
        #expect(failure?.contains(flags.last!) == true)
    }
    for args in [arguments.map { $0 == hostSDK ? hostSDK + ".unknown" : $0 },
                 arguments.map { $0 == compiler ? "/usr/bin/swiftc" : $0 },
                 arguments.map { $0 == target ? "arm64-apple-ios26.0-simulator" : $0 },
                 arguments + ["-sdk", hostSDK]] {
        commands["macro-link"]?["args"] = args
        try f.save(commands: commands)
        #expect(try f.evidence().resourceInputs(settings: settings) == nil)
    }
    commands["macro-link"]?["args"] = arguments
    try f.save(commands: commands)
    for input in [f.folder.appendingPathComponent("outside.tbd").path, hostSDK + "/../../../../../../outside.tbd",
                  URL(fileURLWithPath: hostSDK).deletingLastPathComponent().appendingPathComponent("Unknown.sdk/usr/lib/libunknown.tbd").path] {
        try writeRecords(input)
        #expect(try f.evidence().resourceInputs(settings: settings) == nil)
    }
    try writeRecords()
    try f.write("changed", to: info)
    #expect(evidence.resourceInputs(settings: settings) == nil)
    try FileManager.default.removeItem(at: info)
    #expect(try f.evidence().resourceInputs(settings: settings) == nil)
}

@Test func arcLinkFlagHasOnlyTheClangDriverForm() throws {
    let command = try JSONDecoder().decode(XcodeBuildEvidence.Command.self, from: Data(#"{"tool":"shell","args":[]}"#.utf8))
    for (driver, flags, valid) in [("clang", ["-fobjc-arc"], true), ("clang++", ["-fobjc-arc"], true),
                                   ("swiftc", ["-fobjc-arc"], false), ("clang", ["-fobjc-arc=yes"], false),
                                   ("clang", ["-Xlinker", "-fobjc-arc"], false)] {
        var candidate = command
        candidate.args = ["/usr/bin/" + driver] + flags + ["-o", "/build/product"]
        #expect((XcodeLinkInputs.manifestOperands(candidate, fileLists: [], build: "/build", sdkRoots: [], hasDependencyRecords: true) != nil) == valid)
    }
}

@Test func executableDriverModeNeedsSealedImplicitInputs() throws {
    var command = try JSONDecoder().decode(XcodeBuildEvidence.Command.self, from: Data(#"{"tool":"shell","args":[]}"#.utf8))
    command.args = ["/usr/bin/swiftc", "-emit-executable", "-suppress-warnings", "-no-stdlib-rpath", "-o", "/build/product"]
    #expect(XcodeLinkInputs.manifestOperands(command, fileLists: [], build: "/build", sdkRoots: []) == nil)
    #expect(XcodeLinkInputs.manifestOperands(command, fileLists: [], build: "/build", sdkRoots: [], hasDependencyRecords: true) == [])
}
