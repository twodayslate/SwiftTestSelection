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

@Test(arguments: ["verified", "missingOrigin", "shadowed", "legacyOrigin", "missingCoordinates", "missingHistoricalImports", "lineShift", "columnShift", "foreignPlugin"])
func compiledSDKSourceLocationIgnoresOnlyUnobservableByteOffsets(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sdk-location-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let old = """
    import Testing
    private func cleanup() { #expect(true, "before") }
    private func location(_ value: SourceLocation = #_sourceLocation) -> SourceLocation { value }
    struct Cases {
        @Test func reads() { cleanup(); _ = location() }
        @Test func other() { #expect(true) }
    }
    """
    var new = old.replacingOccurrences(of: "\"before\"", with: "\"a much longer diagnostic after the edit\"")
    if scenario == "lineShift" { new = new.replacingOccurrences(of: "private func location", with: "\nprivate func location") }
    if scenario == "columnShift" { new = new.replacingOccurrences(of: "= #_sourceLocation", with: "=  #_sourceLocation") }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    var head = try boundaryGraph(["Cases.swift": new], tests: ["UI/Cases/reads()", "UI/Cases/other()"], root: root,
        compilerArguments: ["-plugin-path", plugins.path], compiler: compiler)
    head.sources["UI:Cases.swift"]?.usesUnmodeledMacroPlugin = scenario == "foreignPlugin"
    var base = SwiftSourceSnapshot.parse(old, path: "Cases.swift", module: "UI")
    if scenario == "missingCoordinates" { base.testingSourceLocationInputs = nil }
    if scenario == "missingHistoricalImports" { base.ordinaryMacroImports = nil }
    var source = XcodeHeadOnlySources(base: ["UI:Cases.swift": base], mappings: head.mappings)
    source.verifiedMacroImports["UI:Cases.swift"] = ["Test", "expect", "_sourceLocation"]
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "compiler", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "/products", xctestrun: "UI.xctestrun", products: [:])
    var inventory = CompilerMacroDeclarations(buildInputs: "sealed", namesByModule: ["UI": ["Test", "expect", "_sourceLocation"]],
        testingOnly: ["UI": ["Test", "expect"]],
        testingSourceLocationOnly: ["missingOrigin", "shadowed"].contains(scenario) ? nil : ["UI": ["_sourceLocation"]])
    if scenario == "legacyOrigin" { inventory.version = 3 }
    artifact.macroDeclarations = inventory
    head.buildArtifact = artifact
    let report = XcodeHeadOnlySelector.select(current: head, source: source,
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(report.selectedTests.contains("UI/Cases/reads()"))
    #expect(report.diagnostics.contains { $0.code == "attached_macro_inputs" } == (scenario != "verified"))
    if scenario == "verified" {
        #expect(head.sources["UI:Cases.swift"]?.attachedAttributeInputs?["#_sourceLocation"] != base.attachedAttributeInputs?["#_sourceLocation"])
        #expect(head.sources["UI:Cases.swift"]?.testingSourceLocationInputs == base.testingSourceLocationInputs)
        #expect(!report.diagnostics.contains { $0.code == "head_only_unsupported_body" })
    }
    let restored = try GraphArchive.decode(GraphArchive.encode(head))
    #expect(restored.sources["UI:Cases.swift"]?.testingSourceLocationInputs == head.sources["UI:Cases.swift"]?.testingSourceLocationInputs)
}

@Test func sourceLocationCoordinatesRetainFileIdentityAndRejectUnsupportedSyntax() {
    func inputs(_ text: String, path: String = "Helper.swift") -> [String]? {
        SwiftSourceSnapshot.parse(text, path: path, module: "UI").testingSourceLocationInputs
    }
    let text = "let value = #_sourceLocation"
    #expect(inputs(text) != inputs(text, path: "Moved.swift"))
    let virtual = "#sourceLocation(file: \"Virtual.swift\", line: 40)\n" + text
    #expect(inputs(virtual) != inputs(virtual, path: "Moved.swift"))
    #expect(inputs(text) != inputs("#sourceLocation(file: \"Virtual.swift\", line: 40)\n" + text))
    #expect(inputs("let value = #_sourceLocation(unknown: true)") == nil)
    #expect(inputs("let value = #_sourceLocation { true }") == nil)
    let before = SwiftSourceSnapshot.parse("func helper() { _ = \"short\" }\n" + text, path: "Helper.swift", module: "UI")
    var after = SwiftSourceSnapshot.parse("func helper() { _ = \"a longer value\" }\n" + text, path: "Helper.swift", module: "UI")
    let key = "UI:Helper.swift"
    func changed(_ historicalNames: Set<String> = []) -> Set<String> {
        AttachedMacroInputs.changedPaths(base: [key: before], head: [key: after], historicalNames: historicalNames,
            verifiedImports: [key: ["_sourceLocation"]], verifiedTestingSourceLocations: [key], touching: ["Helper.swift"])
    }
    #expect(changed().isEmpty)
    #expect(changed(["_sourceLocation"]) == ["Helper.swift"])
    after.testingSourceLocationInputs = nil
    #expect(changed() == ["Helper.swift"])
}

@Test func installedSDKSourceLocationValuesMatchTheCoordinateContract() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sdk-coordinate-values-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let frameworks = platform + "/Developer/Library/Frameworks"
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let file = root.appendingPathComponent("Example.swift"), executable = root.appendingPathComponent("Example")
    let source = """
    import Testing
    private func cleanup() { #expect(true, "before") }
    private func location(_ value: SourceLocation = #_sourceLocation) -> SourceLocation { value }
    let value = location()
    print(value.fileID)
    print(value.filePath)
    print(value.line)
    print(value.column)
    """
    func run(_ text: String) throws -> String {
        try Data(text.utf8).write(to: file)
        _ = try CommandRunner.run(compiler, ["-module-name", "LocationFixture", "-F", frameworks,
            "-I", platform + "/Developer/usr/lib", "-plugin-path", plugins.path,
            "-Xlinker", "-rpath", "-Xlinker", frameworks, file.path, "-o", executable.path], at: root)
        return try CommandRunner.run(executable.path, [], at: root).text
    }
    let before = try run(source)
    let after = try run(source.replacingOccurrences(of: "\"before\"", with: "\"a much longer diagnostic\""))
    #expect(after == before)
    #expect(after.components(separatedBy: .newlines).filter { !$0.isEmpty }.count == 4)
    #expect(try run("\n" + source) != before)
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
