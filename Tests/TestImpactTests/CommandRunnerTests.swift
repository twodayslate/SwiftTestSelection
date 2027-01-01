// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func shortLivedCommandPreservesExecutableSpellingAndArguments() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
    let nested = root.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let tool = root.appendingPathComponent("binary with spaces")
    try Data("#!/bin/sh\nprintf '%s\\n' \"$0\" \"$@\"\ncat\n".utf8).write(to: tool)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    let link = root.appendingPathComponent("linked tool")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
    let args = ["-flag", "a b", "$HOME", ""]
    for executable in [tool.path, link.path, nested.path + "/../linked tool", "./linked tool"] {
        let response = try CommandRunner.run(executable, args, at: root, input: Data("stdin".utf8),
            waitForTerminationSignal: true)
        #expect(response.text == ([executable] + args + ["stdin"]).joined(separator: "\n"))
    }
    let viaPath = try CommandRunner.run("cat", [], at: root, input: Data("stdin".utf8), waitForTerminationSignal: true)
    #expect(viaPath.text == "stdin")
    let missing = try CommandRunner.run(root.appendingPathComponent("missing").path, [], at: root, allowFailure: true,
        waitForTerminationSignal: true)
    #expect(missing.status != 0 && !missing.stderr.isEmpty)
}
