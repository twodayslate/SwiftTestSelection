// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func sharedReportEvidence() throws {
    let start = Date()
    let ids = (0..<256).map { "UI/Feature/test\($0)()" }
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
