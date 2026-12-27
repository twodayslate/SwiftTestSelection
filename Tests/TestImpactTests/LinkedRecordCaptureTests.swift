// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func linkedRecordCaptureReservesOneWorkerAndPublishesCompleteEvidence() throws {
    let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let inspection = LinkedRecordCapture(overlap: true) {
        started.signal()
        guard release.wait(timeout: .now() + 30) == .success else {
            return .init(failures: ["Tests": "timed out"])
        }
        return .init(records: ["Tests": .init(records: ["factory"])],
                     failures: ["Other": "unknown registration"])
    }
    defer { release.signal() }
    try #require(started.wait(timeout: .now() + 15) == .success)
    #expect(inspection.parserWorkers(3) == 2)
    #expect(inspection.parserWorkers(2) == 1)
    release.signal()
    let result = inspection.finish()
    #expect(result.records?["Tests"]?.records == ["factory"])
    #expect(result.failures == ["Other": "unknown registration"])
    #expect(inspection.parserWorkers(3) == 3)
    #expect(inspection.finish().records == result.records)
}

@Test func serialLinkedRecordCapturePreservesUnavailableEvidence() {
    let inspection = LinkedRecordCapture(overlap: false) {
        .init(records: nil, failures: ["Tests": "missing image"])
    }
    #expect(inspection.parserWorkers(1) == 1)
    #expect(inspection.finish().records == nil)
    #expect(inspection.finish().failures == ["Tests": "missing image"])
}
