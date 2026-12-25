// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func capturedMacroPoliciesInvalidateAnalysisReuseBeforeCacheLookup() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("macro-policy-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Experimental"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for path in ["capture-build.py", "Experimental/prepare_sil_capture.py", "Experimental/capture_swiftc.py",
                 "Experimental/capture_inputs.py", "Experimental/macro_launcher.py"] {
        try Data(path.utf8).write(to: root.appendingPathComponent(path))
    }
    let helper = root.appendingPathComponent("capture-build.py")
    let encoding = "0x" + String(getuid(), radix: 16) + ":0x0:0x0"
    let key = "IMPACT_CAPTURE_MACRO_TEXT_ENCODING"
    let capture = try XcodeBuildTimeCapture(helper: helper, environment: [key: encoding])
    let inherited = try XcodeBuildTimeCapture(helper: helper, environment: [key: "inherit", "__CF_USER_TEXT_ENCODING": encoding])
    #expect(capture.bootstrapIdentity == inherited.bootstrapIdentity)
    let policies: [[String: String]] = [[:], [key: encoding, "IMPACT_CAPTURE_MACRO_ACTIVITY_MODE": "disable"],
        [key: encoding, "IMPACT_CAPTURE_MACRO_LOG_MODE": "disable"],
        [key: encoding, "IMPACT_CAPTURE_MACRO_ACTIVITY_MODE": "disable", "IMPACT_CAPTURE_MACRO_LOG_MODE": "disable"]]
    let cache = try XcodeGraphCache(.init(directory: root.appendingPathComponent("cache"), context: "external"), progress: { _ in })
    let identity = ["buildTimeSIL": capture.identity, "macroBootstrap": capture.bootstrapIdentity]
    var graph = XcodeTestGraph(targets: [], tests: ["UI/Cases/one()"])
    graph.dependencies = DependencyGraph(tests: ["UI/Cases/one()": ["entry"]])
    try cache.store(graph, identity: identity)
    #expect(try cache.load(identity) != nil)
    for environment in policies {
        let changed = try XcodeBuildTimeCapture(helper: helper, environment: environment)
        #expect(changed.identity == capture.identity)
        #expect(changed.bootstrapIdentity != capture.bootstrapIdentity)
        #expect(try cache.load(["buildTimeSIL": changed.identity, "macroBootstrap": changed.bootstrapIdentity]) == nil)
    }
    for environment in [[key: "inherit"], [key: encoding + "\n"], [key: "0xdeadbeef:0x0:0x0"],
                        ["IMPACT_CAPTURE_MACRO_LOG_MODE": "disable"],
                        [key: encoding, "IMPACT_CAPTURE_MACRO_LOG_MODE": "YES"],
                        [key: encoding, "IMPACT_CAPTURE_MACRO_ACTIVITY_MODE": "default"]] {
        #expect(throws: ImpactError.self) { try XcodeBuildTimeCapture(helper: helper, environment: environment) }
    }
}
