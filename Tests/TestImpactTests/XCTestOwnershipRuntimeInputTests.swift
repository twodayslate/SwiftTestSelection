// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func unmodeledSDKConsumersRetainRegisteredCallbacks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import Foundation
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    final class Owner: NSObject {}
    final class Reader: NSObject, XMLParserDelegate {
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) { observeSource() }
    }
    var manager: UndoManager?
    var owner: Owner?
    var parser: XMLParser?
    var reader: Reader?
    final class Cases: XCTestCase {
        func testSeed() {
            owner = Owner(); manager = UndoManager(); manager!.groupsByEvent = false
            manager!.beginUndoGrouping()
            manager!.registerUndo(withTarget: owner!) { _ in observeSource() }
            manager!.endUndoGrouping()
            reader = Reader(); parser = XMLParser(data: Data("<root/>".utf8)); parser!.delegate = reader
        }
        func testUndo() { manager!.undo() }
        func testUndoFunction() { let action = manager!.undo; action() }
        func testParse() { _ = parser!.parse() }
        func testParseFunction() { let action = parser!.parse; _ = action() }
        func testIndependent() { _ = [1, 2].count }
    }
    """
    let tests = ["Undo", "UndoFunction", "Parse", "ParseFunction", "Independent", "Seed"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key])
        let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
            sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(snapshot.sourceBlobIDs?.first)],
            structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: Set(tests.dropLast()), retainedByRuntime: &retained) == nil)
        #expect(Set(retained.keys) == Set(tests.prefix(4)))
    }
}

@Test func measurementConsumersRequireConverterCoverage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import Foundation
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    final class Converter: UnitConverter {
        override func baseUnitValue(fromValue value: Double) -> Double { observeSource(); return value }
        override func value(fromBaseUnitValue value: Double) -> Double { observeSource(); return value }
    }
    var cached: Measurement<UnitLength>?
    var other: Measurement<UnitLength>?
    var cachedNumber: NSNumber?
    func compare<T: Equatable>(_ lhs: T, _ rhs: T) -> Bool { lhs == rhs }
    final class Cases: XCTestCase {
        func testSeed() {
            cached = Measurement(value: 42, unit: UnitLength(symbol: "custom", converter: Converter()))
            other = Measurement(value: 42, unit: .meters)
            cachedNumber = NSNumber(value: 42)
        }
        func testFormat() { _ = MeasurementFormatter().string(from: cached!) }
        func testFormatFunction() {
            let render: (Measurement<UnitLength>) -> String = MeasurementFormatter().string
            _ = render(cached!)
        }
        func testConvert() { _ = cached!.converted(to: .meters) }
        func testConvertFunction() { let convert = cached!.converted; _ = convert(.meters) }
        func testMutate() { cached!.convert(to: .meters) }
        func testEqual() { _ = cached! == other! }
        func testUnequal() { _ = cached! != other! }
        func testCompare() { _ = cached! < other! }
        func testAdd() { _ = cached! + other! }
        func testSubtract() { _ = cached! - other! }
        func testGenericCompare() { _ = compare(cached!, other!) }
        func testNumberFormat() { _ = NumberFormatter().string(from: cachedNumber!) }
        func testNumberFormatFunction() {
            let render: (NSNumber) -> String? = NumberFormatter().string(from:)
            _ = render(cachedNumber!)
        }
        func testIndependent() { _ = CGRect.zero; _ = [1, 2].count }
    }
    """
    let tests = ["Format", "FormatFunction", "Convert", "ConvertFunction", "Mutate", "Equal", "Unequal", "Compare", "Add", "Subtract", "GenericCompare", "NumberFormat", "NumberFormatFunction", "Independent", "Seed"]
        .map { "UI/Cases/test" + $0 + "()" }
    let consumers = Set(tests.dropLast(2))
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
            for test in consumers {
                #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: compiled, fileInputs: inputs) != nil, "\(test)")
            }
            #expect(XCTestSelectorDispatch.compilerBlocker(for: tests[tests.count - 2], graph: compiled, fileInputs: inputs) == nil)
        }
        let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
            sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(snapshot.sourceBlobIDs?.first)],
            structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: Set(tests.dropLast()), retainedByRuntime: &retained) == nil)
        // A nominal Array does not close lazy Cocoa storage in a runner with
        // imported SDK subclasses. The full audit retains the count control too.
        #expect(Set(retained.keys) == consumers.union([tests[tests.count - 2]]))
    }
}

@Test func progressConsumersRetainStoredHandlers() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import Foundation
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    var cached: Progress?
    final class Cases: XCTestCase {
        func testSeed() {
            cached = Progress(totalUnitCount: 1)
            cached!.cancellationHandler = { observeSource() }
            cached!.pausingHandler = { observeSource() }
            cached!.resumingHandler = { observeSource() }
        }
        func testCancel() { cached!.cancel() }
        func testCancelFunction() { let cancel = cached!.cancel; cancel() }
        func testPause() { cached!.pause() }
        func testPauseFunction() { let pause = cached!.pause; pause() }
        func testResume() { cached!.resume() }
        func testResumeFunction() { let resume = cached!.resume; resume() }
        func testChild() { cached!.addChild(Progress(totalUnitCount: 1), withPendingUnitCount: 1) }
        func testIndependent() { _ = [1, 2].count }
    }
    """
    let tests = ["Cancel", "CancelFunction", "Pause", "PauseFunction", "Resume", "ResumeFunction", "Child", "Independent", "Seed"]
        .map { "UI/Cases/test" + $0 + "()" }
    let consumers = Set(tests.dropLast(2))
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies), snapshot = try #require(current.sources[key])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        var legacy = graph
        for id in legacy.functions.keys { legacy.functions[id]?.compilerReferences = nil }
        for compiled in [graph, legacy] {
            for test in consumers {
                #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: compiled, fileInputs: inputs) != nil, "\(test)")
            }
            #expect(XCTestSelectorDispatch.compilerBlocker(for: tests[7], graph: compiled, fileInputs: inputs) == nil)
        }
        let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
            sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(snapshot.sourceBlobIDs?.first)],
            structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: Set(tests.dropLast()), retainedByRuntime: &retained) == nil)
        #expect(Set(retained.keys) == consumers)
    }
}

@Test func foundationPointerCleanupRequiresRunnerLifetimeCoverage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    // Callback parameters and malloc's pointer result are inferred: no CF/CG
    // owner or explicit unsafe-pointer type is written anywhere in this runner.
    let source = """
    import XCTest
    import Foundation
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    var cached: NSPointerArray?
    final class Cases: XCTestCase {
        func testSeed() {
            let functions = NSPointerFunctions(options: .opaqueMemory)
            functions.relinquishFunction = { _, _ in observeSource() }
            cached = NSPointerArray(pointerFunctions: functions)
            cached!.addPointer(malloc(1))
        }
        func testRelease() { cached = nil }
    }
    """
    let captured = try boundaryGraph([path: source], tests: ["UI/Cases/testSeed()", "UI/Cases/testRelease()"], root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key])
        let graph = try #require(current.dependencies)
        #expect(graph.functions.values.contains { $0.name == "Cases.testRelease()" && $0.mayDestroyValue == true })
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: snapshot, path: key)?.contains("SDK cleanup") == true)
    }
}

@Test(arguments: [false, true]) func kvoHandleCleanupRequiresRunnerLifetimeCoverage(inferred: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    final class Subject: NSObject {
        @objc dynamic var value = 0
        override func removeObserver(_ observer: NSObject, forKeyPath keyPath: String) {
            observeSource()
            super.removeObserver(observer, forKeyPath: "value")
        }
    }
    let subject = Subject()
    \(inferred ? "var cached = Optional(subject.observe(\\.value) { _, _ in })" : "typealias Handle = NSKeyValueObservation; var cached: Handle?")
    var erased: Any?
    final class Cases: XCTestCase {
        func testSeed() {
            cached = subject.observe(\\.value) { _, _ in }
            erased = subject.observe(\\.value) { _, _ in }
        }
        func testRelease() { cached = nil }
        func testErasedRelease() { erased = nil }
        func testScopeExit() {
            let value = cached
            cached = nil
            withExtendedLifetime(value) {}
        }
        func testIndependent() { _ = [1, 2].count }
    }
    """
    let tests = ["Seed", "Release", "ErasedRelease", "ScopeExit", "Independent"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    let plain = SwiftSourceSnapshot.parse("import XCTest\nfinal class Cases: XCTestCase { func testIndependent() {} }", path: path, module: "UI")
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: plain, path: key) == nil)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key]), graph = try #require(current.dependencies)
        let readers = Set(graph.functions.values.filter { $0.name == "observeSource()" }.map(\.id))
        #expect(!readers.isEmpty)
        for method in ["Release", "ErasedRelease", "ScopeExit"] {
            let body = try #require(graph.functions.values.first { $0.name == "Cases.test" + method + "()" })
            #expect(graph.dependencyPath(from: [body.id], to: readers) == nil)
            if method == "Release" { #expect(body.mayDestroyValue == true) }
        }
        for (base, head) in [(snapshot, snapshot), (snapshot, plain), (plain, snapshot)] {
            var candidate = current
            candidate.sources[key] = head
            let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
                sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(head.sourceBlobIDs?.first)],
                structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
            var retained: [String: String] = [:]
            #expect(XCTestSelectorDispatch.blocker(module: "UI", current: candidate, base: [key: base], evidence: evidence,
                names: ["oldHelper"], excluded: Set(tests.dropFirst()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        }
        var legacy = snapshot
        legacy.parserVersion = 30
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: key)?.contains("SDK cleanup") == true)
    }
}

@Test func kvoCleanupReferencesAndSelectorAliasesRetainCoverage() {
    // No newly captured type or call-site field is required for saved graphs.
    for declaration in [
        "typealias Handle = NSKeyValueObservation",
        "let register = subject.observe",
        "let register = subject.`observe`",
        "class Subject: NSObject { @objc(removeObserver:forKeyPath:) func detach(_ observer: NSObject, key: String) {} }"
    ] {
        let file = SwiftSourceSnapshot.parse("import Foundation\n" + declaration, path: "Observer.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "Observer.swift")?.contains("SDK cleanup") == true)
    }
}

@Test(arguments: [false, true]) func asyncIteratorCleanupRequiresRunnerLifetimeCoverage(throwing: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    typealias Stream = \(throwing ? "AsyncThrowingStream<Int, Error>" : "AsyncStream<Int>")
    var continuation: Stream.Continuation?
    var otherContinuation: Stream.Continuation?
    var cached: Stream.Iterator?
    var erased: Any?
    final class Cases: XCTestCase {
        func testSeed() {
            var stream: Stream? = Stream { continuation = $0 }
            continuation!.onTermination = { _ in observeSource() }
            cached = stream!.makeAsyncIterator()
            let otherStream = Stream { otherContinuation = $0 }
            otherContinuation!.onTermination = { _ in observeSource() }
            erased = otherStream.makeAsyncIterator()
            stream = nil
        }
        func testRelease() { cached = nil }
        func testErasedRelease() { erased = nil }
        func testScopeExit() {
            let value = cached
            cached = nil
            withExtendedLifetime(value) {}
        }
    }
    """
    let tests = ["Seed", "Release", "ErasedRelease", "ScopeExit"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    let plain = SwiftSourceSnapshot.parse("import XCTest\nfinal class Cases: XCTestCase {}", path: path, module: "UI")
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key]), graph = try #require(current.dependencies)
        let readers = Set(graph.functions.values.filter { $0.name == "observeSource()" }.map(\.id))
        #expect(!readers.isEmpty)
        for method in ["Release", "ErasedRelease", "ScopeExit"] {
            let body = try #require(graph.functions.values.first { $0.name == "Cases.test" + method + "()" })
            #expect(graph.dependencyPath(from: [body.id], to: readers) == nil)
        }
        for (base, head) in [(snapshot, snapshot), (snapshot, plain), (plain, snapshot)] {
            var candidate = current
            candidate.sources[key] = head
            let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
                sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(head.sourceBlobIDs?.first)],
                structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
            var retained: [String: String] = [:]
            #expect(XCTestSelectorDispatch.blocker(module: "UI", current: candidate, base: [key: base], evidence: evidence,
                names: ["oldHelper"], excluded: Set(tests.dropFirst()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        }
        var legacy = snapshot
        legacy.parserVersion = 30
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: key)?.contains("SDK cleanup") == true)
    }
    let inferred = SwiftSourceSnapshot.parse("import Foundation\ncontinuation.onTermination = callback", path: path, module: "UI")
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: inferred, path: key)?.contains("SDK cleanup") == true)
}

@Test func dispatchChannelCleanupRequiresRunnerLifetimeCoverage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    // Foundation re-exports Dispatch: an unsupported-import veto cannot close
    // this lifetime. Handlers are registered outside the releasing tests.
    let source = """
    import XCTest
    import Foundation
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    typealias Channel = DispatchIO
    var cached: Channel?
    var erased: Any?
    var channels: [Channel] = []
    func makeChannel() -> Channel {
        Channel(type: .stream, fileDescriptor: dup(STDOUT_FILENO), queue: .global()) { _ in observeSource() }
    }
    final class Cases: XCTestCase {
        func testSeed() { cached = makeChannel(); erased = makeChannel(); channels = [makeChannel()] }
        func testRelease() { cached = nil }
        func testErasedRelease() { erased = nil }
        func testCollectionRelease() { channels = [] }
        func testScopeExit() {
            let value = cached
            cached = nil
            withExtendedLifetime(value) {}
        }
        func testIndependent() { _ = [1, 2].count }
    }
    """
    let tests = ["Seed", "Release", "ErasedRelease", "CollectionRelease", "ScopeExit", "Independent"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    let plain = SwiftSourceSnapshot.parse("import XCTest\nimport Foundation\nfinal class Cases: XCTestCase { func testIndependent() {} }", path: path, module: "UI")
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key]), graph = try #require(current.dependencies)
        let readers = Set(graph.functions.values.filter { $0.name == "observeSource()" }.map(\.id))
        #expect(!readers.isEmpty)
        for method in ["Release", "ErasedRelease", "CollectionRelease", "ScopeExit"] {
            let body = try #require(graph.functions.values.first { $0.name == "Cases.test" + method + "()" })
            #expect(graph.dependencyPath(from: [body.id], to: readers) == nil)
        }
        for (base, head) in [(snapshot, snapshot), (snapshot, plain), (plain, snapshot)] {
            var candidate = current
            candidate.sources[key] = head
            let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
                sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(head.sourceBlobIDs?.first)],
                structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
            var retained: [String: String] = [:]
            #expect(XCTestSelectorDispatch.blocker(module: "UI", current: candidate, base: [key: base], evidence: evidence,
                names: ["oldHelper"], excluded: Set(tests.dropFirst()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        }
        var legacy = snapshot
        legacy.parserVersion = 30
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: key)?.contains("SDK cleanup") == true)
    }
}

@Test func dispatchChannelReferencesRetainLifetimeCoverage() {
    for declaration in [
        "typealias Channel = DispatchIO",
        "typealias Channel = OS_dispatch_io",
        "let create = DispatchIO.init(type:fileDescriptor:queue:cleanupHandler:)",
        "let create = factory(cleanupHandler:)",
        "let create = factory(`cleanupHandler`:)",
        "let create = dispatch_io_create",
        "let create = dispatch_io_create_with_path",
        "let create = dispatch_io_create_with_io"
    ] {
        let file = SwiftSourceSnapshot.parse("import Foundation\n" + declaration, path: "Channel.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "Channel.swift")?.contains("SDK cleanup") == true)
    }
    // Plain Dispatch time values do not own cleanup callbacks.
    let file = SwiftSourceSnapshot.parse("import Foundation\nlet time = DispatchTime.now()", path: "Time.swift", module: "UI")
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "Time.swift") == nil)
}

@Test func foundationIOCleanupRequiresRunnerLifetimeCoverage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import Foundation
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    var pipe: Pipe?
    var writer: FileHandle?
    var erased: Any?
    final class Cases: XCTestCase {
        func testSeed() {
            pipe = Pipe()
            writer = FileHandle(fileDescriptor: dup(pipe!.fileHandleForWriting.fileDescriptor), closeOnDealloc: true)
            pipe!.fileHandleForWriting.closeFile()
            pipe!.fileHandleForReading.readabilityHandler = { handle in
                observeSource(); handle.readabilityHandler = nil
            }
            erased = writer
        }
        func testRelease() { writer = nil }
        func testErasedRelease() { erased = nil }
        func testScopeExit() { let value = writer; writer = nil; withExtendedLifetime(value) {} }
    }
    """
    let tests = ["Seed", "Release", "ErasedRelease", "ScopeExit"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    let plain = SwiftSourceSnapshot.parse("import XCTest\nimport Foundation\nfinal class Cases: XCTestCase {}", path: path, module: "UI")
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key]), graph = try #require(current.dependencies)
        let readers = Set(graph.functions.values.filter { $0.name == "observeSource()" }.map(\.id))
        #expect(!readers.isEmpty)
        for method in ["Release", "ErasedRelease", "ScopeExit"] {
            let body = try #require(graph.functions.values.first { $0.name == "Cases.test" + method + "()" })
            #expect(graph.dependencyPath(from: [body.id], to: readers) == nil)
        }
        for (base, head) in [(snapshot, snapshot), (snapshot, plain), (plain, snapshot)] {
            var candidate = current
            candidate.sources[key] = head
            let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
                sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(head.sourceBlobIDs?.first)],
                structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
            var retained: [String: String] = [:]
            #expect(XCTestSelectorDispatch.blocker(module: "UI", current: candidate, base: [key: base], evidence: evidence,
                names: ["oldHelper"], excluded: Set(tests.dropFirst()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        }
        var legacy = snapshot
        legacy.parserVersion = 30
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: key)?.contains("SDK cleanup") == true)
    }
}

@Test func foundationIOAliasesAndHandlersRetainLifetimeCoverage() {
    for declaration in [
        "typealias Handle = FileHandle", "typealias Handle = NSFileHandle", "typealias Channel = Pipe", "typealias Channel = NSPipe",
        "typealias Channel = Stream", "typealias Channel = NSStream", "typealias Channel = InputStream", "typealias Channel = NSInputStream",
        "typealias Channel = OutputStream", "typealias Channel = NSOutputStream", "let create = factory(closeOnDealloc:)",
        "reader.readabilityHandler = callback", "writer.writeabilityHandler = callback"
    ] {
        let file = SwiftSourceSnapshot.parse("import Foundation\n" + declaration, path: "IO.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "IO.swift")?.contains("SDK cleanup") == true)
    }
}

@Test func cacheEvictionRequiresRunnerLifetimeCoverage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import Foundation
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    final class EvictionObserver: NSObject, NSCacheDelegate {
        func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) { observeSource() }
    }
    typealias Cache = NSCache<NSString, NSObject>
    let observer = EvictionObserver()
    var cached: Cache?
    var erased: Any?
    var caches: [Cache] = []
    func makeCache() -> Cache {
        let cache = Cache()
        cache.delegate = observer
        cache.setObject(NSObject(), forKey: "key")
        return cache
    }
    final class Cases: XCTestCase {
        func testSeed() { cached = makeCache(); erased = makeCache(); caches = [makeCache()] }
        func testRelease() { cached = nil }
        func testErasedRelease() { erased = nil }
        func testCollectionRelease() { caches = [] }
        func testScopeExit() { let value = cached; cached = nil; withExtendedLifetime(value) {} }
        func testIndependent() {}
    }
    """
    let tests = ["Seed", "Release", "ErasedRelease", "CollectionRelease", "ScopeExit", "Independent"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    let plain = SwiftSourceSnapshot.parse("import XCTest\nimport Foundation\nfinal class Cases: XCTestCase { func testIndependent() {} }", path: path, module: "UI")
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key]), graph = try #require(current.dependencies)
        let readers = Set(graph.functions.values.filter { $0.name == "observeSource()" }.map(\.id))
        #expect(!readers.isEmpty)
        // Destruction has no explicit SDK call or captured edge to the delegate,
        // including when a cache is erased or held inside a native collection.
        for method in ["Release", "ErasedRelease", "CollectionRelease", "ScopeExit"] {
            let body = try #require(graph.functions.values.first { $0.name == "Cases.test" + method + "()" })
            #expect(graph.dependencyPath(from: [body.id], to: readers) == nil)
        }
        for (base, head) in [(snapshot, snapshot), (snapshot, plain), (plain, snapshot)] {
            var candidate = current
            candidate.sources[key] = head
            let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
                sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(head.sourceBlobIDs?.first)],
                structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
            var retained: [String: String] = [:]
            #expect(XCTestSelectorDispatch.blocker(module: "UI", current: candidate, base: [key: base], evidence: evidence,
                names: ["oldHelper"], excluded: Set(tests.dropFirst()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        }
        var legacy = snapshot
        legacy.parserVersion = 30
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: key)?.contains("SDK cleanup") == true)
    }
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: plain, path: key) == nil)
}

@Test func cacheAliasesAndDelegateHooksRetainLifetimeCoverage() {
    for declaration in [
        "typealias Cache = NSCache<NSString, NSObject>",
        "typealias Cache = Foundation.NSCache<NSString, NSObject>",
        "let create = NSCache<NSString, NSObject>.init",
        "final class Observer: NSObject, NSCacheDelegate {}",
        "final class Observer: NSObject { @objc(cache:willEvictObject:) func evicted(_ owner: AnyObject, value: AnyObject) {} }",
        "let callback = observer.cache(_:willEvictObject:)",
        "let callback = observer.cache(_:`willEvictObject`:)"
    ] {
        let file = SwiftSourceSnapshot.parse("import Foundation\n" + declaration, path: "Cache.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "Cache.swift")?.contains("SDK cleanup") == true)
    }
    let file = SwiftSourceSnapshot.parse("import Foundation\nlet cachePolicy = URLRequest.CachePolicy.useProtocolCachePolicy", path: "CachePolicy.swift", module: "UI")
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "CachePolicy.swift") == nil)
}

@Test func legacyPointerTableDestructionRequiresRunnerLifetimeCoverage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import Foundation
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    var erased: Any?
    var tables: [Any] = []
    final class Cases: XCTestCase {
        func testSeed() {
            let table = NSCreateMapTable(.init(hash: nil, isEqual: nil, retain: nil, release: { _, value in
                observeSource(); free(value)
            }, describe: nil, notAKeyMarker: nil), .init(retain: nil, release: nil, describe: nil), 1)
            NSMapInsert(table, malloc(1)!, nil)
            erased = table
            let other = NSCreateMapTableWithZone(.init(hash: nil, isEqual: nil, retain: nil, release: { _, value in
                observeSource(); free(value)
            }, describe: nil, notAKeyMarker: nil), .init(retain: nil, release: nil, describe: nil), 1, nil)
            NSMapInsert(other, malloc(1)!, nil)
            tables = [other]
        }
        func testErasedRelease() { erased = nil }
        func testCollectionRelease() { tables = [] }
        func testScopeExit() { let value = erased; erased = nil; withExtendedLifetime(value) {} }
        func testIndependent() {}
    }
    """
    let tests = ["Seed", "ErasedRelease", "CollectionRelease", "ScopeExit", "Independent"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    let plain = SwiftSourceSnapshot.parse("import XCTest\nimport Foundation\nfinal class Cases: XCTestCase { func testIndependent() {} }", path: path, module: "UI")
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key]), graph = try #require(current.dependencies)
        // Inferred C callback structs and erased storage never spell NSMapTable,
        // Unmanaged or an unsafe pointer type in this complete runner source.
        #expect(snapshot.identifierNames?.isDisjoint(with: ["NSMapTable", "Unmanaged", "UnsafeMutableRawPointer"]) == true)
        let readers = Set(graph.functions.values.filter { $0.name == "observeSource()" }.map(\.id))
        #expect(!readers.isEmpty)
        for method in ["ErasedRelease", "CollectionRelease", "ScopeExit"] {
            let body = try #require(graph.functions.values.first { $0.name == "Cases.test" + method + "()" })
            #expect(graph.dependencyPath(from: [body.id], to: readers) == nil)
        }
        for (base, head) in [(snapshot, snapshot), (snapshot, plain), (plain, snapshot)] {
            var candidate = current
            candidate.sources[key] = head
            let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
                sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(head.sourceBlobIDs?.first)],
                structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
            var retained: [String: String] = [:]
            #expect(XCTestSelectorDispatch.blocker(module: "UI", current: candidate, base: [key: base], evidence: evidence,
                names: ["oldHelper"], excluded: Set(tests.dropFirst()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        }
        var legacy = snapshot
        legacy.parserVersion = 30
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: key)?.contains("SDK cleanup") == true)
    }
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: plain, path: key) == nil)
}

@Test func legacyPointerTableReferencesRetainLifetimeCoverage() {
    for declaration in [
        "let create = NSCreateMapTable", "let create = Foundation.NSCreateMapTableWithZone",
        "let copy = NSCopyMapTableWithZone", "let create = `NSCreateMapTable`",
        "let create = NSCreateHashTable", "let create = NSCreateHashTableWithZone", "let copy = NSCopyHashTableWithZone",
        "typealias Keys = NSMapTableKeyCallBacks", "typealias Values = NSMapTableValueCallBacks",
        "typealias Callbacks = NSHashTableCallBacks"
    ] {
        let file = SwiftSourceSnapshot.parse("import Foundation\n" + declaration, path: "Table.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "Table.swift")?.contains("SDK cleanup") == true)
    }
    let file = SwiftSourceSnapshot.parse("import Foundation\nlet name = \"NSCreateMapTable\"\nlet values = [1, 2]", path: "Values.swift", module: "UI")
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "Values.swift") == nil)
}

@Test func uiHierarchyDestructionRequiresRunnerLifetimeCoverage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import UIKit
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    final class Child: UIView {
        override func willMove(toSuperview newSuperview: UIView?) {
            if newSuperview == nil { observeSource() }
            super.willMove(toSuperview: newSuperview)
        }
        override func didMoveToSuperview() {
            if superview == nil { observeSource() }
            super.didMoveToSuperview()
        }
    }
    typealias Container = UIView
    var parent: Container?
    var erased: Any?
    var owners: [Any] = []
    var child: Child?
    var otherChild: Child?
    final class Cases: XCTestCase {
        @MainActor func testSeed() {
            parent = Container()
            child = Child()
            parent!.addSubview(child!)
            erased = parent
            let other = Container()
            otherChild = Child()
            other.addSubview(otherChild!)
            owners = [other]
        }
        @MainActor func testRelease() { parent = nil }
        @MainActor func testErasedRelease() { erased = nil }
        @MainActor func testCollectionRelease() { owners = [] }
        @MainActor func testScopeExit() { let value = parent; parent = nil; withExtendedLifetime(value) {} }
        func testIndependent() {}
    }
    """
    let tests = ["Seed", "Release", "ErasedRelease", "CollectionRelease", "ScopeExit", "Independent"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root,
        compilerArguments: ["-target", "arm64-apple-ios17.0-simulator"], sdk: "iphonesimulator")
    let plain = SwiftSourceSnapshot.parse("import XCTest\nimport UIKit\nfinal class Cases: XCTestCase { func testIndependent() {} }", path: path, module: "UI")
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key]), graph = try #require(current.dependencies)
        let readers = Set(graph.functions.values.filter { $0.name == "observeSource()" }.map(\.id))
        #expect(!readers.isEmpty)
        // UIKit tears down the child relationship inside its parent destructor.
        // Neither erased/collection storage nor scope exit supplies that edge.
        for method in ["Release", "ErasedRelease", "CollectionRelease", "ScopeExit"] {
            let body = try #require(graph.functions.values.first { $0.name == "Cases.test" + method + "()" })
            #expect(graph.dependencyPath(from: [body.id], to: readers) == nil)
        }
        for (base, head) in [(snapshot, snapshot), (snapshot, plain), (plain, snapshot)] {
            var candidate = current
            candidate.sources[key] = head
            let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
                sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(head.sourceBlobIDs?.first)],
                structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
            var retained: [String: String] = [:]
            #expect(XCTestSelectorDispatch.blocker(module: "UI", current: candidate, base: [key: base], evidence: evidence,
                names: ["oldHelper"], excluded: Set(tests.dropFirst()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        }
        var legacy = snapshot
        legacy.parserVersion = 30
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: key)?.contains("SDK cleanup") == true)
    }
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: plain, path: key) == nil)
}

@Test func uiOwnerFamiliesRetainLifetimeCoverage() {
    for declaration in [
        "typealias View = UIKit.UIView", "typealias View = UILabel", "let create = UIStackView.init(arrangedSubviews:)",
        "let create = `UIView`.init", "final class Child: UIViewController {}", "typealias Responder = UIResponder",
        "let create = UIAction.init(handler:)", "typealias Layer = CALayer", "let create = CAShapeLayer.init",
        "final class Layer: CAGradientLayer {}"
    ] {
        let file = SwiftSourceSnapshot.parse("import UIKit\n" + declaration, path: "Views.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "Views.swift")?.contains("SDK cleanup") == true)
    }
    for declaration in ["let value: UInt = 0", "let value: UInt8 = 0", "let value: UInt16 = 0", "let value: UInt32 = 0",
                        "let value: UInt64 = 0", "let value: UInt128 = 0",
                        "let insets: UIEdgeInsets? = nil", "let insets: UIDirectionalEdgeInsets? = nil",
                        "let offset: UIOffset? = nil", "let transform: CATransform3D? = nil",
                        "let name = \"UIView\"", "let values = [1, 2]", "typealias Case = UI.LocalCase"] {
        let file = SwiftSourceSnapshot.parse("import UIKit\n" + declaration, path: "Values.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: file, path: "Values.swift") == nil)
    }
}

@Test func ownershipExclusionsRequireSDKCleanupFreeRunnerRevisions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import CoreGraphics
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    typealias Pattern = CGPattern
    var pattern: Pattern?
    var provider: CGDataProvider?
    var data: Data?
    var erased: [Any] = []
    final class Cases: XCTestCase {
        func testSeed() {
            var callbacks = CGPatternCallbacks(version: 0, drawPattern: { _, _ in },
                releaseInfo: { _ in observeSource() })
            pattern = Pattern(info: nil, bounds: .zero, matrix: .identity, xStep: 1, yStep: 1,
                tiling: .constantSpacing, isColored: true, callbacks: &callbacks)
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
            provider = CGDataProvider(dataInfo: nil, data: bytes, size: 1, releaseData: { _, bytes, _ in
                observeSource(); UnsafeMutableRawPointer(mutating: bytes).deallocate()
            })
            data = Data(bytesNoCopy: UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1), count: 1,
                deallocator: .custom { bytes, _ in observeSource(); bytes.deallocate() })
            erased = [pattern as Any, provider as Any, data as Any]
        }
        func testPatternRelease() { pattern = nil }
        func testProviderRelease() { provider = nil }
        func testDataRelease() { data = nil }
        func testErasedRelease() { erased.removeAll() }
        func testScopeExit() {
            let value = provider
            provider = nil
            withExtendedLifetime(value) {}
        }
        func testIndependent() { _ = CGRect.zero; _ = [1, 2].map { $0 + 1 } }
    }
    """
    let tests = ["Seed", "PatternRelease", "ProviderRelease", "DataRelease", "ErasedRelease", "ScopeExit", "Independent"]
        .map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    let plain = SwiftSourceSnapshot.parse("""
        import XCTest
        import CoreGraphics
        final class Cases: XCTestCase {
            func testIndependent() { _ = CGRect.zero; _ = [1, 2].map { $0 + 1 } }
        }
        """, path: path, module: "UI")
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: plain, path: path) == nil)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources[key])
        let graph = try #require(current.dependencies)
        // ARC-only consumers have no registration call edge. A function-call
        // guard cannot establish their independence, including through erasure.
        for method in ["PatternRelease", "ProviderRelease", "DataRelease"] {
            #expect(graph.functions.values.contains { $0.name == "Cases.test" + method + "()" && $0.mayDestroyValue == true })
        }
        for (base, head) in [(snapshot, snapshot), (snapshot, plain), (plain, snapshot)] {
            var candidate = current
            candidate.sources[key] = head
            let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
                sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(head.sourceBlobIDs?.first)],
                structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
            var retained: [String: String] = [:]
            let reason = XCTestSelectorDispatch.blocker(module: "UI", current: candidate, base: [key: base], evidence: evidence,
                names: ["oldHelper"], excluded: Set(tests.dropFirst()), retainedByRuntime: &retained)
            #expect(reason?.contains("SDK cleanup") == true, "\(reason ?? "missing blocker")")
        }
        // Earlier captures already contain a complete identifier inventory;
        // no new parser field is needed to recover this proof on replay.
        var legacy = snapshot
        legacy.parserVersion = 30
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: path)?.contains("SDK cleanup") == true)
    }
    // Foundation's no-copy cleanup also works without any CF/CG spelling.
    for body in ["let make = Data.init(bytesNoCopy:count:deallocator:)",
                 "let make = NSData.init(bytesNoCopy:length:deallocator:)"] {
        let snapshot = SwiftSourceSnapshot.parse("import Foundation\n" + body, path: path, module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: snapshot, path: path)?.contains("SDK cleanup") == true)
    }
}

@Test func ownershipExclusionsRequireDeinitializerFreeRunnerRevisions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift"
    let source = """
    import XCTest
    final class Released {
        deinit { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    }
    final class Cases: XCTestCase {
        func testRemoveLast() { var values = [Released()]; values.removeLast() }
        func testRemoveAll() { var values = [Released()]; values.removeAll() }
        func testErased() { let value: Any = Released(); withExtendedLifetime(value) {} }
        func testScalar() { var values = [1, 2]; values.removeLast() }
    }
    """
    let tests = ["RemoveLast", "RemoveAll", "Erased", "Scalar"].map { "UI/Cases/test" + $0 + "()" }
    let current = try boundaryGraph([path: source], tests: tests, root: root)
    let snapshot = try #require(current.sources["UI:" + path])
    let plain = SwiftSourceSnapshot.parse(source.replacingOccurrences(
        of: "deinit { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }", with: ""), path: path, module: "UI")
    func audit(_ base: SwiftSourceSnapshot, _ head: SwiftSourceSnapshot) -> String? {
        XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: base, path: path) ??
            XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: head, path: path)
    }
    #expect(audit(snapshot, snapshot)?.contains("project deinitializer") == true)
    #expect(audit(snapshot, plain)?.contains("project deinitializer") == true)
    #expect(audit(plain, snapshot)?.contains("project deinitializer") == true)
    #expect(audit(plain, plain) == nil)
    var legacy = plain
    legacy.dispatchMembers = nil
    #expect(audit(legacy, plain)?.contains("value-lifetime evidence") == true)
    legacy = plain; legacy.helperDeclarationsComplete = nil
    #expect(audit(plain, legacy)?.contains("value-lifetime evidence") == true)
    let archived = try GraphArchive.decode(GraphArchive.encode(current))
    #expect(audit(try #require(archived.sources["UI:" + path]), plain)?.contains("project deinitializer") == true)
    // This deliberately falls back even for the scalar test in a runner that
    // contains a destructor: mayDestroyValue does not close SDK-internal ARC.
    let graph = try #require(current.dependencies)
    #expect(graph.functions.values.contains { $0.name == "Cases.testRemoveLast()" && $0.mayDestroyValue == true })
}

@Test func formattingCallbacksRequireClosedCompilerOperands() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift"
    let source = """
    import XCTest
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    struct Output: TextOutputStreamable {
        func write<Target: TextOutputStream>(to target: inout Target) { observeSource() }
    }
    struct Description: CustomStringConvertible {
        var description: String { observeSource(); return "value" }
    }
    struct Reflection: CustomReflectable {
        var customMirror: Mirror { observeSource(); return Mirror(reflecting: 1) }
    }
    struct Style: FormatStyle {
        func format(_ value: Int) -> String { observeSource(); return "value" }
    }
    struct Strategy: ParseStrategy {
        func parse(_ value: String) throws -> Int { observeSource(); return 1 }
    }
    final class SourceString: NSString {
        override var length: Int { observeSource(); return 1 }
        override func character(at index: Int) -> unichar { observeSource(); return 65 }
    }
    final class Cases: XCTestCase {
        func testPrint() { print(Output()) }
        func testDebugPrint() { debugPrint(Output()) }
        func testUnlockedDebugPrint() { var stream = ""; Swift._debugPrint_unlocked(Description(), &stream) }
        func testStyle() { _ = 1.formatted(Style()) }
        func testStrategy() { _ = try? Int("1", strategy: Strategy()) }
        func testBridge() { let value: NSString = SourceString(); _ = value as String }
        func testDescribe() { let value: Any = Description(); _ = String(describing: value) }
        func testReflect() { let value: Any = Description(); _ = String(reflecting: value) }
        func testInterpolation() { let value: Any = Description(); _ = "value: \\(value)" }
        func testDump() { let value: Any = Reflection(); dump(value) }
        func testMirror() { let value: Any = Reflection(); _ = Mirror(reflecting: value) }
        func testConstrained() { _ = String(describing: Description()) }
        func testArrayDescription() { _ = [Description()].description }
        func testOptionalDescription() { let value: Description? = Description(); _ = value.debugDescription }
        func testScalar() {
            _ = String(describing: "value"); _ = "value: \\(1)"; _ = Int("1")
            _ = [1, 2].description; let value: Int? = 1; _ = value.debugDescription
        }
        func testIndependent() { _ = ["a": 1].keys.sorted() }
    }
    """
    let methods = ["Print", "DebugPrint", "UnlockedDebugPrint", "Style", "Strategy", "Bridge", "Describe", "Reflect", "Interpolation", "Dump", "Mirror", "Constrained", "ArrayDescription", "OptionalDescription", "Scalar", "Independent"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies)
        let snapshot = try #require(current.sources["UI:" + path])
        let extensions = XCTestSourceFileAccess.RunnerInputs.formattingExtensionTypes(in: [current.sources], runnerKeys: ["UI:" + path])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: extensions)
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        for (method, test) in zip(methods, tests) {
            let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs)
            #expect((reason == nil) == ["Scalar", "Independent"].contains(method), "\(method): \(reason ?? "")")
        }
        var legacy = graph
        for id in legacy.functions.keys { legacy.functions[id]?.receiverGenericCalls = nil }
        for method in ["UnlockedDebugPrint", "Describe", "Style", "Strategy"] {
            #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Cases/test" + method + "()", graph: legacy, fileInputs: inputs) != nil)
        }
    }
}

@Test func erasedIterationRetainsHiddenProjectWitnesses() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift"
    let source = """
    import XCTest
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    struct Values: Sequence {
        struct Iterator: IteratorProtocol {
            mutating func next() -> Int? { observeSource(); return nil }
        }
        func makeIterator() -> Iterator { Iterator() }
    }
    struct Items: RandomAccessCollection {
        var startIndex: Int { 0 }
        var endIndex: Int { 1 }
        subscript(index: Int) -> Int { observeSource(); return 1 }
    }
    final class Cases: XCTestCase {
        func testSequence() { let iterator = AnySequence(Values()).makeIterator(); _ = iterator.next() }
        func testIterator() { let iterator = AnyIterator(Values.Iterator()); _ = iterator.next() }
        func testCollection() { _ = AnyCollection(Items()).first }
        func testBidirectional() { _ = AnyBidirectionalCollection(Items()).last }
        func testRandomAccess() { let values = AnyRandomAccessCollection(Items()); _ = values[values.startIndex] }
        func testIndependent() { _ = ["a": 1].keys.sorted() }
    }
    """
    let methods = ["Sequence", "Iterator", "Collection", "Bidirectional", "RandomAccess", "Independent"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources["UI:" + path])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        let graph = try #require(current.dependencies)
        for (method, test) in zip(methods, tests) {
            let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs)
            #expect((reason == nil) == (method == "Independent"), "\(method): \(reason ?? "")")
        }
        var legacy = graph
        for id in legacy.functions.keys { legacy.functions[id]?.receiverGenericCalls = nil }
        #expect(XCTestSelectorDispatch.compilerBlocker(for: tests[0], graph: legacy, fileInputs: inputs) != nil)
    }
}

@Test func variadicFormattingRetainsProjectArgumentEncoding() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift"
    let source = """
    import XCTest
    struct Argument: CVarArg {
        var _cVarArgEncoding: [Int] {
            _ = try? String(contentsOfFile: #filePath, encoding: .utf8)
            return [1]
        }
    }
    func discard(_ arguments: [any CVarArg]) {}
    final class Cases: XCTestCase {
        func testString() { _ = String(format: "%d", Argument()) }
        func testLocale() { _ = String(format: "%d", locale: nil, Argument()) }
        func testArguments() { _ = String(format: "%d", arguments: [Argument()]) }
        func testLocalized() { _ = String.localizedStringWithFormat("%d", Argument()) }
        func testNSString() { _ = NSString(format: "%d", Argument()) }
        func testAppending() { _ = NSString(string: "").appendingFormat("%d", Argument()) }
        func testMutable() { let value = NSMutableString(); value.appendFormat("%d", Argument()) }
        func testLog() { NSLog("%d", Argument()) }
        func testVaList() { withVaList([Argument()]) { _ in } }
        func testPredicate() { _ = NSPredicate(format: "label == %d", Argument()) }
        func testMixedPredicate() {
            _ = NSPredicate(format: "label == nil")
            _ = NSPredicate(format: "label == %d", Argument())
        }
        func testIndependent() { _ = ["a": 1].keys.sorted(); discard([Argument()]) }
    }
    """
    let methods = ["String", "Locale", "Arguments", "Localized", "NSString", "Appending", "Mutable", "Log", "VaList", "Predicate", "MixedPredicate", "Independent"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let snapshot = try #require(current.sources["UI:" + path])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        let graph = try #require(current.dependencies)
        for (method, test) in zip(methods, tests) {
            let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs)
            #expect((reason == nil) == (method == "Independent"), "\(method): \(reason ?? "")")
        }
        var legacy = graph
        for id in legacy.functions.keys { legacy.functions[id]?.receiverGenericCalls = nil }
        #expect(XCTestSelectorDispatch.compilerBlocker(for: tests[0], graph: legacy, fileInputs: inputs) != nil)
    }
}

@Test func coreFoundationValuesRetainTollFreeSubclassAccessors() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    final class SourceString: NSString {
        override var length: Int { _ = try? String(contentsOfFile: #filePath, encoding: .utf8); return 1 }
        override func character(at index: Int) -> unichar {
            _ = try? String(contentsOfFile: #filePath, encoding: .utf8); return 65
        }
    }
    final class SourceData: NSData {
        override var length: Int { _ = try? String(contentsOfFile: #filePath, encoding: .utf8); return 0 }
    }
    final class SourceStream: InputStream {
        override func open() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
        override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
            _ = try? String(contentsOfFile: #filePath, encoding: .utf8); return 0
        }
    }
    final class Cases: XCTestCase {
        func testString() { _ = CFStringGetLength(unsafeBitCast(SourceString(), to: CFString.self)) }
        func testCharacters() { _ = CFStringGetCharacterAtIndex(unsafeBitCast(SourceString(), to: CFString.self), 0) }
        func testData() { _ = CFDataGetLength(unsafeBitCast(SourceData(), to: CFData.self)) }
        func testStream() {
            let value = unsafeBitCast(SourceStream(data: Data([1])), to: CFReadStream.self)
            _ = CFReadStreamOpen(value)
            var byte: UInt8 = 0
            _ = CFReadStreamRead(value, &byte, 1)
        }
        func testIndependent() { _ = CFAbsoluteTimeGetCurrent(); _ = ["a": 1].keys.sorted() }
    }
    """
    let methods = ["String", "Characters", "Data", "Stream", "Independent"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph(["Cases.swift": source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies)
        for (method, test) in zip(methods, tests) {
            let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph)
            #expect((reason == nil) == (method == "Independent"), "\(method): \(reason ?? "")")
        }
    }
}

@Test func foundationValueAndErrorBridgesRetainPrimitiveCallbacks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    import CoreGraphics
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    final class SourceString: NSString {
        override var length: Int { observeSource(); return 1 }
        override func character(at index: Int) -> unichar { observeSource(); return 65 }
    }
    final class SourceData: NSData {
        private let storage: UnsafeMutablePointer<UInt8>
        override init() { storage = .allocate(capacity: 1); storage.initialize(to: 0); super.init() }
        required init?(coder: NSCoder) { fatalError() }
        override var length: Int { observeSource(); return 1 }
        override var bytes: UnsafeRawPointer { observeSource(); return UnsafeRawPointer(storage) }
    }
    struct SourceError: CustomNSError {
        static var errorDomain: String { observeSource(); return "review" }
        var errorCode: Int { observeSource(); return 1 }
        var errorUserInfo: [String: Any] { observeSource(); return [:] }
    }
    struct SourceLocalizedError: LocalizedError {
        var errorDescription: String? { observeSource(); return "review" }
    }
    struct SourceBridgedError: _ObjectiveCBridgeableError {
        init?(_bridgedNSError error: NSError) { observeSource() }
    }
    func bridge(_ error: NSError) {
        let result = UnsafeMutablePointer<SourceBridgedError>.allocate(capacity: 1)
        _ = Foundation._bridgeNSErrorToError(error, out: result)
    }
    func discard(_ error: any Error) {}
    final class Cases: XCTestCase {
        func testStringEquality() { let value: NSString = SourceString(); _ = value.isEqual(to: "A") }
        func testStringComparison() { let value: NSString = SourceString(); _ = value.compare("A") }
        func testDataEquality() { let value: NSData = SourceData(); _ = value.isEqual(to: Data([0])) }
        func testDataProvider() { _ = CGDataProvider(data: unsafeBitCast(SourceData(), to: CFData.self)) }
        func testErrorBridge() { let error: any Error = SourceError(); _ = error as NSError }
        func testRuntimeErrorBridge() { _ = Swift._bridgeErrorToNSError(SourceError()) }
        func testLocalizedErrorBridge() { let error: any Error = SourceLocalizedError(); _ = error as NSError }
        func testGenericErrorBridge() { bridge(NSError(domain: "review", code: 1)) }
        func testErasedErrorBridge() { let error: any Error = SourceError(); _ = error as AnyObject }
        func testErasedAnyBridge() { let error: Any = SourceError(); _ = error as AnyObject }
        func testArrayBridge() { let errors = [SourceError()]; _ = errors as NSArray }
        func testDictionaryBridge() { let errors = ["error": SourceError()]; _ = errors as NSDictionary }
        func testLiteralArrayBridge() { _ = [SourceError()] as NSArray }
        func testLiteralDictionaryBridge() { _ = ["error": SourceError()] as NSDictionary }
        func testNoncopyingArrayBridge() { _ = NSArray(array: [SourceError()]) }
        func testNoncopyingMutableArrayBridge() { _ = NSMutableArray(array: [SourceError()]) }
        func testPredicateBridge() { _ = XCTNSPredicateExpectation(predicate: NSPredicate(value: true), object: SourceError()) }
        func testIndependent() {
            discard(SourceError()); _ = "A".lowercased(); _ = ["a": 1].keys.sorted()
            _ = 1 as AnyObject; _ = ["a": 1] as AnyObject
            let array = [1]; _ = array as NSArray
            let dictionary = ["a": 1]; _ = dictionary as NSDictionary
        }
    }
    """
    let methods = ["StringEquality", "StringComparison", "DataEquality", "DataProvider", "ErrorBridge", "RuntimeErrorBridge", "LocalizedErrorBridge", "GenericErrorBridge", "ErasedErrorBridge", "ErasedAnyBridge", "ArrayBridge", "DictionaryBridge", "LiteralArrayBridge", "LiteralDictionaryBridge", "NoncopyingArrayBridge", "NoncopyingMutableArrayBridge", "PredicateBridge", "Independent"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph(["Cases.swift": source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies)
        let snapshot = try #require(current.sources["UI:Cases.swift"])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: ["Cases.swift"], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: "Cases.swift") == nil)
        let bridge = try #require(graph.functions.values.first { $0.name == "bridge(_:)" })
        #expect(XCTestFoundationCallbacks.mayInvokeCallback(bridge, verifiedCodingSites: []))
        for (method, test) in zip(methods, tests) {
            let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs)
            if method == "Independent" { #expect(reason == nil) }
            else if method == "PredicateBridge" { #expect(reason != nil) }
            else if ["GenericErrorBridge", "ErasedErrorBridge", "ErasedAnyBridge", "ArrayBridge", "DictionaryBridge"].contains(method) {
                #expect(reason?.contains("unverified protocol witness") == true, "\(method): \(reason ?? "")")
            }
            else { #expect(reason?.contains("Foundation callback") == true, "\(method): \(reason ?? "")") }
        }
        var legacy = graph
        for id in legacy.functions.keys { legacy.functions[id]?.compilerReferences = nil }
        for test in tests.dropLast() {
            #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: legacy, fileInputs: inputs) != nil)
        }
        let blob = try #require(snapshot.sourceBlobIDs?.first)
        let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: ["Cases.swift"],
            sourcePaths: ["Cases.swift"], regularSourcePaths: ["Cases.swift"], sourceBlobIDs: ["Cases.swift": blob],
            structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: Set(tests), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        // The data provider is also an opaque ARC owner, so the whole runner
        // needs fallback even though the per-call bridge controls above close.
        #expect(retained.isEmpty)
    }
}

@Test func cachedFoundationDataConsumersRetainPrimitiveCallbacks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    import CoreGraphics
    final class SourceData: NSData {
        private let storage: UnsafeMutablePointer<UInt8>
        override init() { storage = .allocate(capacity: 1); storage.initialize(to: 0); super.init() }
        required init?(coder: NSCoder) { fatalError() }
        override var length: Int { _ = try? String(contentsOfFile: #filePath, encoding: .utf8); return 1 }
        override var bytes: UnsafeRawPointer { UnsafeRawPointer(storage) }
    }
    var cachedData: NSData?
    final class Cases: XCTestCase {
        func testSeed() { cachedData = SourceData() }
        func testReference() { if let data = cachedData { _ = Data(referencing: data) } }
        func testReferenceFunction() {
            let reference = Data.init(referencing:)
            if let data = cachedData { _ = reference(data) }
        }
        func testColorSpace() {
            if let data = cachedData { _ = CGColorSpace(iccData: unsafeBitCast(data, to: CFData.self)) }
        }
        func testColorSpaceFunction() {
            let create = CGColorSpace.init(iccData:)
            if let data = cachedData { _ = create(unsafeBitCast(data, to: CFData.self)) }
        }
        func testIndependent() { _ = Data([UInt8(1), 2]); _ = CGAffineTransform.identity; _ = [1, 2].count }
    }
    """
    let path = "Cases.swift", key = "UI:" + path
    let tests = ["Reference", "ReferenceFunction", "ColorSpace", "ColorSpaceFunction", "Independent", "Seed"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    // Constructors in the seed test must not hide missing callbacks in the
    // observers: only the cached instance is reachable from these four roots.
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies)
        let snapshot = try #require(current.sources[key])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        var legacy = graph
        for id in legacy.functions.keys { legacy.functions[id]?.compilerReferences = nil }
        for compiled in [graph, legacy] {
            for test in tests.prefix(4) {
                let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: compiled, fileInputs: inputs)
                #expect(reason?.contains("Foundation callback") == true, "\(test): \(reason ?? "")")
            }
            #expect(XCTestSelectorDispatch.compilerBlocker(for: tests[4], graph: compiled, fileInputs: inputs) == nil)
        }
        let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
            sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(snapshot.sourceBlobIDs?.first)],
            structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: Set(tests.dropLast()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        // The CFData/CGColorSpace ownership boundary is not a typed lifetime
        // proof, including for the independent test in this same runner.
        #expect(retained.isEmpty)
    }
    for symbol in ["$s10Foundation4DataV11referencingACSo6NSDataCh_tcfC",
                   "$sSo15CGColorSpaceRefa7iccDataABSgyXl_tcfCTo", "CGColorSpaceCreateWithICCData"] {
        var node = FunctionNode(id: "call", module: "UI", name: "call")
        node.dependencies = [symbol]
        for references: Set<String>? in [[symbol], nil] {
            node.compilerReferences = references
            #expect(XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: []), "\(symbol)")
        }
    }
}

@Test func cachedNotificationAndFontConsumersRetainCallbacks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    import CoreGraphics
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    final class SourceString: NSString {
        override var length: Int { observeSource(); return 5 }
        override func character(at index: Int) -> unichar { observeSource(); return Array("Arial".utf16)[index] }
    }
    let reviewName = Notification.Name("ReviewCallback")
    var observer: NSObjectProtocol?
    var cachedText: NSString?
    var cachedCFName: CFNotificationName?
    final class Cases: XCTestCase {
        func testSeed() {
            cachedText = SourceString()
            cachedCFName = CFNotificationName(rawValue: reviewName.rawValue as CFString)
            observer = NotificationCenter.default.addObserver(forName: reviewName, object: nil, queue: nil) { _ in observeSource() }
            CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), nil, { _, _, _, _, _ in observeSource() },
                cachedCFName!.rawValue, nil, .deliverImmediately)
        }
        func testPost() { NotificationCenter.default.post(name: reviewName, object: nil) }
        func testNotification() { NotificationCenter.default.post(Notification(name: reviewName)) }
        func testPostFunction() { let post = NotificationCenter.default.post(name:object:); post(reviewName, nil) }
        func testQueue() { NotificationQueue.default.enqueue(Notification(name: reviewName), postingStyle: .now) }
        func testCFPost() {
            if let name = cachedCFName {
                CFNotificationCenterPostNotification(CFNotificationCenterGetLocalCenter(), name, nil, nil, true)
            }
        }
        func testDistributedPost() {
            DistributedNotificationCenter.default().postNotificationName(reviewName, object: nil, userInfo: nil, deliverImmediately: true)
        }
        func testFont() { if let text = cachedText { _ = CGFont(unsafeBitCast(text, to: CFString.self)) } }
        func testFontFunction() {
            let create: (CFString) -> CGFont? = CGFont.init
            if let text = cachedText { _ = create(unsafeBitCast(text, to: CFString.self)) }
        }
        func testIndependent() { _ = NotificationCenter.default; _ = CGAffineTransform.identity; _ = [1, 2].count }
    }
    """
    let path = "Cases.swift", key = "UI:" + path
    let methods = ["Post", "Notification", "PostFunction", "Queue", "CFPost", "DistributedPost", "Font", "FontFunction", "Independent", "Seed"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let consumers = Set(tests.dropLast(2))
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    // Registration and construction happen only in the seed root. The
    // consumers must retain coverage through their own SDK calls.
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies)
        let snapshot = try #require(current.sources[key])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        var legacy = graph
        for id in legacy.functions.keys { legacy.functions[id]?.compilerReferences = nil }
        for compiled in [graph, legacy] {
            for test in consumers {
                let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: compiled, fileInputs: inputs)
                #expect(reason != nil, "\(test)")
            }
            #expect(XCTestSelectorDispatch.compilerBlocker(for: tests[8], graph: compiled, fileInputs: inputs) == nil)
        }
        let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
            sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(snapshot.sourceBlobIDs?.first)],
            structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: Set(tests.dropLast()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        // CF callbacks and CG owners also have opaque lifetime behavior;
        // without a typed lifetime proof every ownership exclusion falls back.
        #expect(retained.isEmpty)
    }
    for symbol in ["$sSo9CGFontRefayABSgSo08CFStringB0acfCTo", "CGFontCreateWithFontName",
                   "CFNotificationCenterPostNotification", "CFNotificationCenterPostNotificationWithOptions"] {
        var node = FunctionNode(id: "call", module: "UI", name: "call")
        node.dependencies = [symbol]
        for references: Set<String>? in [[symbol], nil] {
            node.compilerReferences = references
            #expect(XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: []), "\(symbol)")
        }
    }
}

@Test func cachedRunLoopAndGraphicsConsumersRetainCallbacks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    import CoreGraphics
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    var cachedTimer: Timer?
    var cachedContextTimer: Timer?
    var cachedContext: CGContext?
    func drawPattern(_ info: UnsafeMutableRawPointer?, _ context: CGContext) { observeSource() }
    final class Cases: XCTestCase {
        func testSeed() {
            cachedTimer = Timer(timeInterval: 1, repeats: false) { _ in observeSource() }
            RunLoop.current.add(cachedTimer!, forMode: .default)
            var timerContext = CFRunLoopTimerContext(version: 0, info: UnsafeMutableRawPointer(bitPattern: 1), retain: nil,
                release: { _ in observeSource() }, copyDescription: nil)
            let timer = CFRunLoopTimerCreate(nil, CFAbsoluteTimeGetCurrent() + 100, 0, 0, 0, { _, _ in }, &timerContext)!
            cachedContextTimer = unsafeBitCast(timer, to: Timer.self)
            var callbacks = CGPatternCallbacks(version: 0, drawPattern: drawPattern, releaseInfo: nil)
            let pattern = CGPattern(info: nil, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), matrix: .identity,
                xStep: 1, yStep: 1, tiling: .constantSpacing, isColored: true, callbacks: &callbacks)!
            cachedContext = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            cachedContext!.setFillColorSpace(CGColorSpace(patternBaseSpace: nil)!)
            var alpha: CGFloat = 1
            cachedContext!.setFillPattern(pattern, colorComponents: &alpha)
        }
        func testRunMode() { _ = RunLoop.current.run(mode: .default, before: Date()) }
        func testRunUntil() { RunLoop.current.run(until: Date()) }
        func testAcceptInput() { RunLoop.current.acceptInput(forMode: .default, before: Date()) }
        func testTimer() { cachedTimer?.fire() }
        func testTimerFunction() { if let timer = cachedTimer { let fire = timer.fire; fire() } }
        func testTimerInvalidate() { cachedContextTimer?.invalidate() }
        func testCFRun() { _ = CFRunLoopRunInMode(.defaultMode, 0, true) }
        func testCFRunFunction() { let execute = CFRunLoopRunInMode; _ = execute(.defaultMode, 0, true) }
        func testDraw() { cachedContext?.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
        func testDrawFunction() {
            if let context = cachedContext { let fill: (CGRect) -> Void = context.fill; fill(.zero) }
        }
        func testIndependent() { _ = RunLoop.current; _ = CGAffineTransform.identity; _ = [1, 2].count }
    }
    """
    let path = "Cases.swift", key = "UI:" + path
    let methods = ["RunMode", "RunUntil", "AcceptInput", "Timer", "TimerFunction", "TimerInvalidate", "CFRun", "CFRunFunction",
                   "Draw", "DrawFunction", "Independent", "Seed"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let consumers = Set(tests.dropLast(2))
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    // Only the seed root can reach registration. Consumers must account for
    // callbacks stored inside the SDK objects, including imported C thunks.
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies)
        let snapshot = try #require(current.sources[key])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        var legacy = graph
        for id in legacy.functions.keys { legacy.functions[id]?.compilerReferences = nil }
        for compiled in [graph, legacy] {
            for test in consumers {
                #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: compiled, fileInputs: inputs) != nil, "\(test)")
            }
            #expect(XCTestSelectorDispatch.compilerBlocker(for: tests[10], graph: compiled, fileInputs: inputs) == nil)
        }
        let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
            sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(snapshot.sourceBlobIDs?.first)],
            structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: Set(tests.dropLast()), retainedByRuntime: &retained)?.contains("SDK cleanup") == true)
        // The runner also stores an opaque timer context with a release hook;
        // without a typed lifetime proof every ownership exclusion falls back.
        #expect(retained.isEmpty)
    }
    for symbol in ["CFRunLoopRun", "CFRunLoopRunInMode", "CGContextFillRect",
                   "$sSo12CGContextRefa4fillyySo6CGRectVFTo"] {
        var node = FunctionNode(id: "call", module: "UI", name: "call")
        node.dependencies = [symbol]
        for references: Set<String>? in [[symbol], nil] {
            node.compilerReferences = references
            #expect(XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: []), "\(symbol)")
        }
    }
}

@Test func hashConsumersRequireClosedCompilerOperands() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift"
    let source = """
    import XCTest
    struct Key: Hashable {
        let value: Int
        func hash(into hasher: inout Hasher) {
            _ = try? String(contentsOfFile: #filePath, encoding: .utf8)
            hasher.combine(value)
        }
    }
    final class Cases: XCTestCase {
        func testHasher() { var hasher = Hasher(); hasher.combine(Key(value: 1)); _ = hasher.finalize() }
        func testErased() { let value = AnyHashable(Key(value: 1)); _ = value.hashValue }
        func testScalar() { var hasher = Hasher(); hasher.combine([1, 2]); _ = hasher.finalize() }
    }
    """
    let tests = ["Hasher", "Erased", "Scalar"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies)
        let snapshot = try #require(current.sources["UI:" + path])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        for (index, test) in tests.enumerated() {
            let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs)
            #expect((reason == nil) == (index == 2), "\(test): \(reason ?? "")")
        }
    }
}

@Test func cacheAndCoreFoundationCollectionsRetainTheirCallbackCallers() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    final class Key: NSObject {
        override var hash: Int { _ = try? String(contentsOfFile: #filePath, encoding: .utf8); return 1 }
        override func isEqual(_ other: Any?) -> Bool { other is Key }
    }
    final class Cases: XCTestCase {
        func testCache() { let cache = NSCache<Key, NSString>(); cache.setObject("value", forKey: Key()); _ = cache.object(forKey: Key()) }
        func testSet() {
            var callbacks = kCFTypeSetCallBacks
            let set = CFSetCreateMutable(nil, 0, &callbacks)!
            let key = Key(); CFSetAddValue(set, Unmanaged.passUnretained(key).toOpaque())
            _ = CFSetContainsValue(set, Unmanaged.passUnretained(key).toOpaque())
        }
        func testDictionary() {
            var keys = kCFTypeDictionaryKeyCallBacks, values = kCFTypeDictionaryValueCallBacks
            let dictionary = CFDictionaryCreateMutable(nil, 0, &keys, &values)!
            let key = Key(), value = Key()
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(value).toOpaque())
        }
        func testArray() {
            var callbacks = kCFTypeArrayCallBacks
            let array = CFArrayCreateMutable(nil, 0, &callbacks)!
            let key = Key(); CFArrayAppendValue(array, Unmanaged.passUnretained(key).toOpaque())
        }
        func testBag() {
            var callbacks = kCFTypeBagCallBacks
            let bag = CFBagCreateMutable(nil, 0, &callbacks)!
            let key = Key(); CFBagAddValue(bag, Unmanaged.passUnretained(key).toOpaque())
        }
        func testHash() { _ = CFHash(Key()) }
        func testEquality() { _ = CFEqual(Key(), Key()) }
        func testDescription() { _ = CFCopyDescription(Key()) }
        func testIndependent() { _ = NSArray().count; _ = ["a": 1].keys.sorted() }
    }
    """
    let methods = ["Cache", "Set", "Dictionary", "Array", "Bag", "Hash", "Equality", "Description", "Independent"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph(["Cases.swift": source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies)
        for (method, test) in zip(methods, tests) {
            let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph)
            #expect((reason == nil) == (method == "Independent"), "\(method): \(reason ?? "")")
        }
    }
    for name in ["CFArrayAppendValue", "CFBagAddValue", "CFBinaryHeapAddValue", "CFDictionaryGetValue", "CFSetContainsValue", "CFTreeRemove",
                 "CFHash", "CFEqual", "CFCopyDescription", "CFShow"] {
        for symbol in [name, "$sSo" + String(name.utf8.count) + name + "yFTo"] {
            var node = FunctionNode(id: "call", module: "UI", name: "call")
            node.compilerReferences = [symbol]
            #expect(XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: []), "\(symbol)")
            node.compilerReferences = nil; node.dependencies = [symbol]
            #expect(XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: []), "\(symbol)")
        }
    }
    var value = FunctionNode(id: "value", module: "UI", name: "value")
    let clock = "CFAbsoluteTimeGetCurrent"
    value.compilerReferences = [clock, "$sSo" + String(clock.utf8.count) + clock + "yFTo"]
    #expect(!XCTestFoundationCallbacks.mayInvokeCallback(value, verifiedCodingSites: []))
}

@Test func predicateExpectationKeepsOnlyCallersThatCanEnterAnObjectGetter() throws {
    let source = """
    import XCTest
    final class Cases: XCTestCase {
        func testConstructor() {
            _ = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "current"), object: self)
        }
        func testFactory() {
            let p = NSPredicate(format: "label == nil")
            _ = expectation(for: p, evaluatedWith: self)
        }
        func testValue() {
            _ = XCTNSPredicateExpectation(predicate: NSPredicate(value: true), object: self)
        }
        func testBlock() {
            _ = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in true }, object: self)
        }
        func testNil() {
            _ = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == nil"), object: nil)
        }
        func testStore() {
            let p = NSPredicate(format: "label == nil")
            Record().record(predicate: p, object: self)
            discard(predicate: p, object: self)
        }
        func testIndependent() {}
    }
    """
    let path = "Cases.swift"
    func parse(_ text: String) -> SwiftSourceSnapshot {
        SwiftSourceSnapshot.parse(text, path: path, module: "UI")
    }
    let head = parse(source)
    let library = parse("struct Record { func record(predicate: NSPredicate, object: Any) {} }; func discard(predicate: NSPredicate, object: Any) {}")
    let files = ["UI:Cases.swift": head, "UI:Record.swift": library]
    let free = try #require(head.ownershipPredicateAudit?.namedFormats.first { $0.name == "discard" })
    #expect(free.isOrdinaryFunction(module: "UI", in: files, runnerKeys: Set(files.keys)))
    let method = XCTestPredicateDispatch.ValueMethod(receiver: "Record", signature: "record(predicate:object:)")
    #expect(head.ownershipPredicateAudit?.requiredMethods.contains(method) == true)
    #expect(XCTestPredicateDispatch.verifies(method, module: "UI", in: files, runnerKeys: Set(files.keys)))
    let current = parse(source.replacingOccurrences(of: #"NSPredicate(format: "label == nil")"#, with: "NSPredicate(value: true)"))
    func readers(_ snapshot: SwiftSourceSnapshot, base: SwiftSourceSnapshot) throws -> Set<String> {
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"])
        try #require(inputs.record(base: base, head: snapshot, path: path) == nil)
        return Set(snapshot.units.compactMap { unit in
            guard let name = unit.helperCallableName else { return nil }
            let function = FunctionNode(id: name, module: "UI", name: name, regions: [unit.region])
            return inputs.observesSource(function) ? name : nil
        })
    }
    #expect(try readers(head, base: head) == ["testConstructor", "testFactory"])
    #expect(try readers(current, base: current) == ["testConstructor"])
    #expect(try readers(current, base: parse("\n" + source)) == ["testConstructor", "testFactory"])
}

@Test func macOSProcessLaunchesRemainInOwnershipFallback() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import AppKit
    import XCTest
    final class Cases: XCTestCase {
        func testProcess() {
            let worker = Process()
            worker.launchPath = "/usr/bin/grep"
            worker.arguments = ["-Fq", "needle", ProcessInfo.processInfo.environment["REVIEWED_INPUT"]!]
            worker.launch()
            worker.waitUntilExit()
            XCTAssertEqual(worker.terminationStatus, 0)
        }
        func testFactory() { _ = Process.launchedProcess(launchPath: "/usr/bin/true", arguments: []) }
        func testRun() throws {
            let worker = Process()
            worker.launchPath = "/usr/bin/true"
            try worker.run()
        }
        func testWorkspace() { _ = NSWorkspace.shared.openFile("fixture") }
        func testIndependent() { _ = Process().isRunning }
    }
    """
    let names = ["testProcess", "testFactory", "testRun", "testWorkspace", "testIndependent"]
    let tests = names.map { "UI/Cases/" + $0 + "()" }
    let current = try boundaryGraph(["Cases.swift": source], tests: tests, root: root)
    let graph = try #require(current.dependencies)
    for test in tests.dropLast() {
        #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph)?.contains("unverified runtime file inputs") == true, "\(test)")
    }
    #expect(XCTestSelectorDispatch.compilerBlocker(for: tests.last!, graph: graph) == nil)
}

@Test func kvcWritesAndObservationRetainOnlyTheirCallers() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = #"""
    import XCTest
    final class Model: NSObject { @objc dynamic var status = "" }
    struct Local { func setValue(_ value: String, forKey key: String) {} }
    final class Cases: XCTestCase {
        func testWrite() { Model().setValue("new", forKey: "status") }
        func testValidate() throws { var value: AnyObject?; try Model().validateValue(&value, forKey: "status") }
        func testValidatePath() throws { var value: AnyObject?; try Model().validateValue(&value, forKeyPath: "status") }
        func testDictionary() { Model().setValuesForKeys(["status": "new"]) }
        func testChange() { Model().didChangeValue(forKey: "status") }
        func testObserver() { Model().addObserver(self, forKeyPath: "status", options: [.initial], context: nil) }
        func testObservation() { _ = Model().observe(\.status, options: [.initial]) { _, _ in } }
        func testExpectation() { _ = XCTKVOExpectation(keyPath: "status", object: Model(), expectedValue: "", options: [.initial, .new]) }
        func testExpected() { _ = XCTKVOExpectation(keyPath: "status", object: Model(), expectedValue: "") }
        func testAnyChange() { _ = XCTKVOExpectation(keyPath: "status", object: Model()) }
        func testFactory() { _ = keyValueObservingExpectation(for: Model(), keyPath: "status", expectedValue: "") }
        func testHandler() { _ = keyValueObservingExpectation(for: Model(), keyPath: "status", handler: nil) }
        func testKeyPath() { _ = XCTKeyPathExpectation(keyPath: \Model.status, observedObject: Model(), expectedValue: "") }
        func testKeyPathFactory() { _ = expectation(that: \Model.status, on: Model(), willEqual: "") }
        func testIndependent() { Local().setValue("", forKey: "status"); _ = expectation(description: "ordinary") }
    }
    """#
    let tests = ["Write", "Validate", "ValidatePath", "Dictionary", "Change", "Observer", "Observation", "Expectation", "Expected", "AnyChange",
                 "Factory", "Handler", "KeyPath", "KeyPathFactory", "Independent"].map { "UI/Cases/test" + $0 + "()" }
    let current = try boundaryGraph(["Cases.swift": source], tests: tests, root: root)
    let graph = try #require(current.dependencies)
    for test in tests.dropLast() {
        #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph)?.contains("key-value coding") == true, "\(test)")
    }
    #expect(XCTestSelectorDispatch.compilerBlocker(for: tests.last!, graph: graph) == nil)
}

@Test func foundationCallbackDispatchAuthenticatesEachStockCodingSite() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    final class Model: NSObject, NSCopying, NSMutableCopying {
        func copy(with zone: NSZone?) -> Any { self }
        func mutableCopy(with zone: NSZone?) -> Any { self }
    }
    final class Work: Operation, @unchecked Sendable { override func main() {} }
    struct Record: Codable { let value: Int }
    struct ReceiptError: LocalizedError { var errorDescription: String? { "receipt" } }
    final class Cases: XCTestCase {
        func testCopy() { _ = Model().copy() }
        func testMutableCopy() { _ = Model().mutableCopy() }
        func testCopyKey() { _ = NSDictionary(object: "x", forKey: Model()) }
        func testCopyItems() { _ = NSArray(array: [Model()], copyItems: true) }
        func testSetHash() { let set = NSMutableSet(); set.add(Model()); _ = set.contains(Model()) }
        func testSetInit() { _ = NSSet(array: [Model()]) }
        func testHashTable() { let table = NSHashTable<Model>.weakObjects(); table.add(Model()); _ = table.contains(Model()) }
        func testMapTable() { let table = NSMapTable<Model, NSString>.strongToStrongObjects(); table.setObject("value", forKey: Model()); _ = table.object(forKey: Model()) }
        func testArrayEquality() { _ = NSArray(array: [Model()]).contains(Model()) }
        func testArrayValue() { _ = NSArray(array: [1, 2]).count; _ = NSMutableArray(array: [Model()]).count }
        func testLocalizedError() { let error: Error = ReceiptError(); _ = error.localizedDescription }
        func testQueue() { OperationQueue().addOperation(Work()) }
        func testBatch() { OperationQueue().addOperations([Work()], waitUntilFinished: true) }
        func testArchive() throws { _ = try NSKeyedArchiver.archivedData(withRootObject: Model(), requiringSecureCoding: true) }
        func testUnarchive() throws { _ = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSString.self, from: Data()) }
        func testKeyedModel() throws {
            try NSKeyedArchiver(requiringSecureCoding: true).encodeEncodable(Record(value: 3), forKey: "record")
        }
        func testMixed() throws { _ = try JSONDecoder().decode(Int.self, from: Data()); _ = try JSONDecoder().decode(Record.self, from: Data()) }
        func testEncode() throws { _ = try JSONEncoder().encode(Record(value: 3)) }
        func testConfigured() throws {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .custom { $0.last! }
            _ = try decoder.decode(Int.self, from: Data())
        }
        func testStock() throws {
            _ = try JSONDecoder().decode(Int.self, from: Data())
            _ = try Foundation.PropertyListDecoder().decode(Swift.Int.self, from: Data())
            _ = try PropertyListEncoder().encode("text")
            let value: Int = 3
            _ = try JSONEncoder().encode(value)
        }
        func testIndependent() {
            _ = OperationQueue().operationCount; _ = NSMutableSet().count; _ = NSArray().count
            _ = NSHashTable<Model>.weakObjects().count; _ = NSMapTable<Model, NSString>.strongToStrongObjects().count
        }
    }
    """
    let path = "Cases.swift", id = "UI:" + path
    let methods = ["Copy", "MutableCopy", "CopyKey", "CopyItems", "SetHash", "SetInit", "HashTable", "MapTable", "ArrayEquality", "ArrayValue", "LocalizedError", "Queue", "Batch", "Archive", "Unarchive", "KeyedModel", "Mixed", "Encode", "Configured", "Stock", "Independent"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let current = try boundaryGraph([path: source], tests: tests, root: root)
    let graph = try #require(current.dependencies)
    let sites = XCTestFoundationCallbacks.verifiedSites(base: current.sources, head: current.sources, keys: [id], imports: graph.compilerImplicitImports)
    for (method, test) in zip(methods, tests) {
        let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, codingSites: sites)
        if ["Stock", "Independent"].contains(method) { #expect(reason == nil, "\(method): \(reason ?? "")") }
        else { #expect(reason?.contains("Foundation callback") == true, "\(method): \(reason ?? "")") }
    }
    let stock = "UI/Cases/testStock()"
    #expect(XCTestSelectorDispatch.compilerBlocker(for: stock, graph: graph) != nil)
    var archived = graph
    for id in archived.functions.keys where archived.functions[id]?.dynamicDeclarations.contains("JSONDecoder.decode") == true {
        archived.functions[id]?.dynamicCallSites = []
    }
    #expect(XCTestSelectorDispatch.compilerBlocker(for: stock, graph: archived, codingSites: sites) != nil)
    var old = try #require(current.sources[id])
    old.ownershipDeclaredNames?.insert("Int")
    let shadowed = XCTestFoundationCallbacks.verifiedSites(base: [id: old], head: current.sources, keys: [id], imports: graph.compilerImplicitImports)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: stock, graph: graph, codingSites: shadowed) != nil)
    func historical(_ text: String) -> Set<String> {
        var old = current.sources[id]!
        old.ownershipCodingSites = SwiftSourceSnapshot.parse(text, path: path, module: "UI").ownershipCodingSites
        return XCTestFoundationCallbacks.verifiedSites(base: [id: old], head: current.sources, keys: [id], imports: graph.compilerImplicitImports)["UI"] ?? []
    }
    let moved = historical(source.replacingOccurrences(of: "final class Cases", with: "func removedHelper() {}\nfinal class Cases"))
    #expect(XCTestSelectorDispatch.compilerBlocker(for: stock, graph: graph, codingSites: ["UI": moved]) == nil)
    let changed = historical(source.replacingOccurrences(of: "let value: Int = 3", with: "let value: Int = 4"))
    #expect(XCTestSelectorDispatch.compilerBlocker(for: stock, graph: graph, codingSites: ["UI": changed]) != nil)
    let renamed = historical(source.replacingOccurrences(of: "final class Cases", with: "final class OtherCases"))
    #expect(XCTestSelectorDispatch.compilerBlocker(for: stock, graph: graph, codingSites: ["UI": renamed]) != nil)
}

@Test func foundationNoncopyingArraysRequireBridgeFreeRevisions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    final class Model: NSObject, NSCopying {
        func copy(with zone: NSZone?) -> Any { self }
    }
    final class Cases: XCTestCase {
        func testArray() { _ = NSArray(array: [1, 2]).count; _ = NSMutableArray(array: [Model()]).count }
    }
    """
    let path = "Cases.swift", key = "UI:" + path, test = "UI/Cases/testArray()"
    let current = try boundaryGraph([path: source], tests: [test], root: root)
    let graph = try #require(current.dependencies)
    func modules(_ base: [String: SwiftSourceSnapshot], _ head: [String: SwiftSourceSnapshot], _ imports: [String: Set<String>]? = nil) -> Set<String> {
        XCTestFoundationCallbacks.noncopyingArrayModules(base: base, head: head, keys: [key],
            imports: imports ?? graph.compilerImplicitImports)
    }
    let verified = modules(current.sources, current.sources)
    #expect(verified == ["UI"])
    #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, noncopyingArrayModules: verified) == nil)
    var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
    let snapshot = try #require(current.sources[key])
    try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
    for archived in [current, try GraphArchive.decode(GraphArchive.encode(current))] {
        #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: try #require(archived.dependencies),
            noncopyingArrayModules: verified, fileInputs: inputs) == nil)
    }
    let missingOrigins: [Set<String>?] = [nil, [], ["UI", "Other"]]
    for origins in missingOrigins {
        var shared = graph
        for id in shared.functions.keys where XCTestFoundationCallbacks.noncopyingArrayInitializers.contains(id) {
            shared.functions[id]?.captureModules = origins
        }
        #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: shared,
            noncopyingArrayModules: verified, fileInputs: inputs) != nil)
    }
    var mixed = inputs
    mixed.repositoryModules.insert("Other")
    #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph,
        noncopyingArrayModules: verified, fileInputs: mixed) != nil)
    let otherKey = "Other:Other.swift"
    var revisions = current.sources
    revisions[otherKey] = SwiftSourceSnapshot.parse("import XCTest\nstruct Payload: CustomNSError {}", path: "Other.swift", module: "Other")
    var imports = try #require(graph.compilerImplicitImports)
    imports["Other"] = imports["UI"]
    #expect(XCTestFoundationCallbacks.noncopyingArrayModules(base: revisions, head: revisions,
        keys: Set(revisions.keys), imports: imports).isEmpty)
    var plain = revisions
    plain[otherKey] = SwiftSourceSnapshot.parse("import XCTest\nstruct Payload {}", path: "Other.swift", module: "Other")
    #expect(XCTestFoundationCallbacks.noncopyingArrayModules(base: plain, head: plain,
        keys: Set(plain.keys), imports: imports) == ["UI", "Other"])
    #expect(XCTestFoundationCallbacks.noncopyingArrayModules(base: revisions, head: plain,
        keys: Set(plain.keys), imports: imports).isEmpty)
    #expect(XCTestFoundationCallbacks.noncopyingArrayModules(base: plain, head: revisions,
        keys: Set(plain.keys), imports: imports).isEmpty)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph)?.contains("Foundation callback") == true)
    for declaration in ["typealias Bridge = Swift._ObjectiveCBridgeable", "protocol Bridge: Foundation.ReferenceConvertible {}",
                        "struct Bridge: CustomNSError {}"] {
        let old = [key: SwiftSourceSnapshot.parse(source + "\n" + declaration, path: path, module: "UI")]
        #expect(modules(old, current.sources).isEmpty)
        #expect(modules(current.sources, old).isEmpty)
    }
    var legacy = current.sources
    legacy[key]?.identifierNames = nil
    #expect(modules(legacy, current.sources).isEmpty)
    #expect(modules(current.sources, current.sources, ["UI": ["UnreviewedModule"]]).isEmpty)

    let bridgeSource = """
    import XCTest
    typealias BridgeProtocol = Swift._ObjectiveCBridgeable
    struct Model: BridgeProtocol {
        typealias _ObjectiveCType = NSString
        func _bridgeToObjectiveC() -> NSString { "value" }
        static func _forceBridgeFromObjectiveC(_ source: NSString, result: inout Model?) { result = Model() }
        static func _conditionallyBridgeFromObjectiveC(_ source: NSString, result: inout Model?) -> Bool { result = Model(); return true }
        static func _unconditionallyBridgeFromObjectiveC(_ source: NSString?) -> Model { Model() }
    }
    final class Cases: XCTestCase {
        func testArray() { _ = NSArray(array: [Model()]).count }
    }
    """
    let bridging = try boundaryGraph([path: bridgeSource], tests: [test], root: root)
    let bridgeGraph = try #require(bridging.dependencies)
    let rejected = modules(bridging.sources, bridging.sources, bridgeGraph.compilerImplicitImports)
    #expect(rejected.isEmpty)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: bridgeGraph,
        noncopyingArrayModules: rejected)?.contains("Foundation callback") == true)

    let releasing = try boundaryGraph([path: source.replacingOccurrences(of: "func copy(with", with: "deinit {}\n    func copy(with")],
        tests: [test], root: root)
    let releaseGraph = try #require(releasing.dependencies)
    let releaseModules = modules(releasing.sources, releasing.sources, releaseGraph.compilerImplicitImports)
    #expect(releaseModules.isEmpty)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: releaseGraph,
        noncopyingArrayModules: releaseModules)?.contains("Foundation callback") == true)
}

@Test func elementFormatPredicatesRequireAnSDKAttribute() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    extension XCUIElement {
        @objc var projectMarker: String { "project" }
    }
    @MainActor final class Cases: XCTestCase {
        func testStandard() { standard(XCUIApplication()) }
        func testProject() { project(XCUIApplication()) }
        func testMutable() { mutable(XCUIApplication()) }
        private func standard(_ subject: XCUIElement) {
            let p = NSPredicate(format: "label == nil OR enabled == true")
            let element: XCUIElement = subject
            let first: NSObject = element
            let second: Foundation.NSObject = first
            let target: AnyObject = second
            _ = XCTNSPredicateExpectation(predicate: p, object: target)
            _ = p.evaluate(with: target)
        }
        private func project(_ subject: XCUIElement) {
            let p = NSPredicate(format: "projectMarker == nil")
            _ = XCTNSPredicateExpectation(predicate: p, object: subject)
            _ = p.evaluate(with: subject)
        }
        private func mutable(_ subject: XCUIElement) {
            var target: Any = subject
            target = self
            _ = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == nil"), object: target)
        }
    }
    """
    let path = "Cases.swift", id = "UI:" + path
    let tests = ["UI/Cases/testStandard()", "UI/Cases/testProject()", "UI/Cases/testMutable()"]
    let graph = try boundaryGraph([path: source], tests: tests, root: root)
    let file = try #require(graph.sources[id])
    let blob = try #require(file.sourceBlobIDs?.first)
    let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
        sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: blob], structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
    func check(_ current: XcodeTestGraph, historical: SwiftSourceSnapshot? = nil) -> (String?, Set<String>) {
        var reasons: [String: String] = [:]
        let blocker = XCTestSelectorDispatch.blocker(module: "UI", current: current, base: historical.map { [id: $0] } ?? current.sources,
            evidence: evidence, names: ["oldHelper"], excluded: Set(tests), retainedByRuntime: &reasons)
        return (blocker, Set(reasons.keys))
    }
    let (failure, retained) = check(graph)
    #expect(failure == nil)
    let dependent = Set(tests.dropFirst())
    #expect(retained == dependent)
    #expect(file.ownershipPredicateAudit?.unverifiedPredicateSubjectOffsets?.count == 3)
    for declaration in ["extension XCUIElement { @objc(getLabel) var customMarker: String { \"override\" } }",
                        "extension NSObject { @objc(getLabel) func customMarker() -> String { \"override\" } }",
                        "@objc protocol Marker { @objc(getLabel) var sentinel: String { get } }; extension XCUIElement: Marker { var sentinel: String { \"project\" } }",
                        "typealias Element = XCUIElement; typealias Base = Element; class ProjectElement: Base {}",
                        "typealias `Base` = XCUIElement; class ProjectElement: Base {}",
                        "func local() { typealias Base = XCUIElement; class Element: Base {} }",
                        "func local() { typealias 🐈 = XCUIElement; class Element: 🐈 {} }",
                        "func local() { class Element: XCUIElement { override var label: String { \"project\" } } }"] {
        let old = SwiftSourceSnapshot.parse(source + "\n" + declaration, path: path, module: "UI")
        #expect(check(graph, historical: old).0?.contains("KVC getter") == true)
    }
    for declaration in ["typealias ModelRoot = NSObject; class Contact: ModelRoot {}",
                        "typealias Root = Foundation.NSObject; class Model: Root {}; typealias ModelRoot = Model; class Contact: ModelRoot {}",
                        "final class Contact: NSObject { @objc(label) var displayName: String { \"contact\" } }",
                        "final class Contact: NSObject { @objc(getLabel) func displayName() -> String { \"contact\" } }"] {
        let old = SwiftSourceSnapshot.parse(source + "\n" + declaration, path: path, module: "UI")
        let (problem, historicalRetained) = check(graph, historical: old)
        #expect(problem == nil, "\(declaration)")
        #expect(historicalRetained == dependent, "\(declaration)")
    }

    var archived = graph
    archived.sources[id]?.ownershipElementDispatch = nil
    #expect(check(archived).0?.contains("KVC getter") == true)
    archived.sources[id]?.ownershipPredicateAudit?.unverifiedPredicateSubjectOffsets = nil
    #expect(check(archived).0 != nil)
    archived.mappings?.helperOwnershipRules = [.init(target: "UI", source: path, declaration: "Cases.oldHelper",
        callers: [tests[0]], sharedState: [], excluding: [tests[1]], rationale: "Independent fixture")]
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", path], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "source"], at: root)
    try archived.refreshLegacyComparisonSyntax(paths: [path], revision: "HEAD", root: root)
    #expect(check(archived).0 == nil)
    #expect(check(archived).1 == dependent)
}
