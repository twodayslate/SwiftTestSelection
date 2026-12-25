// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["plain", "twoGetters", "explicitGetter", "qualifiedReturn", "separateFile", "encoder", "reflection", "associatedType", "mutable", "collidingSDKName"])
func compiledScalarArgumentProtocolsRetainOnlyGenuineConsumers(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("argument-protocol-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let inherited = scenario == "encoder" ? ": CustomTestArgumentEncodable" : (scenario == "reflection" ? ": CustomReflectable" : "")
    let protocolName = scenario == "collidingSDKName" ? "CustomTestArgumentEncodable" : "SnapshotString"
    let valueType = scenario == "qualifiedReturn" ? "Swift.String" : "String"
    let extraRequirement = scenario == "associatedType" ? "associatedtype Value" : (scenario == "twoGetters" ? "var second: String { get }" : "")
    let extraMember: String
    switch scenario {
    case "encoder", "collidingSDKName": extraMember = "public func encodeTestArgument(to encoder: some Encoder) throws { shared = true }"
    case "reflection": extraMember = "public var customMirror: Mirror { shared = true; return Mirror(self, children: [:]) }"
    case "associatedType": extraMember = "public typealias Value = Int"
    case "twoGetters": extraMember = "public var second: String { \"second\" }"
    default: extraMember = ""
    }
    let declaration = """
    public protocol \(protocolName)\(inherited) {
        var snapshotDescription: \(valueType) { get \(scenario == "mutable" ? "set" : "") }
        \(extraRequirement)
    }
    """
    let getterBody = scenario == "mutable" ? "get { shared = true; return \"head\" } set { shared = true }" :
        (scenario == "explicitGetter" ? "get { shared = true; return \"head\" }" : "shared = true; return \"head\"")
    let text = """
    import Testing
    nonisolated(unsafe) var shared = false
    \(declaration)
    extension String: \(protocolName)\(scenario == "collidingSDKName" ? ", Testing.CustomTestArgumentEncodable" : "") {
        public var snapshotDescription: \(valueType) { \(getterBody) }
        \(extraMember)
    }
    struct Selected { @Test(arguments: ["value"]) func value(_ value: String) {} }
    struct Other { @Test func unrelated() { let _ = 2 } }
    struct Consumer { @Test func explicitReader() { let _ = "value".snapshotDescription } }
    """
    let tests = ["UI/Consumer/explicitReader()", "UI/Other/unrelated()", "UI/Selected/value(_:)"]
    var files = ["Tests.swift": text]
    if scenario == "separateFile" {
        files["Tests.swift"] = text.replacingOccurrences(of: declaration, with: "")
        files["Protocols.swift"] = declaration
    }
    let head = try boundaryGraph(files, tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    let supported = ["plain", "twoGetters", "explicitGetter", "qualifiedReturn", "separateFile"].contains(scenario)
    for payload in [try GraphArchive.encode(head), try JSONEncoder().encode(head)] {
        let saved = try GraphArchive.decode(payload), graph = try #require(saved.dependencies)
        let factory = try #require(graph.functions.values.first { $0.swiftTestingRuntimeArguments != nil })
        #expect(SwiftTestingRuntimeProof.arguments(factory, in: graph) == supported, "\(scenario)")
        let failures = factory.swiftTestingRuntimeArguments?.authenticationFailures ?? [:]
        #expect(failures.isEmpty == supported, "\(scenario)")
        let audit = try SwiftTestingRuntimeAudit.inspect(saved)
        #expect(audit.factories[factory.id]?.argumentAuthenticationFailures == factory.swiftTestingRuntimeArguments?.authenticationFailures)
        if !supported {
            #expect(failures.values.allSatisfy { $0.contains("protocol declaration") || $0.contains("witness slots") })
        }
        var otherBase = saved.sources
        otherBase["UI:Tests.swift"] = .parse(try #require(files["Tests.swift"]).replacingOccurrences(of: "let _ = 2", with: "let _ = 1"), path: "Tests.swift", module: "UI")
        let other = XcodeHeadOnlySelector.select(current: saved, source: .init(base: otherBase, mappings: saved.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
        if supported {
            #expect(other.selectedTests == [tests[1]], "\(scenario): \(other.diagnostics.map(\.message))")
        } else {
            #expect(other.selectedTests.contains(tests[1]))
            #expect(other.selectedTests.contains(tests[2]))
            #expect(!other.diagnostics.isEmpty)
        }
        guard supported else { continue }
        var getterBase = saved.sources
        getterBase["UI:Tests.swift"] = .parse(try #require(files["Tests.swift"]).replacingOccurrences(of: "return \"head\"", with: "return \"base\""), path: "Tests.swift", module: "UI")
        let getter = XcodeHeadOnlySelector.select(current: saved, source: .init(base: getterBase, mappings: saved.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
        #expect(getter.selectedTests == [tests[0]], "\(scenario): \(getter.diagnostics.map(\.message))")
        let provider = try #require(factory.swiftTestingRuntimeArguments?.scalarElements?.keys.first)
        for fault in ["legacy", "missing", "version", "type", "count", "module", "signature", "witness", "capture", "extraProvider", "overlap", "contradictoryFailure"] {
            var damaged = graph
            switch fault {
            case "legacy": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.version = 2
            case "missing": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.scalarElements = nil
            case "version": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.scalarElements?[provider]?.version = 99
            case "type": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.scalarElements?[provider]?.type = "Other.String"
            case "count": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.scalarElements?[provider]?.projectConformanceCount = 0
            case "module": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.scalarElements?[provider]?.conformances[0].module = "Testing"
            case "signature": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.scalarElements?[provider]?.conformances[0].signatures = [:]
            case "extraProvider": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.scalarElements?["unknown"] = factory.swiftTestingRuntimeArguments?.scalarElements?[provider]
            case "overlap": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.enumElements = [provider: .init(type: "UI.Enum", cases: ["one"], conformances: [])]
            case "contradictoryFailure": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.authenticationFailures = [provider: "Missing proof"]
            default:
                let witness = try #require(factory.swiftTestingRuntimeArguments?.scalarElements?[provider]?.conformances.first?.witnesses.values.first)
                if fault == "witness" { damaged.functions.removeValue(forKey: witness) }
                else { damaged.functions[witness]?.captureModules = nil }
            }
            #expect(!SwiftTestingRuntimeProof.arguments(try #require(damaged.functions[factory.id]), in: damaged), "\(scenario): \(fault)")
        }
    }
}
