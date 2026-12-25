// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private final class EnumHashObservations: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.lock(); defer { lock.unlock() }; count += 1 }
    func read() -> Int { lock.lock(); defer { lock.unlock() }; return count }
}
private let enumHashObservations = EnumHashObservations()
private let enumEqualityObservations = EnumHashObservations()
private enum NativeMetadataEnum: CaseIterable, Hashable {
    case first, second
    static func == (lhs: Self, rhs: Self) -> Bool {
        enumEqualityObservations.record()
        switch (lhs, rhs) {
        case (.first, .first), (.second, .second): return true
        default: return false
        }
    }
    func hash(into hasher: inout Hasher) {
        enumHashObservations.record()
        hasher.combine(self == .first ? 0 : 1)
    }
}

// Exercise the selected SDK itself, rather than assuming every conformance is
// invoked when Testing creates argument descriptions and IDs. Hashable is not
// an argument encoder; the unrelated user witness must not become a graph edge.
@Test(arguments: NativeMetadataEnum.allCases)
private func nativeTestingEnumMetadataDoesNotInvokeComparisonOrHash(_ value: NativeMetadataEnum) {
    #expect(enumHashObservations.read() == 0)
    #expect(enumEqualityObservations.read() == 0)
}

// CustomTestReflectable is absent from the Testing SDK shipped with Swift
// 6.3.3. Keep its native control on the SDK that provides the protocol; do not
// replace that native SDK witness with a project-defined lookalike.
#if compiler(>=6.4)
private let sdkTestReflectionScenarios = ["testMirror"]
#else
private let sdkTestReflectionScenarios: [String] = []
#endif
private let enumArgumentScenarios = ["literal", "allCases", "nested", "mainActorNested", "separateFile", "cartesian", "cartesianLiteral", "description", "extensionDescription", "debugDescription", "mirror", "testDescription", "encoding", "testEncoding", "identity", "raw", "payload", "sharedGetter", "effectfulProvider"] + sdkTestReflectionScenarios

@Test(arguments: enumArgumentScenarios)
func compiledEnumTestingArgumentProviders(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("testing-enum-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let extra: String
    let members: String
    switch scenario {
    case "description": extra = ", CustomStringConvertible"; members = "var description: String { shared = true; return \"value\" }"
    case "debugDescription": extra = ", CustomDebugStringConvertible"; members = "var debugDescription: String { shared = true; return \"value\" }"
    case "mirror": extra = ", CustomReflectable"; members = "var customMirror: Mirror { shared = true; return Mirror(self, children: [:]) }"
    case "testMirror": extra = ", CustomTestReflectable"; members = "var customTestMirror: Mirror { shared = true; return Mirror(self, children: [:]) }"
    case "testDescription": extra = ", CustomTestStringConvertible"; members = "var testDescription: String { shared = true; return \"value\" }"
    case "encoding": extra = ", Encodable"; members = "func encode(to encoder: any Encoder) throws { shared = true }"
    case "testEncoding": extra = ", CustomTestArgumentEncodable"; members = "func encodeTestArgument(to encoder: some Encoder) throws { shared = true }"
    case "identity": extra = ", Identifiable"; members = "var id: Int { shared = true; return 1 }"
    case "sharedGetter": extra = ""; members = "static var allCases: [Self] { shared = true; return [.search, .tagManager] }"
    default: extra = ""; members = ""
    }
    let raw = scenario == "raw"
    let definition = """
    enum Surface: \(raw ? "String, " : "")CaseIterable\(extra) {
        case search\(raw ? " = \"search\"" : ""), tagManager\(raw ? " = \"tagManager\"" : "")
        \(scenario == "payload" ? "case other(Int)\nstatic var allCases: [Self] { [.search, .tagManager] }" : members)
    }
    """
    let nested = ["nested", "mainActorNested"].contains(scenario)
    let type = nested ? "Types.Surface" : "Surface"
    let declarations = nested ? (scenario == "mainActorNested" ? "@MainActor " : "") + "struct Types { \(definition) }" : definition
    let arguments = ["allCases", "sharedGetter", "nested", "cartesian"].contains(scenario) ? type + ".allCases" :
        (scenario == "effectfulProvider" ? "values()" : "[" + type + ".search, .tagManager]")
    let cartesian = ["cartesian", "cartesianLiteral"].contains(scenario)
    let text = """
    import Testing
    nonisolated(unsafe) var shared = false
    \(declarations)
    \(scenario == "extensionDescription" ? "extension Surface: CustomStringConvertible { var description: String { shared = true; return \"value\" } }" : "")
    \(scenario == "effectfulProvider" ? "func values() -> [Surface] { shared = true; return [.search, .tagManager] }" : "")
    struct Selected { @Test(arguments: \(arguments)\(cartesian ? ", [true, false]" : "")) func value(_ surface: \(type)\(cartesian ? ", _ available: Bool" : "")) {} }
    struct Other { @Test func unrelated() { let _ = 2 } }
    """
    let tests = ["UI/Other/unrelated()", cartesian ? "UI/Selected/value(_:_:)" : "UI/Selected/value(_:)"]
    var files = ["Tests.swift": text]
    if scenario == "separateFile" {
        files["Tests.swift"] = text.replacingOccurrences(of: declarations, with: "")
        files["Arguments.swift"] = "import Testing\n" + declarations
    }
    let head = try boundaryGraph(files, tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    let supported = ["literal", "allCases", "nested", "mainActorNested", "separateFile", "cartesian", "cartesianLiteral"].contains(scenario)
    let graph = try #require(head.dependencies)
    if let directory = ProcessInfo.processInfo.environment["IMPACT_ENUM_PROOF_DEBUG"] {
        try JSONEncoder().encode(head).write(to: URL(fileURLWithPath: directory).appendingPathComponent(scenario + ".json"))
    }
    let factory = try #require(graph.functions.values.first { $0.swiftTestingRuntimeArguments != nil })
    #expect(SwiftTestingRuntimeProof.arguments(factory, in: graph) == supported, "\(scenario)")
    for payload in [try GraphArchive.encode(head), try JSONEncoder().encode(head)] {
        let saved = try GraphArchive.decode(payload)
        var old = saved.sources
        old["UI:Tests.swift"] = .parse(try #require(files["Tests.swift"]).replacingOccurrences(of: "let _ = 2", with: "let _ = 1"), path: "Tests.swift", module: "UI")
        let report = XcodeHeadOnlySelector.select(current: saved, source: .init(base: old, mappings: saved.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
        #expect(report.selectedTests == (supported ? [tests[0]] : tests), "\(scenario): \(report.diagnostics.map(\.message))")
        guard supported else { continue }
        var argumentBase = saved.sources
        let argumentPath = scenario == "separateFile" ? "Arguments.swift" : "Tests.swift"
        argumentBase["UI:" + argumentPath] = .parse(try #require(files[argumentPath]).replacingOccurrences(of: "case search, tagManager", with: "case search, tagManager, oldCase"),
            path: argumentPath, module: "UI")
        let edit = XcodeHeadOnlySelector.select(current: saved, source: .init(base: argumentBase, mappings: saved.mappings),
            changes: [.init(path: argumentPath)], baseRevision: "base")
        #expect(edit.selectedTests.contains(tests[1]))
        let archived = try #require(saved.dependencies)
        let provider = try #require(factory.swiftTestingRuntimeArguments?.enumElements?.keys.first)
        for fault in ["missing", "version", "legacyArguments", "missingTypes", "missingInventory", "type", "payload", "conformance", "state", "instructions", "references", "extraEdge", "lifetime", "getterSignature", "getterState"] {
            var damaged = archived
            switch fault {
            case "missing": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.enumElements = nil
            case "version": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.enumElements?[provider]?.version = 99
            case "legacyArguments": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.version = 1
            case "missingTypes": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.elementTypes = nil
            case "missingInventory": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.conformanceInventoryComplete = nil
            case "type": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.enumElements?[provider]?.type = "Other.Surface"
            case "payload": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.enumElements?[provider]?.cases = []
            case "conformance": damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.enumElements?[provider]?.conformances.append("CustomReflectable")
            case "state": damaged.functions[provider]?.stateAccesses = ["shared"]
            case "instructions": damaged.functions[provider]?.hasModeledDiscoveryInstructions = nil
            case "references": damaged.functions[provider]?.compilerReferences = nil
            case "extraEdge": damaged.functions[provider]?.dependencies.insert("unmodeled")
            case "getterSignature", "getterState":
                guard let getter = factory.swiftTestingRuntimeArguments?.enumElements?[provider]?.getter else { continue }
                if fault == "getterSignature" { damaged.functions[factory.id]?.swiftTestingRuntimeArguments?.enumElements?[provider]?.getterType = "Other.Surface" }
                else { damaged.functions[getter]?.stateAccesses = ["shared"] }
            default: damaged.functions[provider]?.mayDestroyValue = true
            }
            #expect(!SwiftTestingRuntimeProof.arguments(try #require(damaged.functions[factory.id]), in: damaged), "\(scenario): \(fault)")
        }
    }
}

@Test(arguments: ["String", "Bool"])
func compiledNativeTestingArgumentRetroactiveEncoders(type: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("testing-encoder-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let text = """
    import Testing
    nonisolated(unsafe) var shared = false
    extension \(type): @retroactive CustomTestArgumentEncodable {
        public func encodeTestArgument(to encoder: some Encoder) throws { shared = true }
    }
    struct Selected { @Test(arguments: [\(type == "String" ? "\"value\"" : "true")]) func value(_ value: \(type)) {} }
    struct Other { @Test func unrelated() { let _ = 2 } }
    """
    let tests = ["UI/Other/unrelated()", "UI/Selected/value(_:)"]
    let head = try boundaryGraph(["Tests.swift": text], tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    for data in [try GraphArchive.encode(head), try JSONEncoder().encode(head)] {
        let saved = try GraphArchive.decode(data), graph = try #require(saved.dependencies)
        let factory = try #require(graph.functions.values.first { $0.swiftTestingRuntimeArguments != nil })
        #expect(!SwiftTestingRuntimeProof.arguments(factory, in: graph))
        var old = saved.sources
        old["UI:Tests.swift"] = .parse(text.replacingOccurrences(of: "let _ = 2", with: "let _ = 1"), path: "Tests.swift", module: "UI")
        let report = XcodeHeadOnlySelector.select(current: saved, source: .init(base: old, mappings: saved.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
        #expect(report.selectedTests == tests)
        var oldEncoder = saved.sources
        oldEncoder["UI:Tests.swift"] = .parse(text.replacingOccurrences(of: "{ shared = true }", with: "{ shared = false }"),
            path: "Tests.swift", module: "UI")
        let encoderEdit = XcodeHeadOnlySelector.select(current: saved, source: .init(base: oldEncoder, mappings: saved.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
        // The SDK invokes this witness dynamically while encoding arguments.
        // No explicit Swift call in the test body can supply that edge.
        #expect(encoderEdit.selectedTests.contains(tests[1]))
    }
}

@Test(arguments: ["definition", "external", "attributed", "unknownDefinition", "unknownExternal",
                  "genericTrailer", "genericProtocol", "genericAttribute", "genericMonomorphicReceiver", "definitionTrailer"])
func testingArgumentConformanceInventoryRefusesUnparsedHeaders(scenario: String) throws {
    let header: String
    switch scenario {
    case "definition": header = "sil_witness_table hidden Bool: CustomTestArgumentEncodable module App {\n}"
    case "external": header = "sil_witness_table Bool: CustomTestArgumentEncodable module App"
    case "attributed": header = "sil_witness_table hidden [serialized] Bool: CustomTestArgumentEncodable module App {\n}"
    case "unknownDefinition": header = "sil_witness_table [unknown] [broken Bool: CustomTestArgumentEncodable module App {\n}"
    case "genericTrailer": header = "sil_witness_table Bool: CustomTestArgumentEncodable module App unexpected<T>"
    case "genericProtocol": header = "sil_witness_table Bool: CustomTestArgumentEncodable<T> module App {\n}"
    case "genericAttribute": header = "sil_witness_table [unknown<T>] [broken Bool: CustomTestArgumentEncodable module App {\n}"
    case "genericMonomorphicReceiver": header = "sil_witness_table <T> Bool: CustomTestArgumentEncodable module App {\n}"
    case "definitionTrailer": header = "sil_witness_table Bool: CustomTestArgumentEncodable module App { unexpected<T>\n}"
    default: header = "sil_witness_table Bool: CustomTestArgumentEncodable module App unexpected"
    }
    let parsed = SILParser.parse("sil_stage canonical\nimport Swift\n" + header, module: "App", sourceRoot: URL(fileURLWithPath: "/"))
    let supported = ["definition", "external", "attributed"].contains(scenario)
    for payload in [try GraphArchive.encodeValue(parsed), try JSONEncoder().encode(parsed)] {
        let saved = try GraphArchive.decodeValue(SILModule.self, from: payload)
        #expect(saved.dispatchTargets[SILModule.argumentInventoryPrefix + "App"] == [supported ? "version:1" : "unparsed"])
        #expect(saved.dispatchTargets[SILModule.argumentConformancePrefix + "App:Bool"] == (supported ? ["CustomTestArgumentEncodable"] : nil))
    }
}
