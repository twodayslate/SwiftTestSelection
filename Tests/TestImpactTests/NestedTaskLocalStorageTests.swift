// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

/// The consumer's TaskLocal payload is nested inside its production outbox,
/// rather than a top-level test fixture. Initialization and case isolation are
/// independent proofs: recognizing one cannot authorize the other.
@Test(arguments: ["struct", "actor", "enum"], [false, true])
func compiledNestedTaskLocalStorage(owner: String, opaquePayload: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("nested-tasklocal-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("Storage.swift")
    try """
    import Foundation
    \(owner) Outbox {
        struct StorageScope: Sendable {
            \(opaquePayload ? "let directory: URL; let defaultsSuite: String; var makeJournalPreferences: (@Sendable (String?) -> UserDefaults)?" : "let directory: String")
        }
        @TaskLocal static var storageScope: StorageScope?
    }
    """.write(to: file, atomically: true, encoding: .utf8)
    let sil = try CommandRunner.run("xcrun", ["swiftc", "-emit-sil", "-g", "-Onone", "-module-name", "UnitTests", file.path], at: root).text
    var graph = DependencyGraph(functions: SILParser.parse(sil, module: "UnitTests", sourceRoot: root).functions)
    SwiftTestingTaskLocalProof.bind(graph: &graph, compiler: nil)
    let address = try #require(graph.functions.values.first { $0.swiftTestingTaskLocal?.role == "optionalStorage" })
    #expect(address.swiftTestingTaskLocal?.valueType == "Outbox.StorageScope")
    #expect(address.swiftTestingTaskLocal?.typesAuthenticated == true)
    let initializer = try #require(address.swiftTestingTaskLocal?.links["initialize"])
    var snapshot = XcodeTestGraph(targets: [], tests: [])
    snapshot.dependencies = graph
    for data in try [GraphArchive.encode(snapshot), JSONEncoder().encode(snapshot)] {
        let restored = try #require(GraphArchive.decode(data).dependencies)
        let node = try #require(restored.functions[address.id])
        let verifies = SwiftTestingTaskLocalProof.optionalStorage(node, store: "Outbox.StorageScope", in: restored)
        #expect(verifies)
        #expect(!SwiftTestingTaskLocalProof.optionalStorage(node, store: "StorageScope", in: restored))
        #expect(!SwiftTestingTaskLocalProof.optionalStorage(node, store: "Other.StorageScope", in: restored))
        // A valid nil initializer does not account for the lifetime and effects
        // of the actual payload or its later scoped callback.
        #expect(!SwiftTestingRuntimeProof.bounded([node.id], in: restored, scope: true))
        var stale = restored
        stale.functions[node.id]?.swiftTestingTaskLocal?.typesAuthenticated = false
        #expect(!SwiftTestingTaskLocalProof.optionalStorage(try #require(stale.functions[node.id]),
                                                          store: "Outbox.StorageScope", in: stale))
        stale = restored
        stale.functions[initializer]?.dependencies.insert("unreviewedInitializer")
        let staleVerifies = SwiftTestingTaskLocalProof.optionalStorage(node, store: "Outbox.StorageScope", in: stale)
        #expect(!staleVerifies)
    }
    for mutation in ["#Optional.none!enumelt", "[let]", SwiftTestingTaskLocalProof.constructor] {
        #expect(sil.contains(mutation))
        var broken = DependencyGraph(functions: SILParser.parse(
            sil.replacingOccurrences(of: mutation, with: "unverified_initializer"),
            module: "UnitTests", sourceRoot: root).functions)
        SwiftTestingTaskLocalProof.bind(graph: &broken, compiler: nil)
        let brokenVerifies = broken.functions[address.id].map {
            SwiftTestingTaskLocalProof.optionalStorage($0, store: "Outbox.StorageScope", in: broken)
        } ?? false
        #expect(!brokenVerifies)
    }
}
