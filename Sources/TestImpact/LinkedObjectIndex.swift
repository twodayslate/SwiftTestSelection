// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Image-independent facts from one complete nm -arch arm64 -A -m listing.
/// Keep every loader reference (including duplicate or malformed imports).
/// Only name membership is relevant for interposition, so large unrelated
/// symbol records need not retain a full copy of their source paths.
struct LinkedObjectSymbols: Equatable {
    private(set) var definitions = Set<String>()
    private(set) var loaderReferences: [String] = []
    private(set) var runtimeImports: [String] = []

    var importsOpen: Bool {
        loaderReferences.contains { $0.contains("(undefined)") && LinkedImageText.symbol($0) == "_dlopen" }
    }

    mutating func append(_ line: String) {
        guard let name = LinkedImageText.symbol(line) else { return }
        if name == "_dlopen" || name == "_dlsym" { loaderReferences.append(line) }
        if line.contains("(undefined)") {
            if line.contains(":os_version_check.c.o:") { runtimeImports.append(line) }
        } else {
            definitions.insert(String(name))
        }
    }
}

/// Scoped to a single serial capture. The caller verifies all input digests
/// before reading and after inspection, including for hits. Publish new facts
/// only after the closing check. Loader resolution, caller ownership and SDK
/// interposition checks remain per image and per process.
final class LinkedObjectIndex {
    fileprivate struct Key: Hashable {
        let toolchain: String
        let path: String
        let digest: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            // nm -A prints the exact path bytes, including Unicode spelling.
            lhs.digest == rhs.digest && lhs.path.utf8.elementsEqual(rhs.path.utf8) &&
                lhs.toolchain.utf8.elementsEqual(rhs.toolchain.utf8)
        }
    }

    struct Batch {
        fileprivate var additions: [Key: LinkedObjectSymbols] = [:]
        fileprivate(set) var inventories: [String: LinkedObjectSymbols] = [:]
    }

    private var stored: [Key: LinkedObjectSymbols] = [:]
    private let query: ([String], URL) throws -> String

    init(query: @escaping ([String], URL) throws -> String = { paths, directory in
        try CommandRunner.run("xcrun", ["nm", "-arch", "arm64", "-A", "-m"] + paths,
                              at: directory, waitForTerminationSignal: true).text
    }) {
        self.query = query
    }

    func publish(_ batch: Batch) {
        stored.merge(batch.additions) { old, _ in old }
    }

    func read(_ paths: [String], toolchain: String, files: [String: String], at directory: URL) throws -> Batch {
        var batch = Batch()
        var pending: [Key] = [], bytes = 0
        func flush() throws {
            guard !pending.isEmpty else { return }
            let listing = try query(pending.map(\.path), directory)
            // nm emits each input's symbols contiguously in operand order,
            // with path: or path:member: on every record. Accept no absent,
            // unexpected or out-of-order inventory, even on exit status zero.
            var index = 0, prefix = Array((pending[0].path + ":").utf8)
            var seen = false, symbols = LinkedObjectSymbols()
            try LinkedImageText.lines(listing) { line in
                guard !line.isEmpty else { return }
                if !line.starts(with: prefix) {
                    guard seen, index + 1 < pending.count else {
                        throw ImpactError("Unexpected object symbol inventory for " + pending[index].path)
                    }
                    batch.additions[pending[index]] = symbols
                    index += 1
                    prefix = Array((pending[index].path + ":").utf8)
                    guard line.starts(with: prefix) else {
                        throw ImpactError("Missing or mismatched object symbol inventory for " + pending[index].path)
                    }
                    symbols = LinkedObjectSymbols()
                }
                guard line.dropFirst(prefix.count).contains(where: { $0 != 32 && $0 != 9 }) else {
                    throw ImpactError("Empty object symbol inventory for " + pending[index].path)
                }
                seen = true
                symbols.append(String(decoding: line, as: UTF8.self))
            }
            guard seen, index + 1 == pending.count else {
                throw ImpactError("Missing object symbol inventory for " + pending[seen ? index + 1 : index].path)
            }
            batch.additions[pending[index]] = symbols
            pending.removeAll(keepingCapacity: true)
            bytes = 0
        }

        for path in paths {
            guard path.hasPrefix("/"), !path.utf8.contains(10), !path.utf8.contains(13), let digest = files[path] else {
                throw ImpactError("Missing or malformed sealed object path " + path)
            }
            let key = Key(toolchain: toolchain, path: path, digest: digest)
            if let symbols = stored[key] {
                batch.inventories[path] = symbols
                continue
            }
            // Leave room for the environment and bound the output per command.
            // A colon in a path is ambiguous with an archive member separator.
            let single = path.contains(":")
            if single || pending.count == 32 || bytes + path.utf8.count + 1 > 65_536 { try flush() }
            pending.append(key)
            bytes += path.utf8.count + 1
            if single { try flush() }
        }
        try flush()
        for (key, symbols) in batch.additions { batch.inventories[key.path] = symbols }
        return batch
    }
}
