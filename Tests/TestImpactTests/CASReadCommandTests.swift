// SPDX-FileCopyrightText: 2027 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS)
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: [true, false]) func casReadKeepsBothBinaryStreamsSeparate(diagnosticsFirst: Bool) throws {
    let output = "/bin/dd if=/dev/zero bs=65536 count=4 2>/dev/null; printf '\\001'"
    let errors = "{ /bin/dd if=/dev/zero bs=65536 count=5 2>/dev/null; printf '\\002'; } >&2"
    let script = diagnosticsFirst ? errors + "; " + output : output + "; " + errors
    let result = try CASReadCommand.run("/bin/sh", ["-c", script], at: FileManager.default.temporaryDirectory)
    #expect(result.status == 0)
    #expect(result.stdout == Data(repeating: 0, count: 4 * 65536) + Data([1]))
    #expect(result.stderr == Data(repeating: 0, count: 5 * 65536) + Data([2]))
}

@Test(arguments: ["exit 23", "kill -TERM $$"])
func casReadRejectsPartialOutputOnFailure(exitCommand: String) {
    #expect(throws: ImpactError.self) {
        try CASReadCommand.run("/bin/sh", ["-c", "printf partial; " + exitCommand], at: FileManager.default.temporaryDirectory)
    }
}
#endif
