// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

private func reportEvidenceFixture(count: Int) -> ImpactReport {
    let ids = (0..<count).map { "UI/Feature/test\($0)()" }
    var report = ImpactReport(baseRevision: "base", totalTests: ids.count, selectedTests: ids,
        explanations: ids.map { .init(test: $0, reason: ids.joined(), revision: "head", path: ids) },
        fullRunReasons: ["unknown"], changedFiles: ["UI.swift"], unreferencedChanges: [], limitations: [])
    var proof = SelectionFallback.explain(code: "unknown", message: "unsupported")
    proof.changedSymbols = ids
    proof.changedRegions = [.init(path: "UI.swift", startLine: 1, endLine: 3)]
    proof.overlappingPositiveTests = Array(ids.prefix(1))
    proof.uncertaintyOnlyTests = Array(ids.dropFirst())
    report.diagnostics = ids.map { .init(fallback: proof, code: "unknown", message: $0, tests: ids) }
    let child = report
    report.selectionScopes = ["a", "b"].map { .init(scope: .init(name: $0, paths: ["UI.swift"]), report: child) }
    return report
}

@Test func sharedReportEvidence() throws {
    let start = Date()
    let report = reportEvidenceFixture(count: 256)
    let generated = Date()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let json = try encoder.encode(report)
    let encoded = Date()
    let normal = try ImpactReportArchive.decode(json)
    let decoded = Date()
    let data = try ImpactReportArchive.encode(report)
    let packed = Date()
    let restored = try ImpactReportArchive.decode(data)
    let finished = Date()
    print("Report fixture generation \(generated.timeIntervalSince(start)), JSON \(json.count) encode \(encoded.timeIntervalSince(generated)) decode \(decoded.timeIntervalSince(encoded)), archive \(data.count) encode \(packed.timeIntervalSince(decoded)) decode \(finished.timeIntervalSince(packed))")
    #expect(data.count < json.count / 5)
    #expect(restored.selectedTests == normal.selectedTests)
    let resolved = try encoder.encode(restored)
    #expect(resolved == json)
    #expect(throws: ImpactError.self) { try ImpactReportArchive.decode(data.dropLast()) }
    let prefix = Data("STIREPORT1\n".utf8)
    var object = try #require(JSONSerialization.jsonObject(with: data.dropFirst(prefix.count + 64)) as? [String: Any])
    object["references"] = [-1]
    let payload = try JSONSerialization.data(withJSONObject: object)
    let broken = prefix + Data(XcodeGraphCache.digest(payload).utf8) + payload
    #expect(throws: ImpactError.self) { try ImpactReportArchive.decode(broken) }
}

@Test func retainedReportBenchmark() throws {
    guard let path = ProcessInfo.processInfo.environment["IMPACT_REPORT_BENCHMARK"] else { return }
    let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    let start = Date()
    let input = try ImpactReportArchive.decode(data)
    let read = Date()
    let compact = try ImpactReportArchive.encode(input)
    let packed = Date()
    let output = try ImpactReportArchive.decode(compact)
    let unpacked = Date()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
    let original = try encoder.encode(input)
    let finished = Date()
    print("Retained report JSON \(data.count) decode \(read.timeIntervalSince(start)) encode \(finished.timeIntervalSince(unpacked)), archive \(compact.count) encode \(packed.timeIntervalSince(read)) decode \(unpacked.timeIntervalSince(packed)), tests \(input.selectedTests.count)")
    #expect(input.selectedTests == output.selectedTests)
    let restored = try encoder.encode(output)
    #expect(original == restored)
}

// Separate processes let the driver measure each codec's high-water RSS
// without retaining both representations and a semantic equality copy.
@Test func isolatedReportCodecBenchmark() throws {
    let env = ProcessInfo.processInfo.environment
    guard let mode = env["IMPACT_REPORT_CODEC"] else { return }
    if mode == "generate" {
        let start = Date()
        let count = Int(env["IMPACT_REPORT_COUNT"] ?? "256") ?? 256
        let report = reportEvidenceFixture(count: count)
        let generated = Date()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(report)
        try data.write(to: URL(fileURLWithPath: try #require(env["IMPACT_REPORT_OUTPUT"])))
        print("REPORT_BENCHMARK " + String(decoding: try JSONSerialization.data(withJSONObject: [
            "mode": mode, "count": count, "outputBytes": data.count,
            "generationSeconds": generated.timeIntervalSince(start),
            "encodeAndWriteSeconds": Date().timeIntervalSince(generated)], options: [.sortedKeys]), as: UTF8.self))
        return
    }
    try #require(["json-decode", "json-encode", "archive-encode", "archive-decode"].contains(mode))
    let path = try #require(env["IMPACT_REPORT_INPUT"])
    let start = Date()
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let loaded = Date()
    let report = try ImpactReportArchive.decode(data)
    let decoded = Date()
    var bytes = data.count
    var encodeSeconds = 0.0, writeSeconds = 0.0
    if mode.hasSuffix("encode") {
        let output: Data
        if mode == "archive-encode" { output = try ImpactReportArchive.encode(report) }
        else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            output = try encoder.encode(report)
        }
        encodeSeconds = Date().timeIntervalSince(decoded)
        bytes = output.count
        let writing = Date()
        if let path = env["IMPACT_REPORT_OUTPUT"] { try output.write(to: URL(fileURLWithPath: path)) }
        writeSeconds = Date().timeIntervalSince(writing)
    }
    let finished = Date()
    let measurement: [String: Any] = ["mode": mode, "inputBytes": data.count, "outputBytes": bytes,
        "loadSeconds": loaded.timeIntervalSince(start), "decodeSeconds": decoded.timeIntervalSince(loaded),
        "encodeSeconds": encodeSeconds, "writeSeconds": writeSeconds,
        "codecSeconds": finished.timeIntervalSince(loaded), "selectedCount": report.selectedTests.count,
        "scopeCount": report.selectionScopes?.count ?? 0]
    print("REPORT_BENCHMARK " + String(decoding: try JSONSerialization.data(withJSONObject: measurement, options: [.sortedKeys]), as: UTF8.self))
}

@Test func reportArchiveRejectsInvalidEvidenceAndPreservesUTF8() throws {
    let composed = "UI/caf\u{e9}.swift", decomposed = "UI/cafe\u{301}.swift"
    var report = ImpactReport(baseRevision: "base", totalTests: 2, selectedTests: [composed, decomposed],
        explanations: [.init(test: composed, reason: composed, revision: "head", path: [composed]),
                       .init(test: decomposed, reason: decomposed, revision: "head", path: [decomposed])],
        fullRunReasons: [], changedFiles: [], unreferencedChanges: [], limitations: [])
    var proof = SelectionFallback.explain(code: "unknown", message: "unsupported")
    proof.changedRegions = [.init(path: composed, startLine: 1, endLine: 2)]
    report.diagnostics = [.init(fallback: proof, code: "unknown", message: "proof", tests: [composed])]
    proof.changedRegions = [.init(path: decomposed, startLine: 1, endLine: 2)]
    report.diagnostics.append(.init(fallback: proof, code: "unknown", message: "proof", tests: [decomposed]))
    let data = try ImpactReportArchive.encode(report)
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    #expect(try encoder.encode(ImpactReportArchive.decode(data)) == encoder.encode(report))
    let prefix = Data("STIREPORT1\n".utf8)
    let original = try #require(JSONSerialization.jsonObject(with: data.dropFirst(prefix.count + 64)) as? [String: Any])
    func reject(_ mutate: (inout [String: Any]) -> Void) throws {
        var object = original; mutate(&object)
        let payload = try JSONSerialization.data(withJSONObject: object)
        // Recompute the checksum so these controls exercise schema validation.
        let corrupt = prefix + Data(XcodeGraphCache.digest(payload).utf8) + payload
        #expect(throws: (any Error).self) { try ImpactReportArchive.decode(corrupt) }
    }
    try reject { $0["references"] = [] }
    try reject { $0["references"] = ($0["references"] as! [Int]) + [0] }
    try reject { $0["lists"] = [] }
    try reject { $0["regions"] = [] }
    try reject { object in
        var metadata = object["report"] as! [String: Any]
        var entries = metadata["explanations"] as! [[String: Any]]
        entries[0]["reason"] = "nonempty placeholder"
        metadata["explanations"] = entries; object["report"] = metadata
    }
    // An explanation reference must resolve to exactly one string.
    try reject { object in
        var lists = object["lists"] as! [[String]]
        lists = lists.map { $0.count == 1 ? $0 + ["extra"] : $0 }; object["lists"] = lists
    }
}
