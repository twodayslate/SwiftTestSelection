// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func linkedObjectIndexReusesOnlyPublishedEvidence() throws {
    let paths = ["/a folder/É.o", "/tiny.o", "/Runtime.a"]
    let files = Dictionary(uniqueKeysWithValues: paths.map { ($0, "v1") })
    var calls: [[String]] = []
    let index = LinkedObjectIndex { paths, _ in
        calls.append(paths)
        return paths.map { path in
            if path.hasSuffix(".a") {
                return path + ":os_version_check.c.o: (undefined) _dlsym\n" +
                    path + ":Unexpected.c.o: (undefined) _dlsym\n" +
                    path + ":Unexpected.c.o: external _CFRelease"
            }
            return path + ": external _x\n" + path + ": (undefined)\u{2003}_dlopen"
        }.joined(separator: "\n")
    }
    func read(_ inputs: [String: String], toolchain: String = "SDK") throws -> LinkedObjectIndex.Batch {
        try index.read(paths, toolchain: toolchain, files: inputs, at: FileManager.default.temporaryDirectory)
    }
    _ = try read(files) // A failed inspection never publishes even a partial set.
    let batch = try read(files)
    #expect(calls == [paths, paths])
    #expect(batch.inventories[paths[0]]?.importsOpen == true)
    let archive = try #require(batch.inventories[paths[2]])
    #expect(archive.loaderReferences.count == 2)
    #expect(archive.runtimeImports == ["/Runtime.a:os_version_check.c.o: (undefined) _dlsym"])
    #expect(archive.definitions == ["_CFRelease"])
    index.publish(batch)
    #expect(try read(files).inventories == batch.inventories)
    #expect(calls.count == 2)
    _ = try read(files.merging(["/tiny.o": "v2"]) { _, new in new })
    _ = try read(files, toolchain: "other")
    #expect(calls == [paths, paths, ["/tiny.o"], paths])
    #expect(throws: ImpactError.self) { _ = try read([:]) }
}

@Test(arguments: ["", "/a.o: _x\n/b.o: ", "/a.o: _x", "/b.o: _y", "/b.o: _y\n/a.o: _x",
                  "/a.o: _x\n/unexpected.o: _z\n/b.o: _y", "/a.o: _x\n/b.o: _y\n/a.o: _z"])
func linkedObjectIndexRefusesIncompleteBatches(listing: String) {
    let index = LinkedObjectIndex { _, _ in listing }
    #expect(throws: ImpactError.self) {
        _ = try index.read(["/a.o", "/b.o"], toolchain: "T", files: ["/a.o": "1", "/b.o": "2"],
                           at: FileManager.default.temporaryDirectory)
    }
}

@Test func linkedObjectIndexBoundsCommandsAndSeparatesAmbiguousPaths() throws {
    var calls: [[String]] = []
    let index = LinkedObjectIndex { paths, _ in
        calls.append(paths)
        return paths.map { $0 + ": _value" }.joined(separator: "\n")
    }
    let paths = (0..<33).map { "/file\($0).o" } + ["/colon:path.o", "/last.o"]
    let files = Dictionary(uniqueKeysWithValues: paths.map { ($0, "1") })
    let batch = try index.read(paths, toolchain: "T", files: files, at: FileManager.default.temporaryDirectory)
    #expect(calls.map(\.count) == [32, 1, 1, 1])
    #expect(Set(batch.inventories.keys) == Set(paths))
}

@Test func sparseProcessIndexRetainsAllIncomingBranchesAndDuplicateBodies() {
    let listing = """
    _discarded:
      abcd:\tbl\t0x100 ; unrelated call
      abc1:\tb\t0x104
      abc2:\tb.eq\t0x108
      abc3:\tcbnz\tx1, 0x10c
      abc4:\tcbz\tw1, 0x110
      abc5:\ttbz\tw2, #0x0, 0x114
      abc6:\ttbnz\tw2, #0x1, 0x118
      abc7:   b    0x11c,
      abc8:\t\u{2003}bl\u{2003}0x120
      xyz:\tb\t0x121
      abca:\tblr\t0x122
    _caller:
      100:\tmov\tx0, #0x0
      104:\tmov\tw1, #0x1
      108:\tbl\t0x124 ; symbol stub for: _dlopen
    _local:
      10c:\tb\t0x128
    _caller:
      100:\tnop
    """
    let full = LinkedProcessAssembly(listing)
    let sparse = LinkedProcessAssembly(listing, keeping: ["_caller"])
    #expect(sparse.incoming == full.incoming)
    #expect(sparse.incoming == Set(stride(from: UInt64(0x100), through: 0x128, by: 4)))
    #expect(sparse.functions.map(\.name) == ["_caller", "_caller"])
    #expect(sparse.functions.map(\.usesLoader) == [true, false])
    #expect(sparse.functions.map { $0.code.map(\.address) } == [[0x100, 0x104, 0x108], [0x100]])
}

@Test func linkedObjectIndexAuthenticatesMultilineSymbolsWithoutDroppingLoaderEvidence() throws {
    let listings = [
        "/a.o": "/a.o: external _entry\n",
        "/b.o": "/b.o: non-external l_.str.130.load(\n    pairingID: value,\n    _dlopen\n)\n/b.o: (undefined) _dlsym\n",
        "/c.o": "/c.o: external _exit\n",
        "/d.o": "/d.o: non-external l_.str.44.report(\n  value\n)\n"
    ]
    let paths = listings.keys.sorted()
    var queries: [[String]] = []
    let index = LinkedObjectIndex { inputs, _ in
        queries.append(inputs)
        return inputs.compactMap { listings[$0] }.joined()
    }
    let batch = try index.read(paths, toolchain: "T", files: listings.mapValues { _ in "sealed" },
                               at: FileManager.default.temporaryDirectory)
    #expect(queries == [paths, ["/b.o"], ["/d.o"]])
    for path in paths {
        let text = try #require(listings[path])
        var individual = LinkedObjectSymbols()
        for line in text.components(separatedBy: "\n") { individual.append(line) }
        #expect(batch.inventories[path] == individual)
    }
    #expect(batch.inventories["/b.o"]?.loaderReferences == ["    _dlopen", "/b.o: (undefined) _dlsym"])
}

@Test func linkedObjectIndexRejectsChangedMultilineInventory() {
    let index = LinkedObjectIndex { inputs, _ in
        inputs.count > 1 ? "/a.o: l_.str.42.start\n _dlopen\n/b.o: _b\n" : "/a.o: l_.str.42.start\n _safe\n"
    }
    #expect(throws: ImpactError.self) {
        _ = try index.read(["/a.o", "/b.o"], toolchain: "T", files: ["/a.o": "1", "/b.o": "2"],
                           at: FileManager.default.temporaryDirectory)
    }
}
