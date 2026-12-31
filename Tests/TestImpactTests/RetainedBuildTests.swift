// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["compact", "legacyJSON"])
func retainedBuildOwnershipAndCompletionAreExplicit(format: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("retained-tests-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = root.appendingPathComponent("cache")
    let bundle = try RetainedXcodeBuild.create(at: root.appendingPathComponent("bundle"), cache: cache)
    #expect(throws: ImpactError.self) { try RetainedXcodeBuild.create(at: bundle, cache: cache) }
    #expect(throws: ImpactError.self) { try RetainedXcodeBuild.create(at: cache.appendingPathComponent("bundle"), cache: cache) }
    #expect(throws: ImpactError.self) { try RetainedXcodeBuild.create(at: root, cache: cache) }
    #expect(throws: (any Error).self) { try RetainedXcodeBuild.load(from: bundle.appendingPathComponent("head-graph.json")) }
    let products = bundle.appendingPathComponent("DerivedData/Build/Products")
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let plist: [String: Any] = ["__xctestrun_metadata__": ["FormatVersion": 2], "TestPlan": ["Name": "All"],
        "TestConfigurations": [["TestTargets": [["TestBundlePath": "__TESTROOT__/Test.xctest"]]]]]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: products.appendingPathComponent("All.xctestrun"))
    try Data("binary".utf8).write(to: products.appendingPathComponent("Test.xctest"))
    var graph = XcodeTestGraph(targets: [], tests: ["UI/Suite/testOne()"])
    let snapshot = SwiftSourceSnapshot.parse("func helper() {}", path: "Helpers.swift", module: "UI")
    graph.sources = ["UI:Helpers.swift": snapshot]
    var node = FunctionNode(id: "helper", module: "UI", name: "helper", regions: [snapshot.units[0].region],
        dependencies: ["callee"], uncertainties: ["uncertain"], dynamicDeclarations: ["query"])
    node.compilerReferences = ["callee"]; node.dynamicCallSignatures = []
    node.stateAccesses = ["state"]; node.receiverTypeOrigins = ["type"]
    node.receiverGenericCalls = ["generic\tString"]; node.dynamicCallSites = ["query\tHelpers.swift\t1\t1"]
    node.receiverErrorEffects = []; node.receiverIndirectErrorEffects = ["callback"]
    node.fileOperandCallees = ["file"]; node.mayDestroyValue = false
    node.captureModules = ["UI"]; node.dynamicDeclarationModules = ["query": ["UI"]]
    node.nominalTypeContext = "UI.Suite"; node.hasModeledDiscoveryInstructions = true
    node.assertionFormattingSites = ["assertion"]
    node.swiftTestingFactoryType = "Suite"; node.swiftTestingDeferredProviderCount = 0
    node.swiftTestingExistentialTypes = []; node.swiftTestingTraitProducers = []
    node.swiftTestingFormattingRequirements = []; node.swiftTestingDiscoveryReferences = []
    graph.dependencies = DependencyGraph(functions: [node.id: node], tests: [graph.tests[0]: [node.id]])
    let settings = Data(#"[{"buildSettings":{"CONFIGURATION":"Debug","SDK_NAME":"sdk","PLATFORM_NAME":"simulator","ARCHS":"arm64"}}]"#.utf8)
    try Data("build".utf8).write(to: bundle.appendingPathComponent("build.log"))
    let graphFile = try RetainedXcodeBuild.publish(graph: &graph, revision: "head", context: ["testPlan": "All"], toolchain: "swift",
        workspace: bundle, settings: settings, inputIdentity: ["revision": "head", "dependencyLock": "pin"])
    #expect(try Data(contentsOf: graphFile).starts(with: Data("STIGRAPH1\n".utf8)))
    let completionFile = bundle.appendingPathComponent("complete.json")
    var completion = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: completionFile)) as? [String: Any])
    #expect(completion["graphDigest"] as? String == (try ArtifactFiles.digest(graphFile)))
    if format == "legacyJSON" {
        // Reproduce the previous publisher, including its exact on-disk digest.
        try JSONEncoder().encode(graph).write(to: graphFile)
        completion["graphDigest"] = try ArtifactFiles.digest(graphFile)
        try JSONSerialization.data(withJSONObject: completion).write(to: completionFile)
    }
    let loaded = try RetainedXcodeBuild.load(from: graphFile)
    #expect(loaded.buildArtifact?.revision == "head")
    #expect(loaded.buildArtifact?.products["Test.xctest"] != nil)
    #expect(loaded.dependencies?.functions == graph.dependencies?.functions)
    #expect(loaded.dependencies?.tests == graph.dependencies?.tests)
    #expect(loaded.sources["UI:Helpers.swift"]?.units.map(\.key) == snapshot.units.map(\.key))
    #expect(loaded.sources["UI:Helpers.swift"]?.units.map(\.region) == snapshot.units.map(\.region))
    #expect(try XcodeAnalysis.executionGraph(at: graphFile).buildArtifact?.id == loaded.buildArtifact?.id)
    #expect(!FileManager.default.fileExists(atPath: bundle.appendingPathComponent("state").path))
    let graphCache = try XcodeGraphCache(.init(directory: cache, context: "x"), progress: { _ in })
    try graphCache.resetWork(); try graphCache.prune()
    #expect(try RetainedXcodeBuild.load(from: graphFile).buildArtifact?.id == loaded.buildArtifact?.id)
    let original = try Data(contentsOf: graphFile)
    for damaged in [Data("{}".utf8), Data(original.prefix(20)), original + Data([0])] {
        try damaged.write(to: graphFile)
        #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: graphFile) }
    }
    try original.write(to: graphFile)
    try Data("incomplete".utf8).write(to: bundle.appendingPathComponent("state"))
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: graphFile) }
    try FileManager.default.removeItem(at: bundle.appendingPathComponent("state"))
    try FileManager.default.removeItem(at: completionFile)
    #expect(throws: (any Error).self) { try RetainedXcodeBuild.load(from: graphFile) }
}

@Test(arguments: ["unchanged", "edit", "add", "delete", "log", "settings", "missingSeal", "missingCAS", "partialCAS"])
func retainedCapturePublicationRequiresOriginalProductSnapshot(change: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("retained-seal-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let bundle = try RetainedXcodeBuild.create(at: root.appendingPathComponent("bundle"), cache: root.appendingPathComponent("cache"))
    let products = bundle.appendingPathComponent("DerivedData/Build/Products")
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let plist: [String: Any] = ["__xctestrun_metadata__": ["FormatVersion": 2], "TestPlan": ["Name": "All"],
        "TestConfigurations": [["TestTargets": [["TestBundlePath": "__TESTROOT__/Test.xctest"]]]]]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: products.appendingPathComponent("All.xctestrun"))
    try Data("binary".utf8).write(to: products.appendingPathComponent("Test.xctest"))
    let resource = products.appendingPathComponent("resource.txt")
    try Data("original resource".utf8).write(to: resource)
    let log = bundle.appendingPathComponent("build.log"), settingsFile = bundle.appendingPathComponent("build-settings.json")
    try Data("original log".utf8).write(to: log)
    var settings = Data("[]".utf8)
    try settings.write(to: settingsFile)
    var capture = CapturedSIL(modules: [:], fingerprints: [:], diagnostics: [])
    capture.buildSeal = (products, try ArtifactFiles.manifest(at: products), try ArtifactFiles.digest(log), try ArtifactFiles.digest(settingsFile))
    // Simulate mutation while the base build runs. Publication itself must reject
    // these, even without the caller's earlier validateFiles check.
    switch change {
    case "edit": try Data("changed".utf8).write(to: resource)
    case "add": try Data("new".utf8).write(to: products.appendingPathComponent("new.txt"))
    case "delete": try FileManager.default.removeItem(at: resource)
    case "log": try Data("changed log".utf8).write(to: log)
    case "settings": settings = Data("[ ]".utf8)
    case "missingSeal": capture.buildSeal = nil
    case "missingCAS", "partialCAS":
        let derived = bundle.appendingPathComponent("DerivedData")
        let map = try #require(try CASImportMap(arguments: ["-cache-compile-job",
            "-cas-path", derived.appendingPathComponent("CompilationCache.noindex/builtin").path,
            "-explicit-swift-module-map-file", "llvmcas://" + String(repeating: "a", count: 64)],
            compiler: "/usr/bin/swiftc", derived: derived))
        if change == "missingCAS" { capture.casMaps["M"] = map }
        else { capture.replayCASMaps["M"] = map }
    default: break
    }
    var graph = XcodeTestGraph(targets: [], tests: [])
    var events: [XcodeAnalysisEvent] = []
    func publish() throws -> URL {
        try RetainedXcodeBuild.publish(graph: &graph, revision: "head", context: ["testPlan": "All"], toolchain: "swift",
            workspace: bundle, settings: settings, inputIdentity: [:], capture: capture, measurement: { events.append($0) })
    }
    if change == "unchanged" || change == "partialCAS" {
        let file = try publish()
        #expect(events.map(\.phase) == ["retainedProducts", "retainedFormatting", "retainedBindings",
            "retainedMacros", "retainedRuntime", "retainedArchive"])
        #expect(events.allSatisfy { $0.parentPhase == "retainBuild" && $0.revision == "head" && $0.seconds >= 0 })
        let restored = try RetainedXcodeBuild.load(from: file)
        let artifact = try #require(restored.buildArtifact)
        #expect(artifact.products == capture.buildSeal?.products)
        #expect(artifact.requiredCASMaps == capture.requiredCASMaps)
        if change == "partialCAS" {
            #expect(artifact.helperBindingBuild == nil)
            #expect(throws: ImpactError.self) { try artifact.verifyCAS() }
        } else {
            try artifact.verifyCAS()
        }
    } else {
        #expect(throws: (any Error).self) { try publish() }
        #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("state").path))
        #expect(!FileManager.default.fileExists(atPath: bundle.appendingPathComponent("complete.json").path))
        #expect(!FileManager.default.fileExists(atPath: bundle.appendingPathComponent("head-graph.json").path))
    }
}

@Test func concurrentVerificationRequiresFullDependenciesAndLiveEvidence() throws {
    var original = XcodeTestGraph(targets: [], tests: ["T/S/test()"])
    original.dependencies = DependencyGraph(functions: ["entry": FunctionNode(id: "entry", module: "T", name: "entry")])
    let bytes = try GraphArchive.encode(original)
    let pending = try #require(try GraphArchive.PendingDependencies(bytes))
    let complete = try pending.finish { $0.diagnostics = ["live check ran"] }
    #expect(complete.dependencies?.functions == original.dependencies?.functions)
    #expect(complete.diagnostics == ["live check ran"])
    #expect(throws: ImpactError.self) { try pending.finish { _ in throw ImpactError("stale CAS") } }
    #expect(try GraphArchive.PendingDependencies(JSONEncoder().encode(original)) == nil)

    // Keep both the metadata and checksum valid. The independently parsed
    // dependency body is still mandatory, even if all live checks succeed.
    let magic = Data("STIGRAPH1\n".utf8)
    var envelope = try #require(try PropertyListSerialization.propertyList(from: bytes.dropFirst(magic.count + 64), format: nil) as? [String: Any])
    var body = try #require(envelope["graph"] as? [String: Any])
    body["nodes"] = Data([0])
    envelope["graph"] = body
    let payload = try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)
    let damaged = try #require(try GraphArchive.PendingDependencies(magic + Data(XcodeGraphCache.digest(payload).utf8) + payload))
    #expect(throws: ImpactError.self) { try damaged.finish { _ in } }
}

@Test(arguments: ["source", "product", "fragment"], [1, 4])
func retainedCaptureRehashesAllInputsAtEveryBarrier(change: String, workers: Int) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    var inputs: [String: String] = [:]
    for name in ["source", "product", "fragment"] {
        let directory = root.appendingPathComponent(name)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for i in 0..<8 {
            let file = directory.appendingPathComponent("value-\(i)")
            try Data("original".utf8).write(to: file)
            if name == "fragment" { inputs[file.path] = try ArtifactFiles.digest(file) }
        }
    }
    let source = root.appendingPathComponent("source"), products = root.appendingPathComponent("product")
    var captured = CapturedSIL(modules: [:], fingerprints: inputs, verificationWorkers: workers, diagnostics: [])
    captured.exportedSources = (source, try ArtifactFiles.manifest(at: source))
    captured.buildSeal = (products, try ArtifactFiles.manifest(at: products), "log", "settings")
    try captured.validateFiles()
    let changed = root.appendingPathComponent(change).appendingPathComponent("value-7")
    let attributes = try fm.attributesOfItem(atPath: changed.path)
    let date = try #require(attributes[.modificationDate] as? Date)
    try Data("modified".utf8).write(to: changed)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: changed.path)
    #expect(throws: ImpactError.self) { try captured.validateFiles() }
    try Data("original".utf8).write(to: changed)
    try captured.validateFiles()
}
