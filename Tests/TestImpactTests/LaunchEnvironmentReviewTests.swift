// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

/// Real Git comparisons and native object/SIL/index records, with explicit
/// build/process seal doubles. The separate Xcode fixture validates capture
/// creation; this test never authorizes production execution.
@Test(arguments: ["", "_ = setenv(\"MODE\", \"notes\", 1)", "_ = unsetenv(\"MODE\")",
                  "_ = getenv(\"MODE\")", "_ = putenv(strdup(\"MODE=notes\"))", "SDK receiver override"])
func compiledLaunchReviewBindsEachEntryAndRejectsStaleEvidence(environmentAccess: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("launch-review-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/LaunchEnvironment")
    let input = "Input.swift", settings = "Settings.swift", ui = "Journeys.swift"
    var texts = try [input: String(contentsOf: fixtures.appendingPathComponent("Launch.swift"), encoding: .utf8),
                     settings: String(contentsOf: fixtures.appendingPathComponent("Settings.swift"), encoding: .utf8),
                     ui: String(contentsOf: fixtures.appendingPathComponent("Journeys.swift"), encoding: .utf8)]
    if environmentAccess == "SDK receiver override" {
        texts[ui] = try #require(texts[ui]).replacingOccurrences(of: "let app = XCUIApplication()",
            with: "let app: XCUIApplication = InterposedApplication()") + """

        @MainActor final class InterposedApplication: XCUIApplication {
            override var launchEnvironment: [String: String] {
                get { ["MODE": "settings"] }
                set {}
            }
        }
        """
    } else if !environmentAccess.isEmpty {
        texts[input] = try #require(texts[input]).replacingOccurrences(of: "fixtureText() -> String {",
            with: "fixtureText() -> String {\n    " + environmentAccess)
    }
    for (path, text) in texts { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
    func git(_ arguments: [String]) throws -> String {
        try CommandRunner.run("git", arguments, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit() throws -> String {
        _ = try git(["add", input, settings, ui, ".swift-test-selection.json"])
        _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "fixture"])
        return try git(["rev-parse", "HEAD"])
    }
    _ = try git(["init", "-q"])
    var mapping = UIFeatureMappings(version: 3, features: [
        .init(name: "launch", symbols: ["**fixtureText**"], tests: ["CheckoutUITests/Journeys"])
    ], runtimeDependencyPolicy: .declared)
    mapping.sourceLocationPolicy = .diagnosticLineColumn
    mapping.launchEnvironmentRules = [.init(target: "CheckoutUITests", applicationTarget: "App", source: input,
        sourceBlob: try git(["hash-object", input]), declaration: "Configuration.mode", key: "MODE", rationale: "Bound launch input")]
    try JSONEncoder().encode(mapping).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    let settingsText = try #require(texts[settings])
    try Data(settingsText.replacingOccurrences(of: "\"settings\"", with: "\"previous-settings\"").utf8)
        .write(to: root.appendingPathComponent(settings))
    let base = try commit()
    try Data(settingsText.utf8).write(to: root.appendingPathComponent(settings))
    let head = try commit()
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let sdk = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let testingPlugin = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing/libTestingMacros.dylib").path
    try #require(FileManager.default.fileExists(atPath: testingPlugin))
    let derived = root.appendingPathComponent("Derived"), store = derived.appendingPathComponent("Index.noindex/DataStore").path
    let tests = ["notes()", "relaunch()", "removeAfterRelaunch()", "removed()", "settings()", "unknown()"].map { "CheckoutUITests/Journeys/" + $0 }
    var current = XcodeTestGraph(targets: [
        .init(name: "App", productType: "com.apple.product-type.application", sourceFiles: [input, settings]),
        .init(name: "CheckoutUITests", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: [ui])
    ], tests: tests)
    current.modules = ["App": "App", "CheckoutUITests": "CheckoutUITests"]
    var graph = DependencyGraph(), tables: [String: Set<String>] = [:], invocations: [String: [String]] = [:]
    for (module, paths) in [("App", [input, settings]), ("CheckoutUITests", [ui])] {
        var outputs: [String: [String: String]] = [:]
        for path in paths {
            let file = root.appendingPathComponent(path), sil = root.appendingPathComponent(path + ".sil")
            let object = root.appendingPathComponent(path + ".o").path
            let dependencies = root.appendingPathComponent(path + ".d").path
            outputs[file.path] = ["object": object, "index-unit-output-path": object, "dependencies": dependencies]
            let args = ["-frontend", "-c", "-Onone", "-g", "-module-name", module, "-sdk", sdk,
                "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib",
                "-index-store-path", store, "-index-unit-output-path", object,
                "-emit-dependencies-path", dependencies, "-load-plugin-library", testingPlugin, "-primary-file", file.path] +
                paths.filter { $0 != path }.map { root.appendingPathComponent($0).path } +
                ["-sil-output-path", sil.path, "-o", object]
            _ = try CommandRunner.run(compiler, args, at: root)
            let parsed = try SILParser.parse(file: sil, module: module, sourceRoot: root)
            for (id, node) in parsed.functions where graph.functions[id] == nil || !node.regions.isEmpty { graph.functions[id] = node }
            for (key, values) in parsed.dispatchTargets { tables[key, default: []].formUnion(values) }
            current.sources[module + ":" + path] = .parse(try #require(texts[path]), path: path, module: module)
        }
        let outputMap = root.appendingPathComponent(module + ".outputs.json")
        try JSONEncoder().encode(outputs).write(to: outputMap)
        invocations[module] = [compiler, "-module-name", module,
            "-index-store-path", store, "-output-file-map", outputMap.path]
    }
    CompilerMacroInputs.annotate(&current.sources, invocations: invocations, root: root, freshDerived: derived)
    XcodeCompilerGraph.resolveDispatch(&graph, tables: tables)
    XcodeCompilerGraph.bind(tests: tests, modules: current.modules, sources: current.sources, graph: &graph)
    current.dependencies = graph
    current.mappings = mapping
    var runtime = XcodeRuntimeInventory(imports: ["App": [], "CheckoutUITests": []],
        hosts: ["CheckoutUITests": ["App", "CheckoutUITests"]])
    runtime.processes = ["CheckoutUITests": [.init(role: .uiRunner, modules: ["CheckoutUITests"]),
                                            .init(role: .applicationUnderTest, modules: ["App"])]]
    current.runtimeInventory = runtime
    let exported = root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: root, into: exported)
    let receipt = try CapturedGitExport.capture(root: root, revision: head, baseRevision: base, source: exported)
    var artifact = XcodeBuildArtifact(revision: head, context: [:], toolchain: "explicit test double", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Tests.xctestrun", products: [:])
    artifact.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [], gitExport: receipt)
    current.buildArtifact = artifact
    let changes = try GitChanges.readComparison(base: base, head: head, at: root)
    let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: root, mappingPath: ".swift-test-selection.json")
    func review(_ candidate: XcodeTestGraph, _ historical: XcodeHeadOnlySources = source) -> LaunchEnvironmentReview.Result {
        LaunchEnvironmentReview(current: candidate, source: historical, graph: candidate.dependencies ?? .init(),
            baseRevision: base, buildFailure: nil).evaluate()
    }
    let result = review(current), prefix = "CheckoutUITests/Journeys/"
    let decision = try #require(result.decisions.first)
    if !environmentAccess.isEmpty {
        #expect(decision.status == "unproven", "\(decision)")
        let reason = environmentAccess == "SDK receiver override" ? "application receiver override" : "mutable C environment storage"
        #expect(decision.reason.contains(reason), "\(decision)")
        #expect(result.contexts.isEmpty)
        return
    }
    #expect(decision.status == "validated", "\(decision)")
    #expect(decision.valuesByTest == [prefix + "notes()": ["notes"], prefix + "settings()": ["settings"],
                                    prefix + "relaunch()": ["notes", "settings"], prefix + "removed()": [],
                                    prefix + "removeAfterRelaunch()": ["settings"]], "\(decision)")
    #expect(decision.absentValueTests == [prefix + "removeAfterRelaunch()", prefix + "removed()"])
    #expect(Set(decision.unprovenTests.keys) == [prefix + "unknown()"])
    #expect(Set(result.contexts.keys) == Set(decision.valuesByTest.keys))
    for failure in ["legacyIndex", "SDKShadow", "missingProcess", "missingModule", "stalePin", "changedPolicy", "incompleteGraph", "buildDiagnostic", "missingCompilerReferences", "globalEnvironment", "unsupportedInput", "generatedInput", "unresolvedRole"] {
        var candidate = current
        switch failure {
        case "legacyIndex": candidate.sources["App:" + input]?.indexedEnvironmentInputs = nil
        case "SDKShadow":
            let point = try #require(candidate.sources["App:" + input]?.indexedEnvironmentInputs?.keys.first)
            candidate.sources["App:" + input]?.indexedEnvironmentInputs?[point] = ["s:Project.ProcessInfo"]
        case "missingProcess": candidate.runtimeInventory?.processes = nil
        case "missingModule": candidate.runtimeInventory?.imports.removeValue(forKey: "App")
        case "stalePin": candidate.mappings?.launchEnvironmentRules?[0].sourceBlob = String(repeating: "f", count: 40)
        case "changedPolicy": candidate.mappings?.launchEnvironmentRules?[0].key = "OTHER"
        case "incompleteGraph": candidate.dependencies?.diagnostics = ["Incomplete compiler capture"]
        case "buildDiagnostic": candidate.diagnostics = ["Unknown build input"]
        case "unsupportedInput": candidate.unsupportedSourceInputs = ["App": ["Unknown.swift"]]
        case "generatedInput":
            candidate.generatedSourceBoundaries = ["App": [.init(module: "App", logicalPath: "<DerivedData>/Generated.swift",
                contentDigest: "content", generatorIdentity: "generator", repositoryInputs: "inputs")]]
        case "unresolvedRole": candidate.unresolvedProductRoles = ["App": "Missing active product metadata"]
        case "missingCompilerReferences", "globalEnvironment":
            let function = try #require(candidate.dependencies?.functions.values.first { $0.module == "App" && $0.name == "fixtureText()" })
            if failure == "missingCompilerReferences" { candidate.dependencies?.functions[function.id]?.compilerReferences = nil }
            else { candidate.dependencies?.functions[function.id]?.stateAccesses?.insert("global:environ") }
        default: Issue.record("Unknown control")
        }
        let refusal = review(candidate)
        #expect(refusal.contexts.isEmpty, "\(failure)")
        #expect(refusal.decisions.first?.status == "unproven", "\(failure)")
        let reasons = ["unsupportedInput": "uninspected Swift input in App: Unknown.swift",
                       "generatedInput": "uninspected Swift input in App: <DerivedData>/Generated.swift",
                       "unresolvedRole": "unresolved product role for App: Missing active product metadata",
                       "incompleteGraph": "incomplete compiler graph: Incomplete compiler capture",
                       "buildDiagnostic": "incomplete head ownership: Unknown build input",
                       "changedPolicy": "policy differs between review revisions",
                       "missingProcess": "UI runner/application process ownership",
                       "missingModule": "UI runner/application process ownership"]
        if let reason = reasons[failure] {
            #expect(refusal.decisions.first?.reason.contains(reason) == true, "\(failure): \(refusal.decisions)")
        }
    }
}
