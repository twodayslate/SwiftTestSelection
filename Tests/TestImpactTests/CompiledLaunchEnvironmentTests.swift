// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax
import Testing
@testable import TestImpact

@Test func capturedLaunchInputsRequireExactSDKIndexIdentities() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("launch-sdk-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Fixture.swift", module = "LaunchFixture"
    let file = root.appendingPathComponent(path)
    let text = """
    import Foundation
    import XCUIAutomation
    enum Configuration {
        static let mode = ProcessInfo.processInfo.environment["MODE"]
    }
    @MainActor func journey() {
        let app = XCUIApplication()
        app.launchEnvironment["MODE"] = "settings"
        app.launch()
        app.terminate()
        app.launchEnvironment["RESET"] = "0"
        app.launch()
    }
    """
    try text.write(to: file, atomically: true, encoding: .utf8)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let sdk = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let derived = root.appendingPathComponent("Derived")
    let store = derived.appendingPathComponent("Index.noindex/DataStore").path
    let object = root.appendingPathComponent("Fixture.o").path
    let sil = root.appendingPathComponent("Fixture.sil")
    _ = try CommandRunner.run(compiler, ["-frontend", "-c", "-Onone", "-g", "-module-name", module,
        "-sdk", sdk, "-F", platform + "/Developer/Library/Frameworks", "-index-store-path", store,
        "-index-unit-output-path", object, "-primary-file", file.path, "-sil-output-path", sil.path, "-o", object], at: root)
    let outputs = root.appendingPathComponent("outputs.json")
    try JSONEncoder().encode([file.path: ["object": object, "index-unit-output-path": object]]).write(to: outputs)
    var sources = [module + ":" + path: SwiftSourceSnapshot.parse(text, path: path, module: module)]
    CompilerMacroInputs.annotate(&sources, invocations: [module: [compiler, "-module-name", module,
        "-index-store-path", store, "-output-file-map", outputs.path]], root: root, freshDerived: derived)
    let snapshot = try #require(sources[module + ":" + path])
    let inputSites = try #require(snapshot.environmentInputSites)
    let bindings = try #require(snapshot.indexedEnvironmentInputs)
    for (point, role) in inputSites { #expect(LaunchEnvironmentSyntax.binds(bindings[point], to: LaunchEnvironmentSyntax.inputUSRs[role]), "\(role): \(bindings[point] ?? [])") }
    let launchSites = try #require(snapshot.launchOperationSites)
    let launchBindings = try #require(snapshot.indexedLaunchOperations)
    #expect(launchSites.count == 4)
    for (point, operation) in launchSites { #expect(LaunchEnvironmentSyntax.binds(launchBindings[point], to: LaunchEnvironmentSyntax.launchUSRs[operation]), "\(operation): \(launchBindings[point] ?? [])") }
    let tree = Parser.parse(source: text)
    #expect(LaunchEnvironmentSyntax.sdkInputIsBound(snapshot, in: tree, path: path))
    var legacy = snapshot; legacy.indexedEnvironmentInputs = nil
    #expect(!LaunchEnvironmentSyntax.sdkInputIsBound(legacy, in: tree, path: path))
    for point in inputSites.keys {
        var shadowed = snapshot
        shadowed.indexedEnvironmentInputs?[point] = ["s:Project.lookalike"]
        #expect(!LaunchEnvironmentSyntax.sdkInputIsBound(shadowed, in: tree, path: path))
    }
    let parsed = try SILParser.parse(file: sil, module: module, sourceRoot: root)
    let entry = try #require(parsed.functions.values.first { $0.name == "journey()" })
    let locations = SourceLocationConverter(fileName: path, tree: tree)
    let function = try #require(tree.statements.compactMap { $0.item.as(FunctionDeclSyntax.self) }.first)
    let body = try #require(function.body)
    let proof = try #require(LaunchEnvironmentSyntax.inspect(body, key: "MODE", locations: locations, path: path))
    let sites = try #require(entry.dynamicCallSites)
    let envSites = Set(sites.filter { $0.hasPrefix("objc_method XCUIApplication.launchEnvironment!") }.map {
        $0.split(separator: "\t").dropFirst().joined(separator: "\t")
    })
    let accesses = try #require(LaunchEnvironmentSyntax.environmentAccesses(Syntax(body), key: "MODE", locations: locations, path: path))
    for site in envSites { #expect(accesses.compilerSites.filter { $0.value.contains(site) }.count == 1) }
    #expect(Set(accesses.compilerSites.filter { !$0.value.isDisjoint(with: envSites) }.keys) == proof.environmentSites)
    let launches = Set(sites.filter { $0.hasPrefix("objc_method XCUIApplication.launch!") }.map {
        $0.split(separator: "\t").dropFirst().joined(separator: "\t")
    })
    #expect(launches == Set(proof.launches.keys))
}
