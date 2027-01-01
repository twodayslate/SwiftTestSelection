// SPDX-FileCopyrightText: 2027 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
#if os(macOS)
import Darwin
#endif

/// Run the captured toolchain's read commands without creating a diagnostics
/// file per object. Keep diagnostics separate from arbitrary binary output.
/// No objects or action-cache results are cached by the launcher.
enum CASReadCommand {
    static func run(_ tool: String, _ arguments: [String], at directory: URL) throws -> CommandOutput {
        #if os(macOS)
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: tool, isDirectory: false)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        // A child can fill either pipe first. Close both read ends before
        // waiting on a failed read so the child cannot block on a full pipe.
        let streams = Result { try drain(output.fileHandleForReading, errors.fileHandleForReading) }
        done.wait()
        let (bytes, diagnostics) = try streams.get()
        let result = CommandOutput(status: process.terminationStatus, stdout: bytes, stderr: diagnostics)
        guard process.terminationReason == .exit, result.status == 0 else {
            let detail = String(decoding: diagnostics + bytes, as: UTF8.self)
            let action = arguments.dropFirst().first ?? ""
            throw ImpactError("\(tool) \(action) failed (\(result.status)):\n\(detail.suffix(8000))")
        }
        return result
        #else
        return try CommandRunner.run(tool, arguments, at: directory, waitForTerminationSignal: true)
        #endif
    }

    #if os(macOS)
    private static func drain(_ output: FileHandle, _ errors: FileHandle) throws -> (Data, Data) {
        defer { try? output.close(); try? errors.close() }
        var streams = [output, errors].map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var bytes = [Data(), Data()]
        let capacity = 16 * 1024
        var buffer = [UInt8](repeating: 0, count: capacity)
        while streams[0].fd >= 0 || streams[1].fd >= 0 {
            if poll(&streams, 2, -1) < 0 {
                if errno == EINTR { continue }
                throw ImpactError("Cannot poll compiler CAS output")
            }
            for i in streams.indices where streams[i].revents != 0 {
                // POLLHUP can arrive with unread bytes. Only EOF retires a pipe.
                let count = Darwin.read(streams[i].fd, &buffer, capacity)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw ImpactError("Cannot read compiler CAS output")
                }
                if count == 0 { streams[i].fd = -1 }
                else { bytes[i].append(buffer, count: count) }
            }
        }
        return (bytes[0], bytes[1])
    }
    #endif
}
