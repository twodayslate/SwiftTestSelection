// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["#expect(processExitsWith: .success) {}", "#expect(throws: Error.self) {}",
                  "#require(throws: Error.self) {}", "#expect(true) {}", "#custom(true)"])
func helperMacroBodiesRejectRegistrationAndCallbackOverloads(expression: String) {
    let file = SwiftSourceSnapshot.parse("func helper() { " + expression + " }", path: "Helper.swift", module: "UI")
    #expect(file.units.allSatisfy { !$0.isSwiftTestingHelperBodyCandidate })
}

@Test(arguments: ["verified", "missing", "shadowed", "mixedDeclaration", "otherMacro"])
func compiledSwiftTestingHelperBodiesRequireAuthenticatedMacros(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("helper-macros-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let old = """
    import Testing
    private func cleanup() { #expect(true, "before") }
    struct Cases {
        @Test func reads() { cleanup() }
        @Test func other() { #expect(true) }
    }
    """
    let new = old.replacingOccurrences(of: "\"before\"", with: "\"after\"")
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    var head = try boundaryGraph(["Cases.swift": new], tests: ["UI/Cases/reads()", "UI/Cases/other()"], root: root,
        compilerArguments: ["-plugin-path", plugins.path], compiler: compiler)
    head.sources["UI:Cases.swift"]?.usesUnmodeledMacroPlugin = false
    var base = SwiftSourceSnapshot.parse(old, path: "Cases.swift", module: "UI")
    if scenario == "mixedDeclaration" {
        base = .parse(old + "\nstruct Removed {}", path: "Cases.swift", module: "UI")
    }
    if scenario == "otherMacro" {
        // An unsupported plugin cannot borrow SDK macro semantics.
        head.sources["UI:Cases.swift"]?.usesUnmodeledMacroPlugin = true
    }
    var source = XcodeHeadOnlySources(base: ["UI:Cases.swift": base], mappings: head.mappings)
    if scenario != "missing" { source.verifiedMacroImports["UI:Cases.swift"] = ["Test", "expect"] }
    else { source.uncertainMacroImports.insert("Cases.swift") }
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "compiler", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "/products", xctestrun: "UI.xctestrun", products: [:])
    artifact.macroDeclarations = .init(buildInputs: "sealed", namesByModule: ["UI": ["Test", "expect"]],
        testingOnly: ["UI": scenario == "shadowed" ? ["Test"] : ["Test", "expect"]])
    head.buildArtifact = artifact
    let report = XcodeHeadOnlySelector.select(current: head, source: source,
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(report.selectedTests.contains("UI/Cases/reads()"))
    #expect(report.diagnostics.contains { $0.code == "attached_macro_inputs" } == (scenario != "verified"))
    #expect(report.diagnostics.contains { $0.code == "head_only_unsupported_body" } == (scenario != "verified"))
    // Authentication is not a helper ownership or runtime-isolation proof.
    // Any remaining runtime diagnostics and fallback candidates are preserved.
    if scenario == "verified" {
        #expect(report.explanations.contains { $0.test == "UI/Cases/reads()" && $0.kind == "dependency" })
    }
}
