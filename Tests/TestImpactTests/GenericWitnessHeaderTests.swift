// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["plain", "external", "attributed", "constrained", "nested", "multiple", "malformedNestedBinder", "malformedBinder",
                  "malformedReceiver", "monomorphicReceiver", "tupleReceiver", "functionReceiver", "trailing", "genericProtocol", "missingBinder"])
func genericWitnessExclusionRequiresACompleteGenericNominalReceiver(scenario: String) throws {
    let header: String
    switch scenario {
    case "plain": header = "sil_witness_table <T> Box<T>: Marker module App {"
    case "external": header = "sil_witness_table <T> Box<T>: Marker module App"
    case "attributed": header = "sil_witness_table hidden [serialized] <T> Box<T>: Marker module App {"
    case "constrained": header = "sil_witness_table <T where T : Equatable> Box<T>: Marker module App {"
    case "nested": header = "sil_witness_table <T, U where T == Array<U>> Box<T>.Nested: Marker module App {"
    case "multiple": header = "sil_witness_table <T><U where U : Equatable> Box<T>.Nested<U>: Marker module App {"
    case "malformedNestedBinder": header = "sil_witness_table <T><U where> Box<T>.Nested<U>: Marker module App {"
    case "malformedBinder": header = "sil_witness_table <T where> Box<T>: Marker module App {"
    case "malformedReceiver": header = "sil_witness_table <T> Box<T: Marker module App {"
    case "monomorphicReceiver": header = "sil_witness_table <T> Bool: Marker module App {"
    case "tupleReceiver": header = "sil_witness_table <T> (Bool, Box<T>): Marker module App {"
    case "functionReceiver": header = "sil_witness_table <T> (Bool) -> Box<T>: Marker module App {"
    case "trailing": header = "sil_witness_table <T> Box<T>: Marker module App { unexpected"
    case "genericProtocol": header = "sil_witness_table <T> Box<T>: Marker<T> module App {"
    default: header = "sil_witness_table Box<T>: Marker module App {"
    }
    let supported = ["plain", "external", "attributed", "constrained", "nested", "multiple"].contains(scenario)
    #expect(SILGenericWitnessHeader.excludesNativeArgumentReceiver(header) == supported)
    let parsed = SILParser.parse("sil_stage canonical\nimport Swift\n" + header + "\n}",
        module: "App", sourceRoot: URL(fileURLWithPath: "/"))
    for payload in [try GraphArchive.encodeValue(parsed), try JSONEncoder().encode(parsed)] {
        let saved = try GraphArchive.decodeValue(SILModule.self, from: payload)
        #expect(saved.dispatchTargets[SILModule.argumentInventoryPrefix + "App"] == [supported ? "version:1" : "unparsed"])
    }
}

@Test func compiledGenericWitnessesCannotMaskUnknownScalarHeaders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("generic-witness-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing")
    let source = """
    import Testing
    protocol Marker {}
    struct Box<T>: Marker { struct Nested: Marker {}; struct Generic<U>: Marker {} }
    extension Array: Marker {}
    struct Cases { @Test(arguments: [true, false]) func boolean(_ value: Bool) { #expect(value || !value) } }
    """
    let captured = try boundaryGraph(["Cases.swift": source], tests: ["UI/Cases/boolean(_:)"], root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    let sil = try String(contentsOf: root.appendingPathComponent("UI.sil"), encoding: .utf8)
    let headers = sil.split(separator: "\n").filter { $0.hasPrefix("sil_witness_table") && $0.contains("<") }
    #expect(headers.count >= 4)
    #expect(headers.allSatisfy { SILGenericWitnessHeader.excludesNativeArgumentReceiver(String($0)) })
    let original = try #require(captured.dependencies)
    let factory = try #require(original.functions.values.first { $0.swiftTestingRuntimeArguments?.providers.isEmpty == false })
    #expect(SwiftTestingRuntimeProof.arguments(factory, in: original))
    for header in ["sil_witness_table Bool: CustomTestArgumentEncodable module UI unexpected<T>",
                   "sil_witness_table <T> Bool: CustomTestArgumentEncodable module UI {\n}",
                   "sil_witness_table Bool: CustomTestArgumentEncodable module UI { unexpected<T>\n}"] {
        let parsed = SILParser.parse(sil + "\n" + header, module: "UI", sourceRoot: root)
        #expect(parsed.dispatchTargets[SILModule.argumentInventoryPrefix + "UI"] == ["unparsed"])
        var graph = original
        SwiftTestingDiscoveryRoots.bindTraitWitnesses(graph: &graph, tables: parsed.dispatchTargets, compiler: compiler)
        var candidate = captured
        candidate.dependencies = graph
        for payload in [try GraphArchive.encode(candidate), try JSONEncoder().encode(candidate)] {
            let restored = try #require(GraphArchive.decode(payload).dependencies)
            let refused = try #require(restored.functions[factory.id])
            #expect(!SwiftTestingRuntimeProof.arguments(refused, in: restored))
            #expect(refused.swiftTestingRuntimeArguments?.conformanceInventoryComplete == false)
        }
    }
}
