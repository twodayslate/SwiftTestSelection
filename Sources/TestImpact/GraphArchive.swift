// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Versioned binary graph interchange. JSON remains readable and is accepted by
/// decode; the compact representation interns repeated symbols, paths and text.
public enum GraphArchive {
    private static let magic = Data("STIGRAPH1\n".utf8)
    private struct Envelope: Codable {
        var metadata: Data
        var graph: PackedGraph?
        var importedSymbols: Set<String>? = nil
        var sharedSymbols: Set<String>? = nil
        var dispatch: [String: Set<String>]?
        var externalWitnesses: [String: Set<String>]? = nil
    }
    private struct PackedGraph: Codable {
        var strings: [String]
        var nodes: Data
        var tests: [String: [Int]]
        var toolchain: String
        var schema: Int
        var diagnostics: [String]
        var testDiagnostics: [String: [String]]
        var compilerClassIdentities: [String: CompilerClassIdentity]?
        var manifestNamedImplementations: Set<String>?
        var compilerImplicitImports: [String: Set<String>]?
        var assertionFormattingSites: [String: Set<String>]?
        var fileOperandCallees: [Int: Set<String>]?
        var captureModules: [String: Set<String>]?
        var dynamicDeclarationModules: [String: [String: Set<String>]]?
        var modeledDiscoveryBodies: Set<Int>?
        var nominalTypeContexts: [String: String]?
        var instructionSourceLines: [String: [String: Set<Int>]]?
        var independentDependencies: [String: Set<String>]?
        var branchReferences: [String: SILBranchReferences.Body]?
        var processEnvironment: [String: SILProcessEnvironment.Evidence]?
        /// Optional for archives written before factory-effect evidence existed.
        var testVTableEntries: [String: Set<String>]?
        var swiftTestingEntryRoots: [String: [Int]]?
        var swiftTestingProcessInventoryVersion: Int?
        var swiftTestingProcessFailures: [String: String]?
        var swiftTestingSDKRunnerTargets: Set<String>?
        var swiftTestingFactoriesByTarget: [String: Set<String>]?
        var swiftTestingCasesByTarget: [String: Set<XCTestDiscoveryCase>]?
        var swiftTestingLinkedRecordsVerified: Bool?
        var swiftTestingRegisteredFactories: [String: Set<String>]?
        var swiftTestingSuiteWitnesses: [String: Set<String>]?
        var swiftTestingFormattingRequirements: [String: Set<String>]?
        var swiftTestingDiscoveryReferences: [String: Set<String>]?
        var swiftTestingTraitProducers: [String: Set<String>]?
        var swiftTestingRuntimeBodies: [String: SwiftTestingRuntimeProof.Body]?
        var swiftTestingTaskLocals: [String: SwiftTestingTaskLocalProof.Evidence]?
        var genericDispatch: [String: SILGenericDispatch.Body]?
        var swiftTestingCaseProviders: [String: SwiftTestingCaseProviderProof.Evidence]?
        var swiftTestingScopeFlows: [String: SwiftTestingRuntimeProof.ScopeFlow]?
        var swiftTestingRuntimeArguments: [String: SwiftTestingRuntimeProof.Arguments]?
        var swiftTestingRuntimeTraits: [String: SwiftTestingRuntimeProof.Traits]?
        var swiftTestingRuntimeWitnesses: [String: [String: Bool]]?
        var swiftTestingExistentialTypes: [String: Set<String>]?
        var swiftTestingFactoryTypes: [String: String]?
        var swiftTestingCommentOnlyFactories: [String: String]?
        var swiftTestingEmptyFactories: [String: String]?
        var swiftTestingDeferredProviderCounts: [String: Int]?
        var swiftTestingConditionsByFunction: [String: SwiftTestingFactoryProof.Conditions]?
        init(_ graph: DependencyGraph) {
            var table: [String] = [], ids: [String: Int] = [:]
            func intern(_ s: String) -> Int {
                if let id = ids[s] { return id }
                let id = table.count; table.append(s); ids[s] = id; return id
            }
            var words: [UInt64] = []
            for key in graph.functions.keys.sorted() {
                let n = graph.functions[key]!
                var row = [intern(key), intern(n.module), intern(n.name), n.regions.count]
                for r in n.regions { row += [intern(r.path), r.startLine, r.endLine] }
                for values in [n.dependencies, n.uncertainties, n.dynamicDeclarations, n.resolvedDynamicDeclarations] {
                    row.append(values.count); row += values.sorted().map(intern)
                }
                let optionalEvidence = [n.compilerReferences, n.dynamicCallSignatures, n.stateAccesses, n.receiverTypeOrigins, n.receiverGenericCalls, n.dynamicCallSites, n.receiverErrorEffects, n.receiverIndirectErrorEffects]
                let lastEvidence = n.mayDestroyValue == nil ? optionalEvidence.lastIndex(where: { $0 != nil }) : optionalEvidence.indices.last
                if let last = lastEvidence {
                    for values in optionalEvidence[...last] {
                        if let values { row.append(values.count); row += values.sorted().map(intern) }
                        else { row.append(-1) }
                    }
                }
                if let cleanup = n.mayDestroyValue { row.append(cleanup ? 1 : 0) }
                words.append(UInt64(row.count).littleEndian)
                words += row.map { UInt64(bitPattern: Int64($0)).littleEndian }
            }
            nodes = words.withUnsafeBytes { Data($0) }
            tests = graph.tests.mapValues { $0.sorted().map(intern) }
            swiftTestingEntryRoots = graph.swiftTestingEntryRoots?.mapValues { $0.sorted().map(intern) }
            strings = table; toolchain = graph.toolchain; schema = graph.schemaVersion
            diagnostics = graph.diagnostics; testDiagnostics = graph.testDiagnostics
            compilerClassIdentities = graph.compilerClassIdentities
            manifestNamedImplementations = graph.manifestNamedImplementations
            compilerImplicitImports = graph.compilerImplicitImports
            assertionFormattingSites = graph.functions.compactMapValues(\.assertionFormattingSites)
            // Intern the node key even for an audited empty inventory. A missing
            // map or individual entry must still decode to unknown.
            fileOperandCallees = Dictionary(uniqueKeysWithValues: graph.functions.compactMap { key, node in
                node.fileOperandCallees.map { (ids[key]!, $0) }
            })
            modeledDiscoveryBodies = Set(graph.functions.values.filter { $0.hasModeledDiscoveryInstructions == true }.map { ids[$0.id]! })
            nominalTypeContexts = graph.functions.compactMapValues(\.nominalTypeContext)
            instructionSourceLines = graph.functions.compactMapValues(\.instructionSourceLines)
            independentDependencies = graph.functions.compactMapValues(\.independentDependencies)
            branchReferences = graph.functions.compactMapValues(\.branchReferences)
            processEnvironment = graph.functions.compactMapValues(\.processEnvironment)
            testVTableEntries = graph.testVTableEntries
            swiftTestingProcessInventoryVersion = graph.swiftTestingProcessInventoryVersion
            swiftTestingProcessFailures = graph.swiftTestingProcessFailures
            swiftTestingSDKRunnerTargets = graph.swiftTestingSDKRunnerTargets
            swiftTestingFactoriesByTarget = graph.swiftTestingFactoriesByTarget
            swiftTestingCasesByTarget = graph.swiftTestingCasesByTarget
            swiftTestingLinkedRecordsVerified = graph.swiftTestingLinkedRecordsVerified
            swiftTestingRegisteredFactories = graph.swiftTestingRegisteredFactories
            swiftTestingSuiteWitnesses = graph.swiftTestingSuiteWitnesses
            swiftTestingFormattingRequirements = graph.functions.compactMapValues(\.swiftTestingFormattingRequirements)
            swiftTestingDiscoveryReferences = graph.functions.compactMapValues(\.swiftTestingDiscoveryReferences)
            swiftTestingTraitProducers = graph.functions.compactMapValues(\.swiftTestingTraitProducers)
            swiftTestingRuntimeBodies = graph.functions.compactMapValues(\.swiftTestingRuntimeBody)
            swiftTestingTaskLocals = graph.functions.compactMapValues(\.swiftTestingTaskLocal)
            genericDispatch = graph.functions.compactMapValues(\.genericDispatch)
            swiftTestingCaseProviders = graph.functions.compactMapValues(\.swiftTestingCaseProvider)
            swiftTestingScopeFlows = graph.functions.compactMapValues(\.swiftTestingScopeFlow)
            swiftTestingRuntimeArguments = graph.functions.compactMapValues(\.swiftTestingRuntimeArguments)
            swiftTestingRuntimeTraits = graph.functions.compactMapValues(\.swiftTestingRuntimeTraits)
            swiftTestingRuntimeWitnesses = graph.functions.compactMapValues(\.swiftTestingRuntimeWitnesses)
            swiftTestingExistentialTypes = graph.functions.compactMapValues(\.swiftTestingExistentialTypes)
            swiftTestingFactoryTypes = graph.functions.compactMapValues(\.swiftTestingFactoryType)
            swiftTestingCommentOnlyFactories = graph.functions.compactMapValues(\.swiftTestingCommentOnlyFactory)
            swiftTestingEmptyFactories = graph.functions.compactMapValues(\.swiftTestingEmptyFactory)
            swiftTestingDeferredProviderCounts = graph.functions.compactMapValues(\.swiftTestingDeferredProviderCount)
            swiftTestingConditionsByFunction = graph.functions.compactMapValues(\.swiftTestingDeferredConditions)
            captureModules = graph.functions.compactMapValues(\.captureModules)
            dynamicDeclarationModules = graph.functions.compactMapValues(\.dynamicDeclarationModules)
        }
        func unpack() throws -> DependencyGraph {
            func string(_ id: Int) throws -> String {
                guard strings.indices.contains(id) else { throw ImpactError("Invalid compact graph string reference") }
                return strings[id]
            }
            var graph = DependencyGraph(toolchain: toolchain, diagnostics: diagnostics)
            graph.schemaVersion = schema; graph.testDiagnostics = testDiagnostics
            graph.testVTableEntries = testVTableEntries
            graph.swiftTestingProcessInventoryVersion = swiftTestingProcessInventoryVersion
            graph.swiftTestingProcessFailures = swiftTestingProcessFailures
            graph.swiftTestingSDKRunnerTargets = swiftTestingSDKRunnerTargets
            graph.swiftTestingFactoriesByTarget = swiftTestingFactoriesByTarget
            graph.swiftTestingCasesByTarget = swiftTestingCasesByTarget
            graph.swiftTestingLinkedRecordsVerified = swiftTestingLinkedRecordsVerified
            graph.swiftTestingRegisteredFactories = swiftTestingRegisteredFactories
            graph.swiftTestingSuiteWitnesses = swiftTestingSuiteWitnesses
            graph.compilerClassIdentities = compilerClassIdentities
            graph.manifestNamedImplementations = manifestNamedImplementations
            graph.compilerImplicitImports = compilerImplicitImports
            guard nodes.count.isMultiple(of: 8) else { throw ImpactError("Truncated compact graph integers") }
            let words: [Int] = nodes.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 8).map {
                    Int(Int64(bitPattern: UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt64.self))))
                }
            }
            var offset = 0
            while offset < words.count {
                let length = words[offset]; offset += 1
                guard length >= 0, length <= words.count - offset else { throw ImpactError("Invalid compact graph record length") }
                let row = Array(words[offset..<(offset + length)])
                offset += length
                var cursor = 0
                func next() throws -> Int {
                    guard row.indices.contains(cursor) else { throw ImpactError("Truncated compact graph node") }
                    defer { cursor += 1 }; return row[cursor]
                }
                func count() throws -> Int {
                    let n = try next()
                    guard n >= 0, n <= row.count - cursor else { throw ImpactError("Invalid compact graph count") }
                    return n
                }
                var node = try FunctionNode(id: string(next()), module: string(next()), name: string(next()))
                for _ in 0..<(try count()) {
                    node.regions.append(try SourceRegion(path: string(next()), startLine: next(), endLine: next()))
                }
                func values() throws -> Set<String> {
                    try Set((0..<(try count())).map { _ in try string(next()) })
                }
                node.dependencies = try values(); node.uncertainties = try values()
                node.dynamicDeclarations = try values(); node.resolvedDynamicDeclarations = try values()
                if cursor < row.count {
                    if row[cursor] == -1 { cursor += 1 }
                    else { node.compilerReferences = try values() }
                }
                if cursor < row.count {
                    if row[cursor] == -1 { cursor += 1 }
                    else { node.dynamicCallSignatures = try values() }
                }
                if cursor < row.count {
                    if row[cursor] == -1 { cursor += 1 }
                    else { node.stateAccesses = try values() }
                }
                if cursor < row.count {
                    if row[cursor] == -1 { cursor += 1 }
                    else { node.receiverTypeOrigins = try values() }
                }
                if cursor < row.count {
                    if row[cursor] == -1 { cursor += 1 }
                    else { node.receiverGenericCalls = try values() }
                }
                if cursor < row.count {
                    if row[cursor] == -1 { cursor += 1 }
                    else { node.dynamicCallSites = try values() }
                }
                if cursor < row.count {
                    if row[cursor] == -1 { cursor += 1 }
                    else { node.receiverErrorEffects = try values() }
                }
                if cursor < row.count {
                    if row[cursor] == -1 { cursor += 1 }
                    else { node.receiverIndirectErrorEffects = try values() }
                }
                if cursor < row.count {
                    guard row[cursor] == 0 || row[cursor] == 1 else { throw ImpactError("Invalid compact graph lifetime flag") }
                    node.mayDestroyValue = row[cursor] == 1
                    cursor += 1
                }
                guard cursor == row.count, graph.functions[node.id] == nil else { throw ImpactError("Invalid compact graph node record") }
                if modeledDiscoveryBodies?.contains(row[0]) == true { node.hasModeledDiscoveryInstructions = true }
                node.nominalTypeContext = nominalTypeContexts?[node.id]
                node.instructionSourceLines = instructionSourceLines?[node.id]
                node.independentDependencies = independentDependencies?[node.id]
                node.branchReferences = branchReferences?[node.id]
                node.processEnvironment = processEnvironment?[node.id]
                node.swiftTestingFormattingRequirements = swiftTestingFormattingRequirements?[node.id]
                node.swiftTestingDiscoveryReferences = swiftTestingDiscoveryReferences?[node.id]
                node.swiftTestingTraitProducers = swiftTestingTraitProducers?[node.id]
                node.swiftTestingRuntimeBody = swiftTestingRuntimeBodies?[node.id]
                node.swiftTestingTaskLocal = swiftTestingTaskLocals?[node.id]
                node.genericDispatch = genericDispatch?[node.id]
                node.swiftTestingCaseProvider = swiftTestingCaseProviders?[node.id]
                node.swiftTestingScopeFlow = swiftTestingScopeFlows?[node.id]
                node.swiftTestingRuntimeArguments = swiftTestingRuntimeArguments?[node.id]
                node.swiftTestingRuntimeTraits = swiftTestingRuntimeTraits?[node.id]
                node.swiftTestingRuntimeWitnesses = swiftTestingRuntimeWitnesses?[node.id]
                node.swiftTestingExistentialTypes = swiftTestingExistentialTypes?[node.id]
                node.swiftTestingFactoryType = swiftTestingFactoryTypes?[node.id]
                node.swiftTestingCommentOnlyFactory = swiftTestingCommentOnlyFactories?[node.id]
                node.swiftTestingEmptyFactory = swiftTestingEmptyFactories?[node.id]
                node.swiftTestingDeferredProviderCount = swiftTestingDeferredProviderCounts?[node.id]
                node.swiftTestingDeferredConditions = swiftTestingConditionsByFunction?[node.id]
                node.captureModules = captureModules?[node.id]
                node.assertionFormattingSites = assertionFormattingSites?[node.id]
                node.fileOperandCallees = fileOperandCallees?[row[0]]
                node.dynamicDeclarationModules = dynamicDeclarationModules?[node.id]
                graph.functions[node.id] = node
            }
            graph.swiftTestingEntryRoots = try swiftTestingEntryRoots?.mapValues { try Set($0.map(string)) }
            graph.tests = try tests.mapValues { try Set($0.map(string)) }
            return graph
        }
    }
    public static func encode(_ graph: XcodeTestGraph) throws -> Data { try encodeValue(graph) }
    public static func decode(_ data: Data) throws -> XcodeTestGraph { try decodeValue(XcodeTestGraph.self, from: data) }

    static func encodeValue<T: Encodable>(_ value: T) throws -> Data {
        let envelope: Envelope
        if var graph = value as? XcodeTestGraph {
            let packed = graph.dependencies.map(PackedGraph.init); graph.dependencies = nil
            envelope = try Envelope(metadata: JSONEncoder().encode(graph), graph: packed)
        } else if let module = value as? SILModule {
            envelope = Envelope(metadata: Data(), graph: PackedGraph(DependencyGraph(functions: module.functions)), importedSymbols: module.importedSymbols, sharedSymbols: module.sharedSymbols, dispatch: module.dispatchTargets, externalWitnesses: module.externalWitnesses)
        } else { return try JSONEncoder().encode(value) }
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        let payload = try encoder.encode(envelope)
        return magic + Data(XcodeGraphCache.digest(payload).utf8) + payload
    }
    private static func upgradeDiscovery(_ snapshot: inout XcodeTestGraph) {
        guard var graph = snapshot.dependencies, !graph.tests.isEmpty else { return }
        SwiftTestingDiscoveryRoots.restore(modules: snapshot.modules, sources: snapshot.comparisonGraph.sources, graph: &graph)
        snapshot.dependencies = graph
    }

    private static func checkedPayload(_ data: Data) throws -> Data {
        guard data.count >= magic.count + 64 else { throw ImpactError("Truncated compact graph") }
        let payload = data.dropFirst(magic.count + 64)
        guard String(decoding: data.dropFirst(magic.count).prefix(64), as: UTF8.self) == XcodeGraphCache.digest(payload) else {
            throw ImpactError("Compact graph checksum mismatch")
        }
        return payload
    }

    /// Independent reads from the same immutable, checksummed envelope.
    /// Keep the dependency graph mandatory. The header is sufficient to
    /// start authenticating the build, never to validate mappings or run.
    struct PendingDependencies: Sendable {
        private struct Header: Decodable {
            struct Graph: Decodable { var schema: Int }
            var metadata: Data
            var graph: Graph
        }
        private enum Part: Sendable {
            case dependencies(DependencyGraph)
            case verified(XcodeTestGraph)
        }

        private let payload: Data
        let metadata: XcodeTestGraph

        init?(_ data: Data) throws {
            guard data.starts(with: magic) else { return nil }
            payload = try checkedPayload(data)
            let header = try PropertyListDecoder().decode(Header.self, from: payload)
            metadata = try JSONDecoder().decode(XcodeTestGraph.self, from: header.metadata)
            guard metadata.dependencies == nil else { throw ImpactError("Ambiguous compact graph dependencies") }
        }

        /// Both operations must finish successfully before the caller gets
        /// the full graph. Decoding never reopens the graph file.
        func finish(checking verify: @escaping @Sendable (inout XcodeTestGraph) throws -> Void) throws -> XcodeTestGraph {
            let parts = try BoundedWork.map([true, false], workers: 2) { decode -> Part in
                if decode {
                    let envelope = try PropertyListDecoder().decode(Envelope.self, from: payload)
                    guard let packed = envelope.graph else { throw ImpactError("Missing compact dependency graph") }
                    return .dependencies(try packed.unpack())
                }
                var graph = metadata
                try verify(&graph)
                return .verified(graph)
            }
            guard case .dependencies(let dependencies) = parts[0], case .verified(var graph) = parts[1] else {
                throw ImpactError("Incomplete retained graph verification")
            }
            graph.dependencies = dependencies
            upgradeDiscovery(&graph)
            return graph
        }
    }

    static func decodeValue<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.starts(with: magic) else {
            if type == XcodeTestGraph.self {
                var graph = try JSONDecoder().decode(XcodeTestGraph.self, from: data)
                upgradeDiscovery(&graph)
                return graph as! T
            }
            return try JSONDecoder().decode(type, from: data)
        }
        let envelope = try PropertyListDecoder().decode(Envelope.self, from: checkedPayload(data))
        if type == XcodeTestGraph.self {
            var graph = try JSONDecoder().decode(XcodeTestGraph.self, from: envelope.metadata)
            graph.dependencies = try envelope.graph?.unpack()
            upgradeDiscovery(&graph)
            return graph as! T
        }
        if type == SILModule.self, let packed = envelope.graph, let dispatch = envelope.dispatch {
            return try SILModule(importedSymbols: envelope.importedSymbols, sharedSymbols: envelope.sharedSymbols, functions: packed.unpack().functions, dispatchTargets: dispatch, externalWitnesses: envelope.externalWitnesses) as! T
        }
        throw ImpactError("Unsupported compact graph payload")
    }
}
