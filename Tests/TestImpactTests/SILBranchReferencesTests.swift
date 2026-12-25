// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private func retainBranchCompilerFixture(_ file: URL, name: String) throws {
    guard let path = ProcessInfo.processInfo.environment["IMPACT_COMPILER_FIXTURE_DIRECTORY"] else { return }
    let directory = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(contentsOf: file).write(to: directory.appendingPathComponent(name + ".sil"))
}

@Test func compiledUnrelatedEnumSwitchPreservesAllPayloadPaths() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("enum-reference-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Fixture.swift"), sil = root.appendingPathComponent("Fixture.sil")
    try """
    enum Choice { case text(String), empty }
    @_silgen_name("getMode") func mode() -> String?
    @_silgen_name("fixtureCheck") func check()
    @_silgen_name("fixtureOther") func other()
    @_silgen_name("consumeText") func consume(_ value: String)
    @_silgen_name("consumeEmpty") func empty()
    func install(_ choice: Choice) {
        switch choice { case .text(let text): consume(text); case .empty: empty() }
        if mode() == "settings" { check(); return }
        other()
    }
    """.write(to: source, atomically: true, encoding: .utf8)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-sil", "-Onone", "-g", "-module-name", "EnumFixture", source.path, "-o", sil.path], at: root)
    try retainBranchCompilerFixture(sil, name: "enum-switch")
    let parsed = try SILParser.parse(file: sil, module: "EnumFixture", sourceRoot: root)
    let entry = try #require(parsed.functions.values.first { $0.name == "install(_:)" })
    let body = try #require(entry.branchReferences)
    #expect(body.lines.contains { $0.hasPrefix("switch_enum ") && $0.contains("#Choice.text") })
    let graph = DependencyGraph(functions: parsed.functions)
    for (value, required, excluded) in [(SILBranchReferences.Value.some(.text("settings")), "fixtureCheck", "fixtureOther"),
                                       (.none, "fixtureOther", "fixtureCheck")] {
        let projected = graph.applyingBranchConstants(["getMode": value])
        for target in [required, "consumeText", "consumeEmpty"] {
            #expect(projected.dependencyPath(from: [entry.id], to: [target]) != nil, "\(target)")
        }
        #expect(projected.dependencyPath(from: [entry.id], to: [excluded]) == nil)
    }
    let unknown = graph.applyingBranchConstants(["getMode": .unknown])
    for target in ["fixtureCheck", "fixtureOther", "consumeText", "consumeEmpty"] {
        #expect(unknown.dependencyPath(from: [entry.id], to: [target]) != nil)
    }
}

@Test func unknownEnumDefaultsRetainEverySuccessorAndRejectMalformedEdges() throws {
    let lines = """
    bb0(%0 : $Choice):
      switch_enum %0, case #Choice.text!enumelt: bb1, default bb2
    bb1(%1 : $String):
      %2 = function_ref @textPath : $@convention(thin) () -> ()
      br bb3
    bb2:
      %3 = function_ref @defaultPath : $@convention(thin) () -> ()
      br bb3
    bb3:
      %4 = tuple ()
      return %4
    """.components(separatedBy: "\n").map(SILBranchReferences.clean)
    let body = SILBranchReferences.Body(lines: lines)
    #expect(body.reachable(constants: [:], graph: .init()) == ["textPath", "defaultPath"])
    for replacement in ["case #Choice.text!enumelt: bb1, default bb99",
                        "case #Choice.text!enumelt: bb1, case #Choice.text!enumelt: bb2",
                        "case #Choice.text!enumelt: bb1, default bb2, default bb2",
                        "case #Choice.text!enumelt: bb1, unsupported bb2"] {
        var invalid = body
        invalid.lines[1] = "switch_enum %0, " + replacement
        #expect(invalid.reachable(constants: [:], graph: .init()) == nil, "\(replacement)")
    }
}

@Test func compiledOptionalStringGuardRetainsExactlyReachableReferences() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("guard-reference-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Fixture.swift")
    try """
    @_silgen_name("getMode") func mode() -> String?
    @_silgen_name("fixtureCheck") func check()
    @_silgen_name("fixtureOther") func other()
    func install() {
        if mode() == "checkSettings" { check(); return }
        other()
    }
    """.write(to: source, atomically: true, encoding: .utf8)
    let sil = root.appendingPathComponent("Fixture.sil")
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-sil", "-Onone", "-g", "-module-name", "GuardFixture", source.path, "-o", sil.path], at: root)
    try retainBranchCompilerFixture(sil, name: "optional-string-guard")
    let module = try SILParser.parse(file: sil, module: "GuardFixture", sourceRoot: root)
    let entry = try #require(module.functions.values.first { $0.name == "install()" })
    let body = try #require(entry.branchReferences)
    let graph = DependencyGraph(functions: module.functions, tests: ["Tests/install()": [entry.id]])
    #expect(body.inventory == entry.compilerReferences)
    let matching = graph.applyingBranchConstants(["getMode": .some(.text("checkSettings"))])
    #expect(matching.dependencyPath(from: [entry.id], to: ["fixtureCheck"]) != nil)
    #expect(matching.dependencyPath(from: [entry.id], to: ["fixtureOther"]) == nil)
    for value: SILBranchReferences.Value in [.some(.text("another")), .none] {
        let different = graph.applyingBranchConstants(["getMode": value])
        #expect(different.dependencyPath(from: [entry.id], to: ["fixtureCheck"]) == nil)
        #expect(different.dependencyPath(from: [entry.id], to: ["fixtureOther"]) != nil)
    }
    for constants: [String: SILBranchReferences.Value] in [[:], ["getMode": .unknown], ["unrelated": .some(.text("checkSettings"))]] {
        let unknown = graph.applyingBranchConstants(constants)
        #expect(unknown.dependencyPath(from: [entry.id], to: ["fixtureCheck"]) != nil)
        #expect(unknown.dependencyPath(from: [entry.id], to: ["fixtureOther"]) != nil)
    }
    var independentlyReachable = graph
    independentlyReachable.functions[entry.id]?.independentDependencies = ["fixtureOther"]
    #expect(independentlyReachable.applyingBranchConstants(["getMode": .some(.text("checkSettings"))])
        .dependencyPath(from: [entry.id], to: ["fixtureOther"]) != nil)
    for field in ["legacy", "partial", "missing-reference", "new-reference", "unsupported-control"] {
        var invalid = graph
        switch field {
        case "legacy": invalid.functions[entry.id]?.independentDependencies = nil
        case "partial": invalid.functions[entry.id]?.dependencies.insert("unattributed")
        case "missing-reference": invalid.functions[entry.id]?.compilerReferences?.remove("fixtureOther")
        case "new-reference": invalid.functions[entry.id]?.branchReferences?.lines.insert("%99999 = function_ref @hidden : $@convention(thin) () -> ()", at: 2)
        default: invalid.functions[entry.id]?.branchReferences?.version = 999
        }
        #expect(invalid.applyingBranchConstants(["getMode": .some(.text("checkSettings"))])
            .dependencyPath(from: [entry.id], to: ["fixtureOther"]) != nil, "\(field)")
    }
    var shadowed = graph
    shadowed.functions[SILBranchReferences.stringEqual] = .init(id: SILBranchReferences.stringEqual,
        module: "GuardFixture", name: "shadow", regions: [.init(path: "Fixture.swift", startLine: 1, endLine: 1)])
    #expect(shadowed.applyingBranchConstants(["getMode": .some(.text("checkSettings"))])
        .dependencyPath(from: [entry.id], to: ["fixtureOther"]) != nil)
    let snapshot = XcodeTestGraph(targets: [], tests: [])
    var captured = snapshot; captured.dependencies = graph
    let restored = try GraphArchive.decode(GraphArchive.encode(captured))
    #expect(restored.dependencies?.functions[entry.id]?.branchReferences == body)
    #expect(restored.dependencies?.functions[entry.id]?.independentDependencies == [])
    #expect(restored.dependencies?.applyingBranchConstants(["getMode": .some(.text("checkSettings"))])
        .dependencyPath(from: [entry.id], to: ["fixtureOther"]) == nil)
    let index = DependencyIndex(graph)
    let excluded = graph.branchExcludedEdges(["getMode": .some(.text("checkSettings"))])
    #expect(index.paths(to: ["fixtureOther"], excludingEdges: excluded).path(from: [entry.id]) == nil)
    #expect(index.paths(to: ["fixtureCheck"], excludingEdges: excluded).path(from: [entry.id]) != nil)
    let mappings = UIFeatureMappings(features: [
        .init(name: "launch", symbols: [entry.id], tests: ["UI/Journey/test()"]),
        .init(name: "direct", sources: ["Other.swift"], tests: ["UI/Direct/test()"]),
        .init(name: "dependent", tests: ["UI/Dependent/test()"], dependsOn: ["direct"])
    ], runtimeDependencyPolicy: .declared)
    let roots: [String: Set<String>] = ["launch": [entry.id], "direct": [], "dependent": []]
    let change = LaunchFeatureSelection.Change(path: "Other.swift", functions: ["fixtureOther"])
    let matchingContext = LaunchEnvironmentReview.Context(constants: ["getMode": .some(.text("checkSettings"))], key: "matching")
    let differentContext = LaunchEnvironmentReview.Context(constants: ["getMode": .some(.text("another"))], key: "different")
    let focused = LaunchFeatureSelection.matches(mappings: mappings, roots: roots, graph: graph, index: index,
        changes: [change], registrations: [:], contexts: [matchingContext])
    #expect(focused.paths["launch"] == nil)
    #expect(focused.paths["direct"] != nil)
    #expect(focused.paths["dependent"] != nil)
    let relaunched = LaunchFeatureSelection.matches(mappings: mappings, roots: roots, graph: graph, index: index,
        changes: [change], registrations: [:], contexts: [matchingContext, differentContext])
    #expect(relaunched.paths["launch"] != nil)
    let unknownLaunch = LaunchFeatureSelection.matches(mappings: mappings, roots: roots, graph: graph, index: index,
        changes: [change], registrations: [:], contexts: [.init(constants: [:], key: "unknown")])
    #expect(unknownLaunch.paths["launch"] != nil)
}

@Test func branchReferenceUnknownCallsInvalidateAddressFacts() throws {
    var builder = SILBranchReferences.Builder()
    let lines = """
    sil @test : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @constant : $@convention(thin) () -> Optional<String>
      %1 = apply %0() : $@convention(thin) () -> Optional<String>
      %2 = alloc_stack $Optional<String>
      store %1 to %2
      %3 = function_ref @opaque : $@convention(thin) () -> ()
      %4 = apply %3() : $@convention(thin) () -> ()
      switch_enum_addr %2, case #Optional.some!enumelt: bb1, case #Optional.none!enumelt: bb2
    bb1:
      %5 = function_ref @somePath : $@convention(thin) () -> ()
      %6 = integer_literal $Builtin.Int1, 0
      cond_br %6, bb2, bb2
    bb2:
      %7 = function_ref @nonePath : $@convention(thin) () -> ()
      %8 = function_ref @\(SILBranchReferences.stringEqual) : $@convention(thin) () -> ()
      %9 = tuple ()
      return %9
    }
    """.components(separatedBy: "\n")
    for line in lines { builder.consume(line) }
    let body = try #require(builder.finish())
    let reachable = try #require(body.reachable(constants: ["constant": .none], graph: .init()))
    #expect(reachable.contains("somePath"))
    #expect(reachable.contains("nonePath"))
}

@Test func compiledStaticEnvironmentAddressorBindsItsExactInput() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("environment-reference-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Fixture.swift")
    let text = """
    import Foundation
    enum Configuration {
        static let mode = ProcessInfo.processInfo.environment["MODE"]
    }
    @_silgen_name("fixtureCheck") func check()
    @_silgen_name("fixtureOther") func other()
    func install() {
        if Configuration.mode == "checkSettings" { check(); return }
        other()
    }
    """
    try text.write(to: source, atomically: true, encoding: .utf8)
    let sil = root.appendingPathComponent("Fixture.sil")
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-sil", "-Onone", "-g", "-module-name", "EnvironmentFixture", source.path, "-o", sil.path], at: root)
    try retainBranchCompilerFixture(sil, name: "environment-addressor")
    let module = try SILParser.parse(file: sil, module: "EnvironmentFixture", sourceRoot: root)
    let graph = DependencyGraph(functions: module.functions)
    let bindings = SILProcessEnvironment.addressors(key: "MODE", module: "EnvironmentFixture", source: "Fixture.swift", graph: graph)
    #expect(bindings.count == 1)
    #expect(SILProcessEnvironment.addressors(key: "OTHER", module: "EnvironmentFixture", source: "Fixture.swift", graph: graph).isEmpty)
    let entry = try #require(module.functions.values.first { $0.name == "install()" })
    let constants = Dictionary(uniqueKeysWithValues: bindings.map { ($0, SILBranchReferences.Value.immutablePointer(.some(.text("checkSettings")))) })
    let projected = graph.applyingBranchConstants(constants)
    #expect(projected.dependencyPath(from: [entry.id], to: ["fixtureCheck"]) != nil)
    #expect(projected.dependencyPath(from: [entry.id], to: ["fixtureOther"]) == nil)
    let addressor = try #require(bindings.first)
    let initializer = try #require(graph.functions[addressor]?.processEnvironment?.initializer)
    for mode in ["wrong-global", "extra-effect", "missing-provenance", "shadow-sdk"] {
        var invalid = graph
        switch mode {
        case "wrong-global": invalid.functions[initializer]?.processEnvironment?.global = "different"
        case "extra-effect": invalid.functions[initializer]?.dependencies.insert("hiddenCallback")
        case "missing-provenance": invalid.functions[addressor]?.independentDependencies = nil
        default:
            invalid.functions[SILBranchReferences.stringLiteral] = .init(id: SILBranchReferences.stringLiteral,
                module: "EnvironmentFixture", name: "shadow", regions: [.init(path: "Fixture.swift", startLine: 1, endLine: 1)])
        }
        #expect(SILProcessEnvironment.addressors(key: "MODE", module: "EnvironmentFixture", source: "Fixture.swift", graph: invalid).isEmpty, "\(mode)")
    }
}
