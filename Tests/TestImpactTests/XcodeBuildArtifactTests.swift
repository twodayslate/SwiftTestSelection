// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

private func artifactTemporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("artifact tests \(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.standardizedFileURL.resolvingSymlinksInPath()
}

@Test func productManifestIsRelativeRelocatableAndDetectsChanges() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let products = root.appendingPathComponent("Products")
    let app = products.appendingPathComponent("Nested/App.app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try Data("binary".utf8).write(to: app.appendingPathComponent("App"))
    try Data("run".utf8).write(to: products.appendingPathComponent("Plan.xctestrun"))
    let before = try ArtifactFiles.manifest(at: products)
    #expect(Set(before.keys) == ["Nested/App.app/App", "Plan.xctestrun"])
    let moved = root.appendingPathComponent("Moved Products")
    try FileManager.default.copyItem(at: products, to: moved)
    #expect(try ArtifactFiles.manifest(at: moved) == before)
    try Data("modified".utf8).write(to: moved.appendingPathComponent("Plan.xctestrun"))
    #expect(try ArtifactFiles.manifest(at: moved) != before)
    try FileManager.default.removeItem(at: moved.appendingPathComponent("Plan.xctestrun"))
    #expect(try ArtifactFiles.manifest(at: moved) != before)
    try Data("run".utf8).write(to: moved.appendingPathComponent("Plan.xctestrun"))
    try Data("extra".utf8).write(to: moved.appendingPathComponent("extra"))
    #expect(try ArtifactFiles.manifest(at: moved) != before)
}

@Test func productManifestPreservesInternalLinksAndRejectsEscapes() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("binary".utf8).write(to: root.appendingPathComponent("binary"))
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("alias").path, withDestinationPath: "binary")
    #expect(try ArtifactFiles.manifest(at: root)["alias"] == "symlink:binary")
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("escape").path, withDestinationPath: "/etc/hosts")
    #expect(throws: ImpactError.self) { try ArtifactFiles.manifest(at: root) }
}

@Test func capturedExecutionUsesOnlyExistingProductsAndExactIDs() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let config = XcodeConfiguration(container: .project, path: root.appendingPathComponent("App.xcodeproj"), scheme: "App", destination: "platform=iOS Simulator,name=iPhone 17 Pro")
    let analysis = XcodeAnalysis(options: config)
    let args = try analysis.artifactExecutionArguments(tests: ["UI/Class/testOne()"], xctestrun: root.appendingPathComponent("Plan.xctestrun"), resultBundle: root.appendingPathComponent("Results.xcresult"))
    #expect(args.first == "test-without-building")
    #expect(!args.contains("-project") && !args.contains("-scheme") && !args.contains("build-for-testing"))
    #expect(args.last == "-only-testing:UI/Class/testOne()")
    #expect(throws: ImpactError.self) { try analysis.artifactExecutionArguments(tests: ["UI"], xctestrun: root, resultBundle: root) }
    #expect(throws: ImpactError.self) { try analysis.artifactExecutionArguments(tests: [], xctestrun: root, resultBundle: root) }
}

@Test func additionalXcodebuildArgumentsPreserveTokensAcrossBuildAndExecution() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    var config = XcodeConfiguration(container: .project, path: root.appendingPathComponent("App.xcodeproj"), scheme: "App", destination: "simulator")
    let extra = ["-skipMacroValidation", "-maximum-concurrent-test-simulator-destinations", "1", "CUSTOM_SETTING=value with spaces;$(literal)"]
    let original = try config.arguments(action: "build-for-testing", derivedData: root)
    #expect(!original.contains("-skipMacroValidation"))
    config.additionalXcodebuildArguments = extra
    for action in ["build-for-testing", "test", "test-without-building"] {
        #expect(try Array(config.arguments(action: action, derivedData: root).suffix(extra.count)) == extra)
    }
    let analysis = XcodeAnalysis(options: config)
    let args = try analysis.artifactExecutionArguments(tests: ["UI/Suite/testOne()"], xctestrun: root.appendingPathComponent("Plan.xctestrun"), resultBundle: root)
    #expect(Array(args.dropLast().suffix(extra.count)) == extra)
    #expect(args.last == "-only-testing:UI/Suite/testOne()")
}

@Test func additionalXcodebuildArgumentsCannotOverrideCaptureOrSelection() throws {
    for argument in ["clean", "build", "-derivedDataPath", "-project=Other.xcodeproj", "-only-testing:UI/Suite", "-showBuildSettings",
                     "OTHER_SWIFT_FLAGS=-O", "MTL_COMPILER_FLAGS[sdk=iphone*]=", "SWIFT_EXEC=/tmp/compiler", "@hidden-arguments", "", "bad\narg"] {
        #expect(throws: ImpactError.self) { try XcodebuildArguments.validate([argument]) }
    }
}

@Test func additionalXcodebuildArgumentsAreAnOrderedArtifactAndCacheIdentity() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    var config = XcodeConfiguration(container: .project, path: root.appendingPathComponent("App.xcodeproj"), scheme: "App", destination: "simulator")
    let standard = XcodeAnalysis(options: config)
    var legacy = try standard.artifactContext(root: root)
    legacy["sdkAndArchitecture"] = "Debug|sdk|simulator|arm64"
    legacy.removeValue(forKey: "xcodebuildArguments")
    let old = capturedGraph("class Suite: XCTestCase { func testOne() {} }", revision: "head", context: legacy)
    _ = try standard.validateArtifactGraph(old, root: root)
    config.additionalXcodebuildArguments = ["-skipMacroValidation", "CUSTOM_SETTING=one"]
    let optedIn = XcodeAnalysis(options: config)
    var context = try optedIn.artifactContext(root: root)
    context["sdkAndArchitecture"] = legacy["sdkAndArchitecture"]
    #expect(try XcodeGraphCache.key(context) != XcodeGraphCache.key(legacy))
    let graph = capturedGraph("class Suite: XCTestCase { func testOne() {} }", revision: "head", context: context)
    _ = try optedIn.validateArtifactGraph(graph, root: root)
    #expect(throws: ImpactError.self) { try standard.validateArtifactGraph(graph, root: root) }
    #expect(throws: ImpactError.self) { try optedIn.validateArtifactGraph(old, root: root) }
    config.additionalXcodebuildArguments.reverse()
    let reordered = XcodeAnalysis(options: config)
    #expect(try XcodeGraphCache.key(reordered.artifactContext(root: root)) != XcodeGraphCache.key(context))
    #expect(throws: ImpactError.self) { try reordered.validateArtifactGraph(graph, root: root) }
}

@Test func unhostedSimulatorTestsAcceptOnlyTheToolchainXCTestAgent() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("Plan.xctestrun")
    let agent = "__PLATFORMS__/iPhoneSimulator.platform/Developer/Library/Xcode/Agents/xctest"
    func write(bundle: String = "__TESTROOT__/Tests.xctest", host: String, dependencies: [String] = []) throws {
        let value: [String: Any] = ["__xctestrun_metadata__": ["FormatVersion": 2], "TestPlan": ["Name": "All"],
            "TestConfigurations": [["TestTargets": [["TestBundlePath": bundle, "TestHostPath": host,
                                                     "DependentProductPaths": dependencies]]]]]
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: file)
    }
    try write(host: agent)
    try ArtifactFiles.validateTestRun(file, plan: "All")
    for host in [agent + "/../other", agent + "-other", "/tmp/xctest", "__PLATFORMS__/Other.platform/xctest"] {
        try write(host: host)
        #expect(throws: ImpactError.self) { try ArtifactFiles.validateTestRun(file, plan: "All") }
    }
    try write(bundle: agent, host: agent)
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateTestRun(file, plan: "All") }
    try write(host: agent, dependencies: [agent])
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateTestRun(file, plan: "All") }
}

private func capturedGraph(_ text: String, revision: String, context: [String: String]) -> XcodeTestGraph {
    let snapshot = SwiftSourceSnapshot.parse(text, path: "Tests.swift", module: "UI")
    let test = "UI/Suite/testOne()"
    let node = FunctionNode(id: "entry", module: "UI", name: "Suite.testOne()", regions: [snapshot.units.first { $0.kind == "function" }!.region])
    var graph = XcodeTestGraph(targets: [XcodeTarget(name: "UI", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["Tests.swift"])], tests: [test])
    graph.sources = ["Tests.swift": snapshot]
    graph.modules = ["UI": "UI"]
    graph.dependencies = DependencyGraph(functions: ["entry": node], tests: [test: ["entry"]])
    graph.buildArtifact = XcodeBuildArtifact(revision: revision, context: context, toolchain: "toolchain",
        buildLogDigest: "log", buildSettingsDigest: "settings", productsDirectory: "/missing-products",
        xctestrun: "Plan.xctestrun", products: ["Plan.xctestrun": "digest"])
    return graph
}

@Test func cachedSelectionChecksProvenanceAndNeedsNeitherProductsNorCleanWorktree() async throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    @discardableResult func git(_ args: String...) throws -> String {
        try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    try git("init", "-q"); try git("config", "user.name", "Test"); try git("config", "user.email", "test@example.invalid")
    let before = "class Suite: XCTestCase {\n func testOne() { print(1) }\n}"
    let after = before.replacingOccurrences(of: "print(1)", with: "print(2)")
    let file = root.appendingPathComponent("Tests.swift")
    try before.write(to: file, atomically: true, encoding: .utf8)
    try git("add", "."); try git("commit", "-qm", "Base")
    let base = try git("rev-parse", "HEAD")
    try after.write(to: file, atomically: true, encoding: .utf8)
    try git("add", "."); try git("commit", "-qm", "Head")
    let head = try git("rev-parse", "HEAD")
    try "invalid Swift".write(to: file, atomically: true, encoding: .utf8)
    let config = XcodeConfiguration(container: .project, path: root.appendingPathComponent("App.xcodeproj"), scheme: "App", destination: "simulator")
    let analysis = XcodeAnalysis(options: config)
    var context = try analysis.artifactContext(root: root)
    context["sdkAndArchitecture"] = "Debug|sdk|simulator|arm64"
    let old = capturedGraph(before, revision: base, context: context)
    let new = capturedGraph(after, revision: head, context: context)
    let report = try analysis.select(base: base, baseGraph: old, headGraph: new)
    #expect(report.selectedTests == new.tests && report.headRevision == head && report.diagnostics.isEmpty)
    #expect(report.buildArtifactID == new.buildArtifact!.id)
    let supplemented = try await analysis.selectWithAI(configuration: .init()) { selector in
        try selector.select(base: base, baseGraph: old, headGraph: new)
    }
    #expect(supplemented.selectedTests == report.selectedTests)
    #expect(supplemented.buildArtifactID == report.buildArtifactID)
    #expect(supplemented.aiSelection?.status == "not-needed")
    #expect(supplemented.aiSelection?.evaluation == nil)
    let empty = try analysis.select(base: head, baseGraph: new, headGraph: new)
    #expect(empty.selectedTests.isEmpty)
    #expect(try analysis.run(empty, using: new) == 0)
    #expect(try analysis.select(base: head, fullSuite: true, baseGraph: new, headGraph: new).selectedTests == new.tests)
    #expect(throws: ImpactError.self) { try analysis.select(base: head, baseGraph: old, headGraph: new) }
    for variation in ["legacy", "schema", "toolchain", "runtimes", "scheme", "sdk", "revision"] {
        var bad = new
        switch variation {
        case "legacy": bad.buildArtifact = nil
        case "schema": bad.buildArtifact!.schemaVersion = 42
        case "toolchain": bad.buildArtifact!.toolchain = "different"
        case "runtimes": bad.buildArtifact!.simulatorRuntimes = "different"
        case "scheme": bad.buildArtifact!.context["scheme"] = "Other"
        case "sdk": bad.buildArtifact!.context["sdkAndArchitecture"] = "other SDK"
        default: bad.buildArtifact!.revision = base
        }
        #expect(throws: ImpactError.self) { try analysis.select(base: base, baseGraph: old, headGraph: bad) }
    }
    var foreignReport = report
    foreignReport.headRevision = base
    #expect(throws: ImpactError.self) { try analysis.run(foreignReport, using: new) }
    #expect(throws: ImpactError.self) { try analysis.run(report, using: new) }
    foreignReport = report
    foreignReport.buildArtifactID = old.buildArtifact!.id
    #expect(throws: ImpactError.self) { try analysis.run(foreignReport, using: new) }
}

@Test func captureRequiresCleanCorrectRevisionAndFreshInputs() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    @discardableResult func git(_ args: String...) throws -> String {
        try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    try git("init", "-q"); try git("config", "user.name", "Test"); try git("config", "user.email", "test@example.invalid")
    let source = root.appendingPathComponent("Code.swift"), log = root.appendingPathComponent("build.log")
    try "build.log\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
    try "func value() {}".write(to: source, atomically: true, encoding: .utf8)
    try git("add", "."); try git("commit", "-qm", "Base")
    let revision = try git("rev-parse", "HEAD")
    try "log".write(to: log, atomically: true, encoding: .utf8)
    try ArtifactFiles.validateCheckout(root: root, revision: revision, buildLog: log)
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateCheckout(root: root, revision: "wrong", buildLog: log) }
    try "dirty".write(to: source, atomically: true, encoding: .utf8)
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateCheckout(root: root, revision: revision, buildLog: log) }
    try git("restore", ".")
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: log.path)
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateCheckout(root: root, revision: revision, buildLog: log) }
}

@Test func capturedTestRunRejectsWrongPlansAndEscapingProductPaths() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("Plan.xctestrun")
    func write(path: String, version: Int = 2) throws {
        let value: [String: Any] = ["__xctestrun_metadata__": ["FormatVersion": version], "TestPlan": ["Name": "All"], "ContainerInfo": ["SchemeName": "App"],
            "TestConfigurations": [["TestTargets": [["TestBundlePath": path]]]]]
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: file)
    }
    try write(path: "__TESTROOT__/Tests.xctest")
    try ArtifactFiles.validateTestRun(file, plan: "All", scheme: "App")
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateTestRun(file, plan: "All", scheme: "Other") }
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateTestRun(file, plan: "Other") }
    for path in ["/other/Tests.xctest", "__TESTROOT__/../Tests.xctest"] {
        try write(path: path)
        #expect(throws: ImpactError.self) { try ArtifactFiles.validateTestRun(file, plan: "All") }
    }
    try write(path: "__TESTROOT__/Tests.xctest", version: 42)
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateTestRun(file, plan: "All") }
}

@Test func savedGraphsRemainDecodableWithoutArtifactMetadata() throws {
    var graph = capturedGraph("class Suite: XCTestCase { func testOne() {} }", revision: "old", context: [:])
    graph.buildArtifact = nil
    let decoded = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(graph))
    #expect(decoded.buildArtifact == nil && decoded.tests == graph.tests)
}

@Test func captureLogAndSettingsMustMatchRequestedBuild() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let project = root.appendingPathComponent("App.xcodeproj"), derived = root.appendingPathComponent("DerivedData")
    var config = XcodeConfiguration(container: .project, path: project, scheme: "App", destination: "platform=iOS Simulator,name=iPhone", configuration: "Debug")
    let log = """
    Command line invocation:
        /Xcode/xcodebuild build-for-testing -project "\(project.path)" -scheme App -destination "\(config.destination)" -derivedDataPath "\(derived.path)"
    ** TEST BUILD SUCCEEDED **
    """
    try ArtifactFiles.validateBuildLog(log, options: config, root: root, derived: derived)
    let extra = ["-skipMacroValidation", "CUSTOM_SETTING=value with spaces"]
    let customLog = log.replacingOccurrences(of: " -scheme App", with: " -skipMacroValidation \"CUSTOM_SETTING=value with spaces\" -scheme App")
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateBuildLog(customLog, options: config, root: root, derived: derived) }
    config.additionalXcodebuildArguments = extra
    try ArtifactFiles.validateBuildLog(customLog, options: config, root: root, derived: derived)
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateBuildLog(log, options: config, root: root, derived: derived) }
    config.additionalXcodebuildArguments = []
    for bad in [log.replacingOccurrences(of: "-scheme App", with: "-scheme Other"), log + "\n" + log, "filtered output"] {
        #expect(throws: ImpactError.self) { try ArtifactFiles.validateBuildLog(bad, options: config, root: root, derived: derived) }
    }
    let values = ["SRCROOT": root.path, "TARGET_TEMP_DIR": derived.appendingPathComponent("Build/Intermediates.noindex/App").path,
                  "CONFIGURATION": "Debug", "SDK_NAME": "iphonesimulator26.5", "PLATFORM_NAME": "iphonesimulator", "ARCHS": "arm64"]
    try ArtifactFiles.validateSettings([XcodeBuildSettings(buildSettings: values)], options: config, root: root, derived: derived)
    let releaseLog = log.replacingOccurrences(of: "-scheme App", with: "-scheme App -configuration Release")
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateBuildLog(releaseLog, options: config, root: root, derived: derived, settings: [XcodeBuildSettings(buildSettings: values)]) }
    var incomplete = values; incomplete.removeValue(forKey: "ARCHS")
    #expect(throws: ImpactError.self) { try ArtifactFiles.validateSettings([XcodeBuildSettings(buildSettings: incomplete)], options: config, root: root, derived: derived) }
    for field in ["SRCROOT", "TARGET_TEMP_DIR", "CONFIGURATION"] {
        var bad = values; bad[field] = "/unrelated"
        #expect(throws: ImpactError.self) { try ArtifactFiles.validateSettings([XcodeBuildSettings(buildSettings: bad)], options: config, root: root, derived: derived) }
    }
}

@Test func retainedFileHashesPreserveArchiveBytesAndReadChanges() throws {
    let root = try artifactTemporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("header.h")
    for (contents, expected) in [
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    ] {
        let bytes = Data(contents.utf8)
        try bytes.write(to: source)
        #expect(XcodeGraphCache.digest(bytes) == expected)
        #expect(try ArtifactFiles.digest(source) == expected)
    }
    let data = Data(repeating: 0xff, count: 1_048_577)
    try data.write(to: source)
    #expect(try ArtifactFiles.digest(source) == XcodeGraphCache.digest(data))
}

@Test func retainedCompilerInputPathRejectsLiveRedirection() throws {
    let fm = FileManager.default
    let root = try artifactTemporary()
    defer { try? fm.removeItem(at: root) }
    let directory = root.appendingPathComponent("headers")
    let file = directory.appendingPathComponent("control.h")
    let copy = root.appendingPathComponent("same bytes")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    try Data("unchanged".utf8).write(to: file)
    try fm.copyItem(at: directory, to: copy)
    #expect(PackageClangInputs.regular(file.path))
    #expect(!PackageClangInputs.regular(directory.path))
    #expect(!PackageClangInputs.regular(directory.path + "/../headers/control.h"))
    #expect(!PackageClangInputs.regular(file.path + "\0tail"))
    try fm.removeItem(at: file)
    try fm.createSymbolicLink(at: file, withDestinationURL: copy.appendingPathComponent("control.h"))
    #expect(!PackageClangInputs.regular(file.path))
    try fm.removeItem(at: directory)
    try fm.createSymbolicLink(at: directory, withDestinationURL: copy)
    #expect(!PackageClangInputs.regular(file.path))
}
