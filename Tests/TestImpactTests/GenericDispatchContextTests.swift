// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(.serialized, arguments: ["separate", "direct", "notes", "both", "relay", "recursive", "unknown", "escaped", "mixedEscape", "typedInput", "missing", "version", "origins", "missingOrigin", "witness", "conflicting", "ambiguous", "collision"])
func compiledGenericDispatchPreservesConcreteContexts(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("generic-dispatch-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let sharing: String
    switch scenario {
    case "direct": sharing = "Sharing().value"
    case "notes": sharing = "send(Notes())"
    case "both": sharing = "send(Sharing()) + send(Notes())"
    case "relay": sharing = "relay(Sharing())"
    case "recursive": sharing = "recursive(Sharing(), 2)"
    case "unknown": sharing = "unknown(Sharing())"
    case "escaped": sharing = "escape(Sharing())()"
    case "mixedEscape": sharing = "let escaped = escape(Sharing()); return send(Sharing()) + escaped()"
    case "typedInput": sharing = "input(Sharing())"
    default: sharing = "send(Sharing())"
    }
    let expectedSharing = scenario == "notes" ? 2 : scenario == "both" ? 9 : scenario == "mixedEscape" ? 14 : 7
    let files = ["Common.swift": """
    protocol Feature { var value: Int { get }; func reduce() -> Int }
    extension Feature { func reduce() -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    func relay<T: Feature>(_ feature: T) -> Int { send(feature) }
    func recursive<T: Feature>(_ feature: T, _ n: Int) -> Int {
        if n == 0 { return send(feature) }; return recursive(feature, n - 1)
    }
    func unknown(_ feature: any Feature) -> Int { send(feature) }
    func escape<R: Feature>(_ feature: R) -> () -> Int { { send(feature) } }
    func input(_ feature: Sharing) -> Int { send(feature) }
    """, "Notes.swift": """
    struct Notes: Feature { var value: Int { notesValue() } }
    func notesValue() -> Int { 2 }
    func notesTitle() -> Int { send(Notes()) }
    """, "Sharing.swift": """
    struct Sharing: Feature { var value: Int { 7 } }
    func sharingTitle() -> Int { \(sharing) }
    """, "Tests.swift": """
    import Testing
    @Suite struct TitleTests {
        @Test func notes() { #expect(notesTitle() == 2) }
        @Test func sharing() { #expect(sharingTitle() == \(expectedSharing)) }
    }
    """, "UI.swift": """
    import Testing
    @Suite struct NotesUI { @Test func launch() {} }
    @Suite struct SharingUI { @Test func launch() {} }
    """]
    for (file, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(file)) }
    func query(_ arguments: [String]) throws -> String {
        try CommandRunner.run("xcrun", arguments, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let platform = try query(["--sdk", "macosx", "--show-sdk-platform-path"])
    let sdk = try query(["--sdk", "macosx", "--show-sdk-path"])
    let compiler = try query(["--find", "swiftc"])
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let arguments = ["-module-name", "Fixture", "-Onone", "-g", "-sdk", sdk, "-plugin-path", plugins.path,
                     "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib"] + files.keys.sorted().map { root.appendingPathComponent($0).path }
    let tests = ["Unit/TitleTests/notes()", "Unit/TitleTests/sharing()", "UI/NotesUI/launch()", "UI/SharingUI/launch()"]
    let crosses = !["separate", "direct", "relay", "recursive"].contains(scenario)
    var reference: [String]?
    for capture in [false, true] {
        let sil = root.appendingPathComponent(capture ? "capture.sil" : "replay.sil")
        _ = try query((capture ? ["swiftc", "-frontend", "-c"] : ["swiftc", "-whole-module-optimization", "-emit-sil"]) + arguments +
            (capture ? ["-sil-output-path", sil.path, "-o", root.appendingPathComponent("fixture.o").path] : ["-o", sil.path]))
        // Exercise compiler-fragment persistence before contextual binding.
        let parsed = try GraphArchive.decodeValue(SILModule.self, from: GraphArchive.encodeValue(SILParser.parse(file: sil, module: "Fixture", sourceRoot: root)))
        var graph = DependencyGraph(functions: parsed.functions), tables = parsed.dispatchTargets
        let send = try #require(graph.functions.values.first { $0.name.hasPrefix("send<") })
        switch scenario {
        case "missing": graph.functions[send.id]?.genericDispatch = nil
        case "version": graph.functions[send.id]?.genericDispatch?.version = 1
        case "origins": graph.functions[send.id]?.captureModules = ["Fixture", "Other"]
        case "missingOrigin":
            for id in graph.functions.keys where graph.functions[id]?.name == "sharingTitle()" {
                graph.functions[id]?.genericDispatch = nil
            }
        case "witness": tables.removeValue(forKey: SILGenericDispatch.witnessPrefix + "Fixture:Feature.reduce@witness:Sharing")
        case "conflicting":
            var conflicting = send; conflicting.genericDispatch?.version = 0
            graph.functions[send.id]?.mergeEvidence(conflicting)
        case "ambiguous":
            tables[SILGenericDispatch.witnessPrefix + "Fixture:Feature.reduce@witness:Sharing"] = tables["Feature.reduce"]
        case "collision":
            tables["Feature.reduce@witness:Sharing"] = tables["Feature.reduce"]
        default: break
        }
        XcodeCompilerGraph.resolveDispatch(&graph, tables: tables)
        let resolved = graph.functions
        XcodeCompilerGraph.resolveDispatch(&graph, tables: tables)
        #expect(graph.functions == resolved)
        var snapshot = XcodeTestGraph(targets: [
            .init(name: "App", productType: "com.apple.product-type.application", sourceFiles: ["Common.swift", "Notes.swift", "Sharing.swift"]),
            .init(name: "Unit", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: ["Tests.swift"]),
            .init(name: "UI", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["UI.swift"])
        ], tests: tests)
        snapshot.modules = ["App": "Fixture", "Unit": "Fixture", "UI": "Fixture"]
        snapshot.sources = Dictionary(uniqueKeysWithValues: files.map { ("Fixture:" + $0.key, SwiftSourceSnapshot.parse($0.value, path: $0.key, module: "Fixture")) })
        XcodeCompilerGraph.bind(tests: tests, modules: snapshot.modules, sources: snapshot.sources, graph: &graph)
        snapshot.dependencies = graph
        snapshot.mappings = UIFeatureMappings(features: [
            .init(name: "notes", sources: ["Notes.swift"], tests: ["UI/NotesUI"]),
            .init(name: "sharing", sources: ["Sharing.swift"], tests: ["UI/SharingUI"])
        ], runtimeDependencyPolicy: .declared)
        snapshot.mappings?.sourceLocationPolicy = .diagnosticLineColumn
        let leaves = Set(graph.functions.values.filter { $0.name == "notesValue()" }.map(\.id))
        try #require(!leaves.isEmpty)
        #expect(graph.dependencyPath(from: graph.tests[tests[0]] ?? [], to: leaves) != nil)
        #expect((graph.dependencyPath(from: graph.tests[tests[1]] ?? [], to: leaves) != nil) == crosses)
        #expect((DependencyIndex(graph).paths(to: leaves).path(from: graph.tests[tests[1]] ?? []) != nil) == crosses)
        // Generic roots with no call-site binding still reach every conformance.
        #expect(graph.dependencyPath(from: [send.id], to: leaves) != nil)
        for data in [try GraphArchive.encode(snapshot), try JSONEncoder().encode(snapshot)] {
            let restored = try GraphArchive.decode(data)
            var previous = restored
            previous.sources["Fixture:Notes.swift"] = .parse(files["Notes.swift"]!.replacingOccurrences(of: "{ 2 }", with: "{ 1 }"), path: "Notes.swift", module: "Fixture")
            let report = XcodeFineSelector.select(current: restored, previous: previous, changes: [.init(path: "Notes.swift")], baseRevision: "base")
            let units = Set(report.explanations.filter { $0.kind == "dependency" && $0.test.hasPrefix("Unit/") }.map(\.test))
            let mapped = Set(report.explanations.filter { $0.kind == "explicitMapping" }.map(\.test))
            #expect(units == (crosses ? Set(tests.prefix(2)) : [tests[0]]), "\(report.explanations)")
            #expect(mapped == (crosses ? Set(tests.suffix(2)) : [tests[2]]), "\(report.explanations)")
            if ["unknown", "escaped", "mixedEscape", "witness", "ambiguous", "collision"].contains(scenario) {
                let headOnly = XcodeHeadOnlySelector.select(current: restored,
                    source: .init(base: previous.sources, mappings: restored.mappings), changes: [.init(path: "Notes.swift")], baseRevision: "base")
                for selection in [report, headOnly] {
                    #expect(selection.explanations.contains { $0.test == tests[1] && $0.kind == "dependency" && $0.reason.contains("unresolved generic dispatch") })
                    #expect(selection.explanations.contains { $0.test == tests[3] && $0.kind == "explicitMapping" && $0.reason.contains("unresolved generic dispatch") })
                }
                let restoredGraph = try #require(restored.dependencies)
                let regions = restoredGraph.functions.values.filter { $0.name == "notesValue()" }.flatMap(\.regions)
                let staticReport = StaticSelector.select(current: restoredGraph, previous: restoredGraph,
                    changes: [.init(path: "Notes.swift", oldRegions: regions, newRegions: regions)], baseRevision: "base")
                #expect(staticReport.explanations.contains { $0.test == tests[1] && $0.kind == "dependency" && $0.reason.contains("unresolved generic dispatch") })
            } else if !crosses {
                #expect(!report.explanations.contains { $0.reason.contains("unresolved generic dispatch") })
            }
            if scenario == "unknown" {
                verifyGenericUIFeatureDependencies(current: restored, previous: previous)
            }
            if let reference { #expect(report.selectedTests == reference) }
            else { reference = report.selectedTests }
            if scenario == "separate" {
                var beforeHelperEdit = restored
                beforeHelperEdit.sources["Fixture:Common.swift"] = .parse(files["Common.swift"]!.replacingOccurrences(
                    of: "{ feature.reduce() }", with: "{ feature.reduce() + 1 }"), path: "Common.swift", module: "Fixture")
                let helperEdit = XcodeFineSelector.select(current: restored, previous: beforeHelperEdit,
                    changes: [.init(path: "Common.swift")], baseRevision: "base")
                #expect(Set(helperEdit.explanations.filter { $0.kind == "dependency" && $0.test.hasPrefix("Unit/") }.map(\.test)) == Set(tests.prefix(2)))
                #expect(Set(helperEdit.explanations.filter { $0.kind == "explicitMapping" }.map(\.test)) == Set(tests.suffix(2)))
            }
        }
    }
}

private func verifyGenericUIFeatureDependencies(current: XcodeTestGraph, previous: XcodeTestGraph) {
    let ui = ["UI/SharingUI"]
    let features = current.mappings!.features + [
        UIFeatureMappings.Feature(name: "transitive", tests: ui, dependsOn: ["dependent"]),
        .init(name: "dependent", tests: ui, dependsOn: ["sharing", "possibleCycle"]),
        .init(name: "possibleCycle", tests: ui, dependsOn: ["transitive"]),
        .init(name: "mixedChild", tests: ui, dependsOn: ["mixed"]),
        .init(name: "mixed", tests: ui, dependsOn: ["dependent", "confirmedRelay", "confirmedCycle"]),
        .init(name: "confirmedCycle", tests: ui, dependsOn: ["mixed"]),
        .init(name: "confirmedRelay", tests: ui, dependsOn: ["notes"]),
        .init(name: "direct", sources: ["Notes.swift"], tests: ui, dependsOn: ["dependent"]),
        .init(name: "owned", sources: ["Sharing.swift"], tests: ui, dependsOn: ["confirmedRelay"]),
        .init(name: "isolatedA", tests: ui, dependsOn: ["isolatedB"]),
        .init(name: "isolatedB", tests: ui, dependsOn: ["isolatedA"])
    ]
    for order in [features, Array(features.reversed())] {
        var head = current, base = previous
        head.mappings!.features = order; base.mappings = head.mappings
        let reports = [
            XcodeFineSelector.select(current: head, previous: base, changes: [.init(path: "Notes.swift")], baseRevision: "base"),
            XcodeHeadOnlySelector.select(current: head, source: .init(base: base.sources, mappings: head.mappings),
                changes: [.init(path: "Notes.swift")], baseRevision: "base")
        ]
        for report in reports {
            let matches = report.explanations.filter { $0.kind == "explicitMapping" }
            let possible: Set<String> = ["sharing", "dependent", "transitive", "possibleCycle"]
            let confirmed: Set<String> = ["notes", "confirmedRelay", "mixed", "mixedChild", "confirmedCycle", "direct", "owned"]
            #expect(Set(matches.compactMap { $0.path.first }) == possible.union(confirmed))
            for match in matches {
                #expect(match.reason.contains("unresolved generic dispatch") == possible.contains(match.path[0]), "\(match)")
                // Upgrading an existing possible match must also replace its
                // path with the independently confirmed dependency's evidence.
                if ["mixed", "owned"].contains(match.path[0]) {
                    #expect(match.path.dropFirst().first == "confirmedRelay", "\(match)")
                }
            }
        }
    }
}

@Test(arguments: ["value", "dictionary", "nestedDictionary"])
func sameNamedImportedGenericReceiverCannotUseLocalWitnessIdentity(layout: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("generic-identity-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let foreign = root.appendingPathComponent("Foreign.swift")
    try """
    public protocol Feature { func reduce() -> Int }
    public struct Sharing: Feature {
        public init() {}; public func reduce() -> Int { 17 }
    }
    """.write(to: foreign, atomically: true, encoding: .utf8)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "Foreign", foreign.path,
        "-emit-module-path", root.appendingPathComponent("Foreign.swiftmodule").path], at: root)
    let source = root.appendingPathComponent("App.swift"), sil = root.appendingPathComponent("App.sil")
    let dictionary = layout == "nestedDictionary" ? "Dictionary<Int, Dictionary<Int, Int>>" : "Dictionary<Int, Int>"
    let parameters = layout == "value" ? "_ value: R" : "_ dictionary: \(dictionary), _ value: R, _ decoy: Sharing"
    func arguments(_ value: String) -> String { layout == "value" ? value : "[:], \(value), Sharing()" }
    try """
    import Foreign
    struct Notes: Feature { func reduce() -> Int { notesValue() } }
    struct Sharing: Feature { func reduce() -> Int { 7 } }
    func notesValue() -> Int { 2 }
    func send<R: Feature>(\(parameters)) -> Int { value.reduce() }
    func local() -> Int { send(\(arguments("Sharing()"))) }
    func imported() -> Int { send(\(arguments("Foreign.Sharing()"))) }
    """.write(to: source, atomically: true, encoding: .utf8)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-sil", "-whole-module-optimization", "-Onone", "-g",
        "-I", root.path, "-module-name", "App", source.path, "-o", sil.path], at: root)
    let parsed = try SILParser.parse(file: sil, module: "App", sourceRoot: root)
    var graph = DependencyGraph(functions: parsed.functions)
    XcodeCompilerGraph.resolveDispatch(&graph, tables: parsed.dispatchTargets)
    let local = try #require(parsed.functions.values.first { $0.name == "local()" })
    let imported = try #require(parsed.functions.values.first { $0.name == "imported()" })
    let leaf = try #require(parsed.functions.values.first { $0.name == "notesValue()" })
    #expect(graph.dependencyPath(from: [local.id], to: [leaf.id]) == nil)
    // Imported conformance evidence is absent. Printed `Sharing` cannot become
    // proof that this is App.Sharing; its unresolved path remains conservative.
    #expect(graph.dependencyPath(from: [imported.id], to: [leaf.id]) != nil)
}
