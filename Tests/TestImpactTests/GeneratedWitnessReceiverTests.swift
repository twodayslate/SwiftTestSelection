// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: [false, true])
func compiledPreviewConformancesPreserveArgumentInventory(encoder: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("preview-conformance-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing")
    let text = """
    import SwiftUI
    import Testing
    #Preview { Text("Unrelated preview") }
    @Suite struct Cases {
        @Test(arguments: [true, false]) func boolean(_ value: Bool) { #expect(value || !value) }
        @Test(arguments: ["first", "second"]) func string(_ value: String) { #expect(!value.isEmpty) }
    }
    """ + (encoder ? """
    \nnonisolated(unsafe) var observed = false
    extension String: @retroactive CustomTestArgumentEncodable {
        public func encodeTestArgument(to encoder: some Encoder) throws { observed = true }
    }
    """ : "")
    let captured = try boundaryGraph(["Cases.swift": text], tests: ["UI/Cases/boolean(_:)", "UI/Cases/string(_:)"], root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    let sil = try String(contentsOf: root.appendingPathComponent("UI.sil"), encoding: .utf8)
    let generated = sil.split(separator: "\n").filter { $0.hasPrefix("sil_witness_table") && $0.contains(" $s") }
    #expect(generated.count == 1)
    let parsed = SILParser.parse(sil, module: "UI", sourceRoot: root)
    #expect(parsed.dispatchTargets[SILModule.argumentInventoryPrefix + "UI"] == ["version:1"])
    for data in [try GraphArchive.encode(captured), try JSONEncoder().encode(captured)] {
        let graph = try #require(GraphArchive.decode(data).dependencies)
        let arguments = graph.functions.values.filter { $0.swiftTestingRuntimeArguments?.providers.isEmpty == false }
        #expect(arguments.count == 2)
        for factory in arguments {
            let string = factory.swiftTestingRuntimeArguments?.elementTypes?.values.contains("Swift.String") == true ||
                factory.name.contains("string")
            let supported = !encoder || !string
            #expect(factory.swiftTestingRuntimeArguments?.conformanceInventoryComplete == true)
            #expect(factory.swiftTestingRuntimeArguments?.typesAuthenticated == supported)
            #expect(SwiftTestingRuntimeProof.arguments(factory, in: graph) == supported)
        }
        var unknown = graph
        var tables = parsed.dispatchTargets
        tables[SILModule.argumentInventoryPrefix + "UI"] = ["unparsed"]
        SwiftTestingDiscoveryRoots.bindTraitWitnesses(graph: &unknown, tables: tables, compiler: compiler)
        for factory in arguments {
            let refused = try #require(unknown.functions[factory.id])
            #expect(!SwiftTestingRuntimeProof.arguments(refused, in: unknown))
            let failures = refused.swiftTestingRuntimeArguments?.authenticationFailures?.values.map { $0 } ?? []
            #expect(!failures.isEmpty && failures.allSatisfy { $0.contains("conformance inventory: UI") })
        }
    }
}

@Test(arguments: ["definition", "external", "attributed", "malformed", "unsupported", "trailing"])
func generatedWitnessReceiversKeepExactNominalIdentity(scenario: String) throws {
    let receiver = "$s3AppGeneratedPreviewRegistryfMu_"
    let header: String
    switch scenario {
    case "definition": header = "sil_witness_table hidden \(receiver): PreviewRegistry module App {\n}"
    case "external": header = "sil_witness_table \(receiver): PreviewRegistry module App"
    case "attributed": header = "sil_witness_table hidden [serialized] \(receiver): PreviewRegistry module App {\n}"
    case "malformed": header = "sil_witness_table [broken \(receiver): PreviewRegistry module App {\n}"
    case "unsupported": header = "sil_witness_table $unknown: PreviewRegistry module App {\n}"
    default: header = "sil_witness_table \(receiver): PreviewRegistry module App unexpected"
    }
    let parsed = SILParser.parse("sil_stage canonical\nimport Swift\n" + header, module: "App", sourceRoot: URL(fileURLWithPath: "/"))
    let supported = ["definition", "external", "attributed"].contains(scenario)
    for data in [try GraphArchive.encodeValue(parsed), try JSONEncoder().encode(parsed)] {
        let saved = try GraphArchive.decodeValue(SILModule.self, from: data)
        #expect(saved.dispatchTargets[SILModule.argumentInventoryPrefix + "App"] == [supported ? "version:1" : "unparsed"])
        #expect(saved.dispatchTargets[SILModule.argumentConformancePrefix + "App:" + receiver] == (supported ? ["PreviewRegistry"] : nil))
        #expect(saved.dispatchTargets[SILModule.argumentConformancePrefix + "App:Bool"] == nil)
        #expect(saved.dispatchTargets[SILModule.argumentConformancePrefix + "App:String"] == nil)
    }
}
