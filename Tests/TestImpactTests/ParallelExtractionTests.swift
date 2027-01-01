// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

private func extractionFixture() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("parallel-extraction-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let script = #"""
    #!/usr/bin/env python3
    import fcntl, json, pathlib, sys, time
    root = pathlib.Path(__file__).parent
    args = sys.argv[1:]
    module = args[args.index('-module-name')+1]
    def event(delta):
        with (root/'events').open('a+') as stream:
            fcntl.flock(stream, fcntl.LOCK_EX)
            stream.write(json.dumps([module,delta])+'\n')
    event(1)
    if module == 'C': (root/'C-started').touch()
    if module == 'A' and (root/'require-work-conserving').exists():
        deadline = time.monotonic() + 5
        while not (root/'C-started').exists() and time.monotonic() < deadline: time.sleep(0.01)
    time.sleep(0.25 if module == 'A' else 0.05)
    event(-1)
    if module == 'Failure': sys.exit(42)
    pathlib.Path(args[args.index('-o')+1]).write_text((root/(module+'.sil')).read_text())
    """#
    let compiler = root.appendingPathComponent("compiler")
    try Data(script.utf8).write(to: compiler)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: compiler.path)
    for module in ["A", "B", "C"] {
        let text = """
        // Owner.test(), loc "\(root.path)/\(module).swift":1:1
        sil hidden @shared : $@convention(thin) () -> () {
          %0 = function_ref @\(module) : $@convention(thin) () -> ()
          %1 = witness_method $T, #Protocol.helper : $@convention(witness_method: Protocol) () -> ()
        } // end sil function 'shared'
        // \(module)(), loc "\(root.path)/\(module).swift":3:1
        sil hidden @\(module) : $@convention(thin) () -> () {
        } // end sil function '\(module)'
        sil_witness_table hidden Concrete: Protocol module \(module) {
          method #Protocol.helper: <Self where Self : Protocol> (Self) -> () -> () : @\(module)
        }
        """
        try Data(text.utf8).write(to: root.appendingPathComponent(module + ".sil"))
    }
    return root
}

private func extractionLog(_ modules: [String], root: URL) -> String {
    modules.map { "builtin-SwiftDriver -- \(root.path)/compiler -module-name \($0) @\(root.path)/\($0).SwiftFileList" }.joined(separator: "\n")
}

@Test func parallelExtractionBoundsConcurrencyAndPreservesOrderedOwnership() throws {
    let root = try extractionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let log = extractionLog(["A", "B", "C", "B"], root: root)
    var serial: DependencyGraph?
    for workers in [1, 2] {
        try Data().write(to: root.appendingPathComponent("events"))
        try? FileManager.default.removeItem(at: root.appendingPathComponent("C-started"))
        if workers == 2 { try Data().write(to: root.appendingPathComponent("require-work-conserving")) }
        var graph = XcodeCompilerGraph.extract(log: log, sourceRoot: root, directory: root, derived: root, progress: { _ in }, ownership: ["A": ["A.swift"], "B": ["B.swift"], "C": ["C.swift"]], workers: workers)
        graph.tests = ["Tests/Owner/test()": ["shared"]]
        #expect(graph.diagnostics.isEmpty)
        #expect(graph.functions["shared"]?.module == "C")
        #expect(graph.functions["shared"]?.dependencies == ["A", "B", "C"])
        #expect(graph.functions["shared"]?.resolvedDynamicDeclarations == ["Protocol.helper"])
        if let serial {
            // Compare every field, including source regions, uncertainty and roots.
            #expect(serial.tests == graph.tests)
            #expect(serial.diagnostics == graph.diagnostics)
            #expect(serial.testDiagnostics == graph.testDiagnostics)
            #expect(serial.functions.keys.sorted() == graph.functions.keys.sorted())
            for (key, node) in serial.functions {
                let other = try #require(graph.functions[key])
                #expect(node.id == other.id && node.name == other.name && node.module == other.module)
                #expect(Set(node.regions) == Set(other.regions))
                #expect(node.dependencies == other.dependencies)
                #expect(node.dynamicDeclarations == other.dynamicDeclarations)
                #expect(node.resolvedDynamicDeclarations == other.resolvedDynamicDeclarations)
                #expect(node.uncertainties == other.uncertainties)
            }
            for symbol in ["A", "B", "C", "missing"] {
                let change = [FileChange(path: symbol + ".swift")]
                let expected = StaticSelector.select(current: serial, previous: serial, changes: change, baseRevision: "base")
                let actual = StaticSelector.select(current: graph, previous: graph, changes: change, baseRevision: "base")
                #expect(expected.selectedTests == actual.selectedTests)
                #expect(expected.fullRunReasons == actual.fullRunReasons)
            }
        } else { serial = graph }
        let events = try String(contentsOf: root.appendingPathComponent("events"), encoding: .utf8).split(separator: "\n")
        var active = 0, peak = 0
        var ordering: [String] = []
        for event in events {
            let values = try #require(JSONSerialization.jsonObject(with: Data(event.utf8)) as? [Any])
            let module = try #require(values[0] as? String)
            let delta = try #require(values[1] as? Int)
            ordering.append(module + ":" + String(delta))
            active += delta
            peak = max(peak, active)
        }
        #expect(active == 0 && peak == workers)
        if workers == 2 {
            #expect(try #require(ordering.firstIndex(of: "C:1")) < #require(ordering.firstIndex(of: "A:-1")))
        }
        #expect(events.count == 6) // Repeated identical module is not recompiled.
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix("impact-") })
    }
}

@Test func parallelExtractionReportsFailureAmbiguityAndCancellation() throws {
    let root = try extractionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let log = extractionLog(["A", "Failure", "B"], root: root) + "\n" + extractionLog(["A"], root: root) + " -DOTHER"
    let serial = XcodeCompilerGraph.extract(log: log, sourceRoot: root, directory: root, derived: root, progress: { _ in })
    let parallel = XcodeCompilerGraph.extract(log: log, sourceRoot: root, directory: root, derived: root, progress: { _ in }, workers: 2)
    #expect(serial.diagnostics == parallel.diagnostics)
    #expect(parallel.diagnostics.count == 2)
    let cancellation = XcodeExtractionCancellation()
    let cancel = Thread { Thread.sleep(forTimeInterval: 0.1); cancellation.cancel() }
    cancel.start()
    let stopped = XcodeCompilerGraph.extract(log: extractionLog(["A", "B", "C"], root: root), sourceRoot: root, directory: root, derived: root, progress: { _ in }, workers: 2, cancellation: cancellation)
    #expect(stopped.functions.isEmpty)
    #expect(stopped.diagnostics.contains { $0.contains("cancelled") })
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix("impact-") })
}

@Test func capturedPrimariesPreserveOrderedEvidenceAndRejectTampering() throws {
    let root = try extractionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var files = ["C", "A", "B"].map { root.appendingPathComponent($0 + ".sil") }
    // Span more than one primary window with two or three workers. Duplicate
    // definitions must still merge into the same evidence as a serial scan.
    for index in 0..<10 {
        let extra = root.appendingPathComponent("Z\(index).sil")
        try FileManager.default.copyItem(at: root.appendingPathComponent("A.sil"), to: extra)
        files.append(extra)
    }
    let capture = CapturedSIL(modules: ["A": files], fingerprints: try Dictionary(uniqueKeysWithValues:
        files.map { ($0.path, try ArtifactFiles.digest($0)) }), diagnostics: [])
    let serial = try #require(try capture.parse(module: "A", sourceRoot: root))
    #expect(serial.functions["shared"]?.dependencies == ["A", "B", "C"])
    #expect(serial.functions["shared"]?.regions.map(\.path) == ["A.swift", "B.swift", "C.swift"])
    #expect(serial.dispatchTargets["Protocol.helper"] == ["A", "B", "C"])
    for workers in [2, 3, 8] {
        let parallel = try #require(try capture.parse(module: "A", sourceRoot: root, workers: workers))
        #expect(parallel.functions == serial.functions)
        #expect(parallel.dispatchTargets == serial.dispatchTargets)
        #expect(parallel.sharedSymbols == serial.sharedSymbols)
        #expect(parallel.importedSymbols == serial.importedSymbols)
        #expect(parallel.externalWitnesses == serial.externalWitnesses)
    }
    let cancellation = XcodeExtractionCancellation()
    cancellation.cancel()
    #expect(throws: ImpactError.self) {
        try capture.parse(module: "A", sourceRoot: root, workers: 3, cancellation: cancellation)
    }

    func extract() -> DependencyGraph {
        XcodeCompilerGraph.extract(log: extractionLog(["A"], root: root), sourceRoot: root,
            directory: root, derived: root, progress: { _ in }, ownership: ["A": ["A.swift", "B.swift", "C.swift"]],
            workers: 3, captured: capture, allowCompilerReplay: false)
    }
    let graph = extract()
    #expect(graph.diagnostics.isEmpty)
    #expect(graph.functions["shared"]?.dependencies.isSuperset(of: ["A", "B", "C"]) == true)
    try Data("modified".utf8).write(to: root.appendingPathComponent("Z9.sil"))
    #expect(extract().diagnostics.contains { $0.contains("input/output changed") && $0.contains("Z9.sil") })
    // The lexicographically earlier failure wins even if C finishes first.
    for name in ["C", "B"] { try Data("modified".utf8).write(to: root.appendingPathComponent(name + ".sil")) }
    let invalid = extract()
    #expect(invalid.functions.isEmpty)
    #expect(invalid.diagnostics.contains { $0.contains("input/output changed") && $0.contains("B.sil") })
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("events").path))
}
