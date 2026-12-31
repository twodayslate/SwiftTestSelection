// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Opportunistic, in-process only. An atomic frontend receipt is a scheduling
/// hint, never authority to admit a primary. CapturedSIL still authenticates
/// the entire sealed build, every source, the driver inventory and SIL bytes.
final class BuildSILSummaries: @unchecked Sendable {
    private struct Entry {
        let module: String
        let digest: String
        let paths: [String: String]
        let fragment: SILModule
    }
    private let root: URL
    private let lock = NSLock()
    private let stop = DispatchSemaphore(value: 0)
    private let group = DispatchGroup()
    // One producer, joined before the first consumer. Bound both sparse,
    // verbose SIL and dense generated function tables. Never persist summaries.
    private var entries: [String: Entry] = [:]
    private var remainingBytes: Int
    private var remainingFunctions = 180_000
    private var hits = 0
    private var submitted = 0
    private var parsingSeconds = 0.0

    init(source: URL, byteLimit: Int = 1536 * 1024 * 1024) {
        root = source.standardizedFileURL.resolvingSymlinksInPath()
        remainingBytes = byteLimit
    }

    func start(session: URL, didPrepare: @escaping @Sendable (URL) -> Void = { _ in }) {
        DispatchQueue.global(qos: .utility).async(group: group) { [self] in
            var visited = Set<String>()
            while stop.wait(timeout: .now() + .milliseconds(400)) == .timedOut {
                guard remainingBytes > 0, remainingFunctions > 0, entries.count < 4096 else { return }
                // The helper creates the session *after* this producer starts.
                // Foundation resolves /private/tmp to /tmp only for existing
                // files. Resolve the live session exactly as CapturedSIL.load
                // does, while still rejecting redirected job directories.
                guard FileManager.default.fileExists(atPath: session.path) else { continue }
                let directory = session.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("wrapper/capture")
                guard let jobs = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { continue }
                for name in jobs.sorted() where !visited.contains(name) && UUID(uuidString: name) != nil {
                    if stop.wait(timeout: .now()) == .success { return }
                    let job = directory.appendingPathComponent(name)
                    let manifest = job.appendingPathComponent("manifest.json")
                    guard manifest.resolvingSymlinksInPath().path == manifest.path,
                          let info = try? manifest.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                          info.isRegularFile == true, let size = info.fileSize, size <= 16 * 1024 * 1024,
                          let data = try? Data(contentsOf: manifest),
                          let receipt = try? JSONDecoder().decode(CapturedSIL.Job.self, from: data),
                          receipt.status == "complete", let i = receipt.arguments.firstIndex(of: "-module-name"),
                          i + 1 < receipt.arguments.count else { continue }
                    visited.insert(name)
                    for file in receipt.silFiles where file.hasSuffix(".sil") && file == (file as NSString).lastPathComponent {
                        if stop.wait(timeout: .now()) == .success { return }
                        guard let digest = receipt.silSHA256[file] else { continue }
                        withSILAutoreleasePool {
                            let primary = job.appendingPathComponent(file)
                            prepare(primary, module: receipt.arguments[i + 1], digest: digest)
                            if entries[primary.path] != nil { didPrepare(primary) }
                        }
                    }
                }
            }
        }
    }

    func finish() {
        stop.signal()
        group.wait()
    }

    func prepare(_ file: URL, module: String, digest: String) {
        #if canImport(CryptoKit)
        guard entries.count < 4096, remainingFunctions > 0, file.resolvingSymlinksInPath().path == file.path,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize,
              (1...24 * 1024 * 1024).contains(size), size <= remainingBytes else { return }
        let start = Date()
        defer { parsingSeconds += Date().timeIntervalSince(start) }
        var hash = SHA256(), read = 0
        guard let (fragment, paths) = try? SILParser.summarize(file: file, module: module, sourceRoot: root, observe: { chunk in
            guard chunk.count <= size - read else { throw ImpactError("Growing primary") }
            read += chunk.count
            hash.update(data: chunk)
        }), read == size, XcodeGraphCache.hex(hash.finalize()) == digest,
              !fragment.functions.isEmpty, fragment.functions.count <= remainingFunctions else { return }
        remainingBytes -= size
        remainingFunctions -= fragment.functions.count
        submitted += 1
        entries[file.path] = Entry(module: module, digest: digest, paths: paths, fragment: fragment)
        #endif
    }

    // Called after the post-build seal and the per-file digest check. Generated
    // paths and symlink targets may have changed while other jobs compiled.
    func take(_ file: URL, module: String, sourceRoot: URL, digest: String) -> SILModule? {
        guard let entry = lock.withLock({ entries.removeValue(forKey: file.path) }),
              entry.module.utf8.elementsEqual(module.utf8), entry.digest == digest,
              root.path.utf8.elementsEqual(sourceRoot.standardizedFileURL.resolvingSymlinksInPath().path.utf8),
              entry.paths.allSatisfy({ raw, relative in
                  SILParser.relativePath(raw, root: root.path + "/").utf8.elementsEqual(relative.utf8)
              }) else { return nil }
        lock.withLock { hits += 1 }
        return entry.fragment
    }

    var report: String {
        lock.withLock {
            "Build-time SIL summaries: reused \(hits)/\(submitted) prepared primaries, " +
            String(format: "%.2f s of background parsing", parsingSeconds)
        }
    }
}
