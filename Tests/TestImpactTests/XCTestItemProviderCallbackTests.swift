// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func itemProviderConsumersRetainProtocolCallbacks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import Foundation
    final class Provider: NSObject, NSItemProviderWriting {
        static var writableTypeIdentifiersForItemProvider: [String] {
            _ = try? String(contentsOfFile: #filePath, encoding: .utf8)
            return ["public.text"]
        }
        func loadData(withTypeIdentifier typeIdentifier: String,
                      forItemProviderCompletionHandler completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress? {
            completionHandler(Data(), nil)
            return nil
        }
    }
    final class Cases: XCTestCase {
        func testInitialize() { _ = NSItemProvider(object: Provider()) }
        func testInitializerFunction() {
            let make: (any NSItemProviderWriting) -> NSItemProvider = NSItemProvider.init(object:)
            _ = make(Provider())
        }
        func testRegister() { NSItemProvider().registerObject(Provider(), visibility: .all) }
        func testRegisterFunction() {
            let register: (any NSItemProviderWriting, NSItemProviderRepresentationVisibility) -> Void = NSItemProvider().registerObject
            register(Provider(), .all)
        }
        func testIndependent() { _ = [1, 2].count }
    }
    """
    let tests = ["Initialize", "InitializerFunction", "Register", "RegisterFunction", "Independent"]
        .map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies), snapshot = try #require(current.sources[key])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        var legacy = graph
        for id in legacy.functions.keys {
            legacy.functions[id]?.compilerReferences = nil
            legacy.functions[id]?.receiverTypeOrigins = nil
            legacy.functions[id]?.receiverGenericCalls = nil
        }
        for compiled in [graph, legacy] {
            for test in tests.dropLast() {
                #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: compiled, fileInputs: inputs,
                    perEntry: true)?.contains("Foundation callback") == true, "\(test)")
            }
            #expect(XCTestSelectorDispatch.compilerBlocker(for: tests.last!, graph: compiled, fileInputs: inputs,
                perEntry: true) == nil)
        }
    }
}

@Test func foreignProtocolExistentialsRequireCallbackEvidence() {
    var node = FunctionNode(id: "call", module: "UI", name: "call")
    for type in ["(Receiver) -> (any UnmodeledProtocol) -> Void",
                 "(Receiver) -> ((any UnmodeledProtocol)?) -> Void",
                 "(Receiver) -> ((any UnmodeledProtocol).Type) -> Void",
                 "(Receiver) -> () -> any UnmodeledProtocol"] {
        node.dynamicCallSignatures = ["objc_method Receiver.consume!foreign : " + type]
        #expect(XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: []) == true)
    }
    // Inspect type tokens, not substrings in a declaration or a concrete type.
    node.dynamicCallSignatures = ["objc_method Receiver.any!foreign : (Receiver) -> (Company, Bool) -> Void"]
    #expect(XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: []) == false)
}
