// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func embeddedEntitlementsCannotMasqueradeAsNativeCode() throws {
    for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["get-task-allow": true], format: format, options: 0)
        #expect(LinkedEntitlementSections.isMetadata(plist, section: "__entitlements"))
        #expect(!LinkedEntitlementSections.isMetadata(plist, section: "__text"))
        #expect(!LinkedEntitlementSections.isMetadata(plist, section: "__ents_der"))
    }
    for bytes: [UInt8] in [[], [0xcf, 0xfa, 0xed, 0xfe], Array("!<arch>\n".utf8), Array("not a plist".utf8)] {
        for section in ["__entitlements", "__ents_der"] {
            #expect(!LinkedEntitlementSections.isMetadata(Data(bytes), section: section))
        }
    }
}

@Test func embeddedDERRequiresOneCompleteBoundedDataEnvelope() {
    for bytes: [UInt8] in [[0x31, 0], [0x70, 0], [0x70, 0x81, 0x80] + Array(repeating: 0, count: 128)] {
        #expect(LinkedEntitlementSections.isMetadata(Data(bytes), section: "__ents_der"))
    }
    for bytes: [UInt8] in [[0x31], [0x31, 1], [0x31, 0, 0], [0x70, 0x80], [0x70, 0x81, 0],
                           [0x70, 0x82, 0, 0x80], [0x70, 0xff], [0x70, 0x84, 0xff, 0xff, 0xff, 0xff]] {
        #expect(!LinkedEntitlementSections.isMetadata(Data(bytes), section: "__ents_der"))
    }
    #expect(!LinkedEntitlementSections.isMetadata(Data(repeating: 0, count: 4 * 1024 * 1024 + 1), section: "__ents_der"))
}
