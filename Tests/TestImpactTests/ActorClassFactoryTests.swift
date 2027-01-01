// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["struct", "class", "inheritedClass"], ["macosx", "iphonesimulator"])
func compiledActorTestFactoriesKeepDeferredConstruction(kind: String, sdk: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("actor-factory-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing")
    let declaration = kind == "struct" ? "struct Cases" : (kind == "class" ? "final class Cases" : "final class Cases: Parent")
    let text = """
    import Foundation
    import Testing
    import XCTest
    @MainActor class Parent { init() {} }
    @MainActor @Suite \(declaration) {
        @Test func testOne() { #expect(true, "after") }
        @Test func testTwo() { #expect(true) }
    }
    """
    let platform = try CommandRunner.run("xcrun", ["--sdk", sdk, "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let sysroot = try CommandRunner.run("xcrun", ["--sdk", sdk, "--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let source = root.appendingPathComponent("Cases.swift"), sil = root.appendingPathComponent("UI.sil")
    try Data(text.utf8).write(to: source)
    let target = sdk == "macosx" ? [] : ["-target", "arm64-apple-ios17.0-simulator"]
    _ = try CommandRunner.run(compiler, ["-emit-sil", "-Onone", "-g", "-swift-version", "6", "-enable-testing",
        "-enable-experimental-feature", "DebugDescriptionMacro", "-module-name", "UI", "-sdk", sysroot,
        "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib",
        "-plugin-path", plugins.path] + target + [source.path, "-o", sil.path], at: root)
    let parsed = try SILParser.parse(file: sil, module: "UI", sourceRoot: root)
    let factories = parsed.functions.values.filter { $0.swiftTestingDiscoveryReferences != nil && $0.name.contains("testOne") }
    #expect(factories.count == 1)
    let factory = try #require(factories.first)
    #expect(factory.swiftTestingMetadataFactory == "member")
    #expect(factory.hasModeledDiscoveryInstructions == true)
    let selector = "$s7Testing26__xcTestCompatibleSelectory10ObjectiveC0E0VSgSSF"
    #expect(factory.swiftTestingDiscoveryReferences?.contains(selector) == (kind != "struct"))
    #expect(factory.swiftTestingDiscoveryReferences?.isSubset(of: SwiftTestingDiscoveryEffects.metadataCallees.union(factory.compilerReferences?.filter(SwiftTestingFactoryProof.isFactory) ?? [])) == true)
    // A selector string conversion must not make an eager custom trait pure.
    let effectful = text.replacingOccurrences(of: "@Test func testOne", with: "@Test(Marker()) func testOne") + """
    \nstruct Marker: TestTrait {
        init() { UserDefaults.standard.set(true, forKey: "eager-metadata-side-effect") }
    }
    """
    try Data(effectful.utf8).write(to: source)
    _ = try CommandRunner.run(compiler, ["-emit-sil", "-Onone", "-g", "-swift-version", "6", "-enable-testing",
        "-enable-experimental-feature", "DebugDescriptionMacro", "-module-name", "UI", "-sdk", sysroot,
        "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib",
        "-plugin-path", plugins.path] + target + [source.path, "-o", sil.path], at: root)
    let changed = try SILParser.parse(file: sil, module: "UI", sourceRoot: root)
    let changedFactory = try #require(changed.functions.values.first { $0.swiftTestingDiscoveryReferences != nil && $0.name.contains("testOne") })
    #expect(changedFactory.swiftTestingMetadataFactory == nil)
}
