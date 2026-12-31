// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func completeLoaderListingIncludesMalformedAndDuplicateCallers() {
    let listing = "\n_notALoader:\n" + String(repeating: "000ab:\tnop\n", count: 5000)
        + "_dlopen:\n100:\tbl 0xf ; symbol stub for: _dlsym\n"
        + "100:\tbl 0xf ; symbol stub for: _dlsym\né_dlsym and _dlopen\r\n_dlopen"
    let lines = listing.components(separatedBy: "\n")
    let references = LinkedImageText.loaderReferences(listing)
    #expect(references.symbols == lines.filter { $0.contains("_dlsym") })
    #expect(references.opens == lines.filter { $0.contains("_dlopen") })
    for line in lines.suffix(8) + ["", "  ", "\t\u{2003}_foo\t", "/a b.o: (undefined) _dlopen "] {
        #expect(LinkedImageText.symbol(line) == line.split(whereSeparator: \.isWhitespace).last)
    }
}

@Test func streamedCommandPreservesLargeOutputDiagnosticsAndStatus() throws {
    let directory = FileManager.default.temporaryDirectory
    let input = Data((0...255).flatMap { [UInt8](repeating: UInt8($0), count: 4096) })
    let result = try CommandRunner.run("/bin/cat", [], at: directory, input: input, streamOutput: true)
    #expect(result.stdout == input)
    #expect(result.stderr.isEmpty)
    let missing = directory.appendingPathComponent(UUID().uuidString).path
    let failure = try CommandRunner.run("/bin/cat", ["-", missing], at: directory, input: input,
                                        allowFailure: true, streamOutput: true)
    #expect(failure.stdout == input)
    #expect(failure.status != 0)
    #expect(String(decoding: failure.stderr, as: UTF8.self).contains(missing))
    #expect(throws: ImpactError.self) {
        _ = try CommandRunner.run("/bin/cat", [missing], at: directory, streamOutput: true)
    }
}

@Test func processLookupFastPathStillRequiresEveryObjectInventory() throws {
    let image = URL(fileURLWithPath: "/sample")
    let objects = ["1": "/one.o", "2": "/two.o"]
    var first = LinkedObjectSymbols(), second = LinkedObjectSymbols()
    first.append("entry _dlopen")
    first.append("(undefined) _other")
    second.append("(undefined) _dlsym")
    let symbols = ["/one.o": first]
    #expect(throws: ImpactError.self) {
        _ = try LinkedProcessLookups.inspect(image: image, objects: objects, map: "", files: [:],
                                             disassembly: "", symbolInventories: symbols)
    }
    let complete = symbols.merging(["/two.o": second]) { a, _ in a }
    let result = try LinkedProcessLookups.inspect(image: image, objects: objects, map: "", files: [:],
                                                 disassembly: "", symbolInventories: complete)
    #expect(result.protected.isEmpty)
    #expect(result.openSites.isEmpty)
    #expect(result.symbolSites.isEmpty)
}
