// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private struct SDKRunnerFixture {
    let root: URL
    let products: URL
    let host: URL
    let bundle: URL
    let image: URL
    let run: URL
    let source: URL
    let compilerArguments: [String]

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("sdk-runner-" + UUID().uuidString)
        products = root.appendingPathComponent("Products")
        host = products.appendingPathComponent("FixtureRunner.app")
        bundle = host.appendingPathComponent("PlugIns/Fixture.xctest")
        image = host.appendingPathComponent("FixtureRunner")
        run = products.appendingPathComponent("Fixture.xctestrun")
        source = root.appendingPathComponent("Fixture.swift")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let directory = root
        func query(_ args: [String]) throws -> String {
            try CommandRunner.run("xcrun", args, at: directory).text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let platform = try query(["--sdk", "iphonesimulator", "--show-sdk-platform-path"])
        let sdk = try query(["--sdk", "iphonesimulator", "--show-sdk-path"])
        let agent = URL(fileURLWithPath: platform).appendingPathComponent("Developer/Library/Xcode/Agents/XCTRunner.app")
        var info = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: agent.appendingPathComponent("Info.plist")), format: nil) as? [String: Any])
        info["CFBundleExecutable"] = "FixtureRunner"
        info["CFBundleName"] = "FixtureRunner"
        info["CFBundleIdentifier"] = "example.sdkRunner." + UUID().uuidString
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: host.appendingPathComponent("Info.plist"))
        try FileManager.default.copyItem(at: agent.appendingPathComponent("PkgInfo"), to: host.appendingPathComponent("PkgInfo"))
        _ = try query(["lipo", agent.appendingPathComponent("XCTRunner").path, "-thin", "arm64", "-output", image.path])
        let compiler = try query(["--find", "swiftc"])
        let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
        compilerArguments = [compiler, "-module-name", "Fixture", "-parse-as-library", "-g", "-Onone", "-target", "arm64-apple-ios18.0-simulator",
            "-sdk", sdk, "-plugin-path", plugins.path, "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", source.path]
        try Data("import Testing\nstruct Fixture { @Test func independent() {} }\n".utf8).write(to: source)
        _ = try CommandRunner.run(compiler, Array(compilerArguments.dropFirst()) + ["-Xlinker", "-bundle", "-o", bundle.appendingPathComponent("Fixture").path], at: root)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Fixture", "CFBundlePackageType": "BNDL"], format: .binary, options: 0)
            .write(to: bundle.appendingPathComponent("Info.plist"))
        _ = try query(["codesign", "--force", "--sign", "-", bundle.path])
        let target: [String: Any] = ["BlueprintName": "UI", "TestHostPath": "__TESTROOT__/FixtureRunner.app", "IsUITestBundle": true,
            "IsXCTRunnerHostedTestBundle": true, "TestBundlePath": "__TESTHOST__/PlugIns/Fixture.xctest"]
        try PropertyListSerialization.data(fromPropertyList: ["TestConfigurations": [["TestTargets": [target]]]], format: .binary, options: 0).write(to: run)
        try sign()
    }

    func query(_ args: [String]) throws -> String {
        try CommandRunner.run("xcrun", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func sign() throws { _ = try query(["codesign", "--force", "--sign", "-", host.path]) }
    func capture() -> (records: [String: LinkedTestingRecords.Inventory]?, failures: [String]) {
        var failures: [String] = []
        let records = LinkedTestingRecords.capture(testRun: run, products: products, diagnostic: { _, value in failures.append(value) })
        return (records, failures)
    }
    var verified: Bool { LinkedTestingSDKRunner.verified(host, testBundle: bundle, at: root) }
}

@Test func nativeSDKUIRunnerRejectsCodeMetadataAndPluginSubstitution() throws {
    let fixture = try SDKRunnerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    #expect(fixture.verified)
    let positive = fixture.capture()
    #expect(positive.failures.isEmpty, "\(positive.failures)")
    #expect(positive.records?["UI"]?.sdkUIRunner == true)
    #expect(positive.records?["UI"]?.records.isEmpty == false)
    let originalRun = try Data(contentsOf: fixture.run)
    var runInfo = try #require(PropertyListSerialization.propertyList(from: originalRun, format: nil) as? [String: Any])
    let configurations = try #require(runInfo["TestConfigurations"] as? [[String: Any]])
    let hostless: [String: Any] = ["BlueprintName": "UI", "TestBundlePath": "__TESTROOT__/FixtureRunner.app/PlugIns/Fixture.xctest"]
    runInfo["TestConfigurations"] = configurations + [["TestTargets": [hostless]]]
    try PropertyListSerialization.data(fromPropertyList: runInfo, format: .binary, options: 0).write(to: fixture.run)
    let conflicting = fixture.capture()
    #expect(conflicting.records == [:])
    #expect(conflicting.failures.contains { $0.contains("Conflicting test process roles") })
    try originalRun.write(to: fixture.run)
    let originalImage = try Data(contentsOf: fixture.image)
    let originalNormalized = try #require(LinkedTestingSDKRunner.normalized(originalImage))
    let layout = try fixture.query(["otool", "-l", fixture.image.path])
    let textSection = try #require(layout.components(separatedBy: "Section").first { $0.contains("sectname __text\n") && $0.contains("segname __TEXT\n") })
    let offsetLine = try #require(textSection.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }.first { $0.first == "offset" })
    let codeOffset = try #require(offsetLine.last.flatMap { Int($0) })
    var changed = originalImage
    changed[codeOffset] ^= 1
    #expect(LinkedTestingSDKRunner.normalized(changed) != originalNormalized)
    try changed.write(to: fixture.image)
    try fixture.sign() // A valid new ad-hoc signature cannot authorize changed code.
    _ = try fixture.query(["codesign", "--verify", fixture.host.path])
    #expect(!fixture.verified)
    #expect(fixture.capture().records == [:])
    try originalImage.write(to: fixture.image)
    try fixture.sign()
    #expect(fixture.verified)

    let infoURL = fixture.host.appendingPathComponent("Info.plist"), originalInfo = try Data(contentsOf: infoURL)
    var info = try #require(PropertyListSerialization.propertyList(from: originalInfo, format: nil) as? [String: Any])
    info["NSPrincipalClass"] = "InjectedPrincipal"
    try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: infoURL)
    try fixture.sign()
    #expect(!fixture.verified)
    try originalInfo.write(to: infoURL)
    try fixture.sign()
    #expect(fixture.verified)
    let extra = fixture.host.appendingPathComponent("PlugIns/Unregistered.xctest")
    try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: false)
    #expect(!fixture.verified)
    #expect(fixture.capture().records == [:])
    try FileManager.default.removeItem(at: extra)
    #expect(fixture.verified)
    #expect(!LinkedTestingSDKRunner.verified(fixture.host, testBundle: extra, at: fixture.root))
    let relocated = fixture.products.appendingPathComponent("Moved.xctest")
    try FileManager.default.moveItem(at: fixture.bundle, to: relocated)
    try FileManager.default.createSymbolicLink(at: fixture.bundle, withDestinationURL: relocated)
    #expect(!fixture.verified)
    #expect(fixture.capture().records == [:])
    try FileManager.default.removeItem(at: fixture.bundle)
    try FileManager.default.moveItem(at: relocated, to: fixture.bundle)
    #expect(fixture.verified)
    #expect(LinkedTestingSDKRunner.normalized(Data()) == nil)
    for count in [4, 31, 32, originalImage.count - 1] {
        #expect(LinkedTestingSDKRunner.normalized(Data(originalImage.prefix(count))) == nil)
    }
    for offset in [16, 20] {
        var malformed = originalImage
        malformed.replaceSubrange(offset..<(offset + 4), with: [0xff, 0xff, 0xff, 0xff])
        #expect(LinkedTestingSDKRunner.normalized(malformed) == nil)
    }
}

@Test func nativeSDKUIRunnerDiscoveryRemainsSeparateFromApplicationEffects() throws {
    let fixture = try SDKRunnerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try checkSDKRunnerDiscovery(fixture)
}

private func checkSDKRunnerDiscovery(_ fixture: SDKRunnerFixture) throws {
    let compiler = try #require(fixture.compilerArguments.first)
    let sil = fixture.root.appendingPathComponent("Fixture.sil")
    _ = try CommandRunner.run(compiler, Array(fixture.compilerArguments.dropFirst()) + ["-emit-sil", "-whole-module-optimization", "-o", sil.path], at: fixture.root)
    let parsed = try SILParser.parse(file: sil, module: "Fixture", sourceRoot: fixture.root)
    let owned = try SILOwnership.resolve(parsed, module: "Fixture", compiler: compiler, directory: fixture.root)
    var graph = DependencyGraph(functions: owned.functions)
    let linked = fixture.capture()
    #expect(linked.failures.isEmpty, "\(linked.failures)")
    XcodeCompilerGraph.resolveDispatch(&graph, tables: owned.dispatchTargets, compiler: compiler, linkedTestingRecords: linked.records)
    let test = "UI/Fixture/independent()"
    let source = SwiftSourceSnapshot.parse(try String(contentsOf: fixture.source, encoding: .utf8), path: "Fixture.swift", module: "Fixture")
    XcodeCompilerGraph.bind(tests: [test], modules: ["UI": "Fixture"], sources: ["Fixture:Fixture.swift": source], graph: &graph)
    var current = XcodeTestGraph(targets: [.init(name: "UI", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["Fixture.swift"])], tests: [test])
    current.modules = ["UI": "Fixture"]
    var runtime = XcodeRuntimeInventory(imports: ["Fixture": [], "Application": []], hosts: ["UI": ["Fixture", "Application"]])
    runtime.processes = ["UI": [.init(role: .uiRunner, modules: ["Fixture"]), .init(role: .applicationUnderTest, modules: ["Application"])]]
    current.runtimeInventory = runtime
    // A modeled execution edge must not disappear with agent proof.
    graph.functions["application-effect"] = .init(id: "application-effect", module: "Application", name: "effect", regions: [])
    let entry = try #require(graph.functions.values.first { $0.name == "Fixture.independent()" }?.id)
    graph.functions[entry]?.dependencies.insert("application-effect")
    current.dependencies = graph
    for bytes in [try GraphArchive.encode(current), try JSONEncoder().encode(current)] {
        let restored = try GraphArchive.decode(bytes), copy = try #require(restored.dependencies)
        let audit = SwiftTestingProcessAudit(target: "UI", current: restored, graph: copy)
        #expect(audit.failure == nil, "\(audit.failure ?? "")")
        #expect(audit.modules == ["Fixture"])
        #expect(audit.processModules?["applicationUnderTest"] == ["Application"])
        #expect(copy.swiftTestingSDKRunnerTargets == ["UI"])
        #expect(copy.dependencyPath(from: copy.tests[test] ?? [], to: ["application-effect"]) != nil)
        for mutation in ["missing", "otherTarget", "oldVersion", "missingRoles", "sameProcess"] {
            var stale = restored, changed = copy
            switch mutation {
            case "missing": changed.swiftTestingSDKRunnerTargets = nil
            case "otherTarget": changed.swiftTestingSDKRunnerTargets = ["Other"]
            case "oldVersion": changed.swiftTestingProcessInventoryVersion = LinkedTestingRecords.inventoryVersion - 1
            case "missingRoles": stale.runtimeInventory?.processes = nil
            default: stale.runtimeInventory?.processes = ["UI": [.init(role: .appHosted, modules: ["Fixture", "Application"])]]
            }
            #expect(SwiftTestingProcessAudit(target: "UI", current: stale, graph: changed).failure != nil, "\(mutation)")
        }
    }
}
