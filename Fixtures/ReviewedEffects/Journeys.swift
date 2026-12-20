// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Testing
import XCUIAutomation

@Suite(Session(), Portrait())
struct Journeys {
    @MainActor @Test func owner() {
        #expect(XCUIApplication().exists, "after")
    }
    @MainActor @Test func observer() {
        #expect(XCUIDevice.shared.orientation == .portrait)
    }
    @Test func independent() {
        #expect(1 + 1 == 2)
    }
}

@MainActor class Support {}
extension Support {
    func settled(_ element: XCUIElement) -> Bool {
        element.frame.width > 0.5
    }
    func tap(_ element: XCUIElement) {
        if settled(element) { element.tap() }
    }
}
@Suite final class Inherited: Support {
    @Test func direct() {
        #expect(settled(XCUIApplication().buttons.firstMatch))
    }
    @Test func indirect() {
        tap(XCUIApplication().buttons.firstMatch)
    }
}

// An independent method with its own opaque runtime input and no Swift
// Testing registration. This separates helper precision from UI discovery.
import XCTest
private var fixtureValue = 0
final class Other: XCTestCase {
    func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }
    func testUnlisted() { XCTAssertEqual(fixtureValue, 0) }
}
