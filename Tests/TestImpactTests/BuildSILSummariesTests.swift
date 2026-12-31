// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

private func withSummaryFixture(_ body: (URL, URL, String) throws -> Void) throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("output.sil")
    for name in ["A.swift", "B.swift"] { try Data().write(to: root.appendingPathComponent(name)) }
    let link = root.appendingPathComponent("Primary.swift")
    try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("A.swift"))
    let sil = """
    // a()
    sil hidden @a : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @b : $@convention(thin) () -> (), loc "\(link.path)":1:1
      %1 = apply %0() : $@convention(thin) () -> (), loc "\(link.path)":2:1
    } // end sil function
    """
    try Data(sil.utf8).write(to: file)
    try body(root, file, ArtifactFiles.digest(file))
}

@Test func buildSILSummaryRequiresSealedBytesAndRetainsFullEvidence() throws {
    try withSummaryFixture { root, file, digest in
        var captured = CapturedSIL(modules: ["M": [file]], fingerprints: [file.path: digest], diagnostics: [])
        let expected = try #require(try captured.parse(module: "M", sourceRoot: root))
        let cache = BuildSILSummaries(source: root)
        cache.prepare(file, module: "M", digest: digest)
        captured.summaries = cache
        let parsed = try #require(try captured.parse(module: "M", sourceRoot: root))
        #expect(cache.report.contains("reused 1/1"))
        #expect(parsed.functions == expected.functions)
        #expect(parsed.functions["a"]?.dependencies.contains("b") == true)
        #expect(parsed.dispatchTargets == expected.dispatchTargets)
        #expect(parsed.externalWitnesses == expected.externalWitnesses)
        #expect(parsed.sharedSymbols == expected.sharedSymbols)
        #expect(parsed.importedSymbols == expected.importedSymbols)
        cache.prepare(file, module: "M", digest: digest)
        try Data("tampered".utf8).write(to: file)
        #expect(throws: ImpactError.self) { try captured.parse(module: "M", sourceRoot: root) }
        #expect(cache.report.contains("reused 1/2"))
    }
}

@Test func buildSILSummaryRejectsStaleContextOrBudgetExhaustion() throws {
    try withSummaryFixture { root, file, digest in
        let cache = BuildSILSummaries(source: root)
        cache.prepare(file, module: "M", digest: "wrong")
        #expect(cache.take(file, module: "M", sourceRoot: root, digest: "wrong") == nil)
        cache.prepare(file, module: "Other", digest: digest)
        #expect(cache.take(file, module: "M", sourceRoot: root, digest: digest) == nil)
        cache.prepare(file, module: "M", digest: digest)
        #expect(cache.take(file, module: "M", sourceRoot: root.deletingLastPathComponent(), digest: digest) == nil)
        cache.prepare(file, module: "M", digest: digest)
        #expect(cache.take(file, module: "M", sourceRoot: root, digest: "different") == nil)
        let bounded = BuildSILSummaries(source: root, byteLimit: 1)
        bounded.prepare(file, module: "M", digest: digest)
        #expect(bounded.take(file, module: "M", sourceRoot: root, digest: digest) == nil)
        cache.prepare(file, module: "M", digest: digest)
        let link = root.appendingPathComponent("Primary.swift")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("B.swift"))
        var captured = CapturedSIL(modules: ["M": [file]], fingerprints: [file.path: digest], diagnostics: [])
        captured.summaries = cache
        let parsed = try #require(try captured.parse(module: "M", sourceRoot: root))
        #expect(cache.report.contains("reused 0/4"))
        #expect(parsed.functions["a"]?.regions.first?.path == "B.swift")
    }
}

@Test func indexCallAuditKeepsUnconfirmedEdgesOutOfSelection() {
    var caller = FunctionNode(id: "a", module: "M", name: "a", dependencies: ["direct", "callback", "alsoDispatched"])
    caller.compilerReferences = caller.dependencies
    caller.independentDependencies = ["alsoDispatched"]
    let graph = DependencyGraph(functions: [
        "a": caller,
        "b": FunctionNode(id: "b", module: "M", name: "b", dependencies: ["direct"]),
        "c": FunctionNode(id: "c", module: "M", name: "c", dependencies: ["dispatch"])
    ])
    let result = IndexCallAudit.compare(["a": ["direct", "unresolved"], "b": ["direct"], "unknown": ["direct"]], to: graph)
    #expect(result.direct == 2)
    #expect(result.fallback == 3)
    #expect(result.missedReferences == 1)
    #expect(result.matchedReferences == 1)
    #expect(result.unconfirmed == 2)
    #expect(result.exactCallers == 1)
    #expect(result.partialCallers == 1)
}

#if os(macOS)
@Test func indexCallAuditReadsOnlyMatchingCompilerUnit() throws {
    try withSummaryFixture { root, _, _ in
        let file = root.appendingPathComponent("A.swift")
        try Data("func direct() {}\nfunc caller() { direct() }\n".utf8).write(to: file)
        let compiler = URL(fileURLWithPath: try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root)
            .text.trimmingCharacters(in: .whitespacesAndNewlines))
        let output = root.appendingPathComponent("A.o").path
        let store = root.appendingPathComponent("index").path
        let sil = try CommandRunner.run(compiler.path, ["-module-name", "Example", "-parse-as-library", "-emit-sil", "-g",
            "-index-store-path", store, "-index-unit-output-path", output, file.path], at: root).text
        let graph = DependencyGraph(functions: SILParser.parse(sil, module: "Example", sourceRoot: root).functions)
        let audit = IndexCallAudit()
        audit.read(file: file, module: "Other", compiler: compiler, store: store, output: output)
        #expect(audit.report(graph).contains("0/1 units, 0 matched edges"))
        audit.read(file: file, module: "Example", compiler: compiler, store: store, output: output)
        let report = audit.report(graph)
        #expect(report.contains("1/2 units, 1 matched edges"))
        #expect(report.contains("1 exact callers"))
    }
}
#endif

@Test func buildSILProducerReadsCompletedFrontendReceipt() throws {
    try withSummaryFixture { root, file, digest in
        let job = root.appendingPathComponent("wrapper/capture").appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: job, withIntermediateDirectories: true)
        let primary = job.appendingPathComponent("output.sil")
        try fm.copyItem(at: file, to: primary)
        let record: [String: Any] = ["status": "complete", "arguments": ["-module-name", "M", "-g", "-Onone"],
            "directory": root.path, "sources": ["A.swift": "source"], "sourceFiles": ["A.swift"],
            "primaryFiles": ["A.swift"], "silFiles": ["output.sil"], "silSHA256": ["output.sil": digest]]
        let receipt = job.appendingPathComponent("manifest.json")
        try JSONSerialization.data(withJSONObject: record).write(to: receipt, options: .atomic)
        let ready = DispatchSemaphore(value: 0)
        let summaries = BuildSILSummaries(source: root)
        summaries.start(session: root) { if $0.path == primary.path { ready.signal() } }
        let completed = ready.wait(timeout: .now() + 15)
        summaries.finish()
        try #require(completed == .success)
        let module = try #require(summaries.take(primary, module: "M", sourceRoot: root, digest: digest))
        #expect(module.functions["a"]?.dependencies.contains("b") == true)
        #expect(summaries.take(primary, module: "M", sourceRoot: root, digest: digest) == nil)
    }
}

#if os(macOS)
@Test func buildSILProducerStartsBeforePrivateTemporarySessionExists() throws {
    try withSummaryFixture { root, file, digest in
        let session = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("sts-late-session-" + UUID().uuidString)
        let fm = FileManager.default
        let ready = DispatchSemaphore(value: 0)
        let summaries = BuildSILSummaries(source: root)
        summaries.start(session: session) { _ in ready.signal() }
        defer { try? fm.removeItem(at: session) }
        let primary: URL
        do {
            defer { summaries.finish() }
            let job = session.appendingPathComponent("wrapper/capture").appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: job, withIntermediateDirectories: true)
            let record: [String: Any] = ["status": "complete", "arguments": ["-module-name", "M", "-g", "-Onone"],
                "directory": root.path, "sources": ["A.swift": "source"], "sourceFiles": ["A.swift"],
                "primaryFiles": ["A.swift"], "silFiles": ["output.sil"], "silSHA256": ["output.sil": digest]]
            let receipt = job.appendingPathComponent("manifest.json")
            try fm.copyItem(at: file, to: job.appendingPathComponent("output.sil"))
            try JSONSerialization.data(withJSONObject: record).write(to: receipt, options: .atomic)
            primary = receipt.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("output.sil")
            try #require(ready.wait(timeout: .now() + 15) == .success)
        }
        #expect(summaries.take(primary, module: "M", sourceRoot: root, digest: digest) != nil)
    }
}
#endif
