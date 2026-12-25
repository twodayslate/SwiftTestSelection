// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["UIView", "UIButton"], [false, true])
func linkedUIKitInstancesDoNotGrantStartupOrInitializerPurity(family: String, classHook: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("passive-uikit-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ args: [String]) throws -> String {
        try CommandRunner.run("xcrun", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let sdk = try query(["--sdk", "iphonesimulator", "--show-sdk-path"])
    let platform = try query(["--sdk", "iphonesimulator", "--show-sdk-platform-path"])
    let compiler = try query(["--find", "swiftc"])
    let plugin = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing/libTestingMacros.dylib").path
    let source = root.appendingPathComponent("Fixture.swift"), object = root.appendingPathComponent("Fixture.o")
    let sil = root.appendingPathComponent("Fixture.sil"), image = root.appendingPathComponent("Fixture")
    let text = """
    import UIKit
    import Testing
    final class PassiveFixture: \(family) {
        override init(frame: CGRect) {
            super.init(frame: frame)
            UserDefaults.standard.set(true, forKey: "constructed")
        }
        required init?(coder: NSCoder) { nil }
        \(classHook ? "@objc class func discoveryHook() {}" : "")
    }
    @Test func independent() { #expect(true) }
    @MainActor @Test func construct() { _ = PassiveFixture(frame: .zero) }
    """
    try Data(text.utf8).write(to: source)
    let flags = ["-sdk", sdk, "-target", "arm64-apple-ios26.0-simulator", "-module-name", "Fixture",
        "-parse-as-library", "-g", "-Onone", "-F", platform + "/Developer/Library/Frameworks",
        "-I", platform + "/Developer/usr/lib"]
    _ = try CommandRunner.run(compiler, ["-frontend", "-c"] + flags + ["-load-plugin-library", plugin,
        "-primary-file", source.path, "-sil-output-path", sil.path, "-o", object.path], at: root)
    _ = try CommandRunner.run(compiler, flags + [object.path, "-emit-library", "-Xlinker", "-bundle", "-o", image.path], at: root)
    let layout = try query(["otool", "-l", image.path])
    var failures: [String] = []
    let inventory = LinkedTestingRecords.inspectImage(image, layout: layout, plainCases: [], diagnostic: { failures.append($0) })
    if classHook {
        #expect(inventory == nil)
        #expect(failures.joined().contains("discoveryHook"))
    } else {
        #expect(inventory?.records.count == 2, "\(failures)")
        #expect(failures.isEmpty)
    }
    // The metadata inventory must preserve the effectful constructor and its
    // caller. Registering a class is separate from executing its initializer.
    let parsed = try SILOwnership.resolve(SILParser.parse(file: sil, module: "Fixture", sourceRoot: root),
        module: "Fixture", compiler: compiler, directory: root)
    let initializer = try #require(parsed.functions.values.first { $0.name == "PassiveFixture.init(frame:)" })
    let consumer = try #require(parsed.functions.values.first { $0.name == "construct()" })
    var graph = DependencyGraph(functions: parsed.functions, tests: ["construct": [consumer.id]])
    XcodeCompilerGraph.resolveDispatch(&graph, tables: parsed.dispatchTargets,
        externalWitnesses: parsed.externalWitnesses ?? [:], projectModules: ["Fixture"])
    let allocator = try #require(graph.functions.values.first { $0.name == "PassiveFixture.__allocating_init(frame:)" })
    #expect(graph.dependencyPath(from: [consumer.id], to: [allocator.id]) != nil)
    #expect(allocator.dynamicDeclarations.contains("PassiveFixture.init"))
    #expect(!SwiftTestingRuntimeProof.bounded([allocator.id], in: graph))
    #expect(!SwiftTestingRuntimeProof.bounded([initializer.id], in: graph))
}
