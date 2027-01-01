// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

public struct ImpactError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

struct CommandOutput {
    var status: Int32
    var stdout: Data
    var stderr: Data
    var text: String { String(decoding: stdout, as: UTF8.self) }
}

/// Uses argument arrays and file-backed diagnostics. A verbose listing can
/// opt into a single pipe drained synchronously before waiting for exit.
enum CommandRunner {
    static func run(
        _ executable: String, _ arguments: [String], at directory: URL,
        input: Data? = nil, allowFailure: Bool = false, combinedLog: URL? = nil, waitForTerminationSignal: Bool = false,
        streamOutput: Bool = false
    ) throws -> CommandOutput {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent("swift-test-impact-process-\(UUID().uuidString)")
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporary) }
        // An optional caller-owned log is opened before launch. Both streams
        // share one file offset, so failures and process interruption leave the
        // complete output on disk without depending on a final copy operation.
        let outURL = combinedLog ?? temporary.appendingPathComponent("stdout")
        let errURL = temporary.appendingPathComponent("stderr")
        let inURL = temporary.appendingPathComponent("stdin")
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)
        try (input ?? Data()).write(to: inURL)
        let out = try FileHandle(forWritingTo: outURL)
        let err = try combinedLog == nil ? FileHandle(forWritingTo: errURL) : out
        let stdin = try FileHandle(forReadingFrom: inURL)
        defer { try? out.close(); if combinedLog == nil { try? err.close() }; try? stdin.close() }

        let process = Process()
        // CAS verification can launch thousands of short commands. A
        // resolved executable needs no second exec through env. Keep env
        // for PATH searches and its existing handling of missing tools.
        // Preserve the original spelling, including executable symlinks.
        if waitForTerminationSignal, executable.hasPrefix("/"), !executable.contains("="),
           fm.isExecutableFile(atPath: executable),
           (executable as NSString).standardizingPath.utf8.elementsEqual(executable.utf8) {
            process.executableURL = URL(fileURLWithPath: executable, isDirectory: false)
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [executable] + arguments
        }
        process.currentDirectoryURL = directory
        // llvm-objdump writes each instruction in many small unbuffered
        // writes. Coalesce them in memory instead of writing to disk and
        // reading the entire file back. Never split a caller-owned log.
        let pipe = streamOutput && combinedLog == nil ? Pipe() : nil
        if let pipe { process.standardOutput = pipe }
        else { process.standardOutput = out }
        process.standardError = err
        process.standardInput = stdin
        // Hundreds of short-lived CAS reads otherwise each pay the main
        // run loop polling interval. Both outputs are file backed for CAS.
        var streamed: Data?
        if let pipe {
            try process.run()
            let reader = pipe.fileHandleForReading
            defer {
                try? reader.close()
                process.waitUntilExit()
            }
            streamed = try reader.readToEnd() ?? Data()
        } else if waitForTerminationSignal {
            let completed = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in completed.signal() }
            try process.run()
            completed.wait()
        } else {
            try process.run()
            process.waitUntilExit()
        }
        let result = CommandOutput(
            status: process.terminationStatus, stdout: try streamed ?? Data(contentsOf: outURL), stderr: combinedLog == nil ? try Data(contentsOf: errURL) : Data()
        )
        if result.status != 0 && !allowFailure {
            let diagnostics = String(decoding: result.stderr + result.stdout, as: UTF8.self)
            let location = combinedLog.map { "\nFull build log: \($0.path)" } ?? ""
            throw ImpactError("\(executable) \(arguments.first ?? "") failed (\(result.status)):\n\(diagnostics.suffix(8000))\(location)")
        }
        return result
    }
}
