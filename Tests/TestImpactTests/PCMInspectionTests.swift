// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private struct PCMInspectionFixture {
    let folder: URL
    var compiler: String { folder.appendingPathComponent("swiftc").path }
    var clang: URL { folder.appendingPathComponent("clang") }
    var a: String { folder.appendingPathComponent("A module.pcm").path }
    var b: String { folder.appendingPathComponent("B.pcm").path }
    var inventory: [String: String] { [a: "first", b: "second"] }

    init(multi: String) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let driver = #"""
        #!/bin/sh
        [ "$1 $2 $3" = "-module-file-info -x pcm" ] || exit 1
        shift 3
        emit() {
            echo "Information for module file '$1':"
            echo "  Module name: $2"
            echo "  Input file: /SDK/header.h"
            echo "    VFS overlay files:"
        }
        if [ "$#" -eq 1 ]; then
            emit "$1" Single
            exit 0
        fi
        \#(multi)
        """#
        try Data(driver.utf8).write(to: clang)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clang.path)
    }
}

@Test func pcmInspectionReusesOnlyEntireDriverInventories() throws {
    let f = try PCMInspectionFixture(multi: #"emit "$1" A; emit "$2" B"#)
    defer { try? FileManager.default.removeItem(at: f.folder) }
    var index = PCMInspections()
    let modules = try index.read(compiler: f.compiler, inventory: f.inventory, workers: 1)
    #expect(modules[f.a]?.name == "A")
    #expect(modules[f.b]?.name == "B")
    let changed = try index.read(compiler: f.compiler, inventory: [f.a: "first", f.b: "changed"], workers: 1)
    #expect(changed[f.a]?.name == "A")
    #expect(index.reused == 0)
    let prior = try index.read(compiler: f.compiler, inventory: f.inventory, workers: 1)
    #expect(prior[f.b]?.name == "B")
    #expect(index.reused == 2)
    #expect(index.batches == 2)
    let subset = try index.read(compiler: f.compiler, inventory: [f.a: "first"], workers: 1)
    #expect(subset[f.a]?.name == "Single")
    #expect(index.isolated == 1)
    let alternate = try PCMInspectionFixture(multi: #"emit "$1" X; emit "$2" Y"#)
    defer { try? FileManager.default.removeItem(at: alternate.folder) }
    let another = try index.read(compiler: alternate.compiler, inventory: f.inventory, workers: 1)
    #expect(another[f.a]?.name == "X")
    #expect(index.reused == 2)
    try index.verifyInspectors()
    try Data("#!/bin/sh\nexit 1\n".utf8).write(to: f.clang)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.clang.path)
    #expect(throws: ImpactError.self) { try index.verifyInspectors() }
}

@Test(arguments: [
    #"emit "$1" A"#,
    #"emit "$2" B; emit "$1" A"#,
    #"emit "$1" A; emit "$1" A; emit "$2" B"#,
    #"emit "$1" A; emit "$2" B; echo "      unchecked overlay""#,
    #"emit "$1" A; emit "$2" B; exit 1"#,
    #"emit "$1" A; emit "$2" B; echo diagnostic >&2"#
])
func pcmInspectionRechecksAmbiguousBatchesIndividually(_ multi: String) throws {
    let f = try PCMInspectionFixture(multi: multi)
    defer { try? FileManager.default.removeItem(at: f.folder) }
    var index = PCMInspections()
    let modules = try index.read(compiler: f.compiler, inventory: f.inventory, workers: 1)
    #expect(modules[f.a]?.name == "Single")
    #expect(modules[f.b]?.name == "Single")
    #expect(index.batches == 1)
    #expect(index.isolated == 2)
    try index.verifyInspectors()
    try FileManager.default.moveItem(at: f.clang, to: f.folder.appendingPathComponent("changed"))
    #expect(throws: ImpactError.self) { try index.read(compiler: f.compiler, inventory: f.inventory, workers: 1) }
}
