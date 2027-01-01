// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Per binding capture. Clang opens relative PCM imports from its working
/// directory, so even an unchanged module must be re-inspected if *any* path
/// or digest in its inventory changes. Retain a bounded number of complete
/// inventories so alternating driver jobs can reuse their own earlier reads.
struct PCMInspections {
    private struct Inventory {
        let compiler: Data
        let digest: String
        let modules: [String: Module]
    }

    private struct Inspector {
        let file: URL
        let resolved: Data
        let digest: String

        func validatePath() throws {
            guard FileManager.default.isExecutableFile(atPath: file.path),
                  Data(file.resolvingSymlinksInPath().path.utf8) == resolved else {
                throw ImpactError("Missing or redirected Clang inspector: " + file.path)
            }
        }
    }

    private var inspectors: [Data: Inspector] = [:]
    private var inventories: [Inventory] = []
    private(set) var requested = 0
    private(set) var reused = 0
    private(set) var batches = 0
    private(set) var isolated = 0

    /// The caller rechecks the executable bytes before publishing evidence.
    /// A seal belongs only to this importer, never to a later verification.
    func verifyInspectors() throws {
        for tool in inspectors.values {
            try tool.validatePath()
            guard try ArtifactFiles.digest(tool.file) == tool.digest else {
                throw ImpactError("Clang inspector changed: " + tool.file.path)
            }
        }
    }

    mutating func read(compiler: String, inventory: [String: String], workers: Int) throws -> [String: Module] {
        guard !inventory.isEmpty else { return [:] }
        requested += inventory.count
        let key = Data(compiler.utf8)
        let file = URL(fileURLWithPath: compiler).deletingLastPathComponent().appendingPathComponent("clang")
        if let tool = inspectors[key] {
            try tool.validatePath()
        } else {
            let tool = Inspector(file: file, resolved: Data(file.resolvingSymlinksInPath().path.utf8), digest: try ArtifactFiles.digest(file))
            try tool.validatePath()
            inspectors[key] = tool
        }
        let digest = try XcodeGraphCache.key(inventory)
        if let prior = inventories.first(where: { $0.compiler == key && $0.digest == digest }) {
            reused += inventory.count
            return prior.modules
        }

        let paths = inventory.keys.sorted()
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("clang-inventory-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for path in paths {
            let basename = URL(fileURLWithPath: path).lastPathComponent
            try FileManager.default.createSymbolicLink(atPath: staging.appendingPathComponent(basename).path, withDestinationPath: path)
        }
        // Keep the normal Clang driver and its per-input frontend jobs. Limit
        // both output size and argument bytes while feeding all available workers.
        let width = min(max(1, workers), 8)
        let size = min(6, (paths.count + width - 1) / width)
        let groups = stride(from: 0, to: paths.count, by: size).map { Array(paths[$0..<min($0 + size, paths.count)]) }
        let results = try BoundedWork.map(groups, workers: workers) { group in
            try Self.inspect(group, executable: file.path, directory: staging)
        }
        var modules: [String: Module] = [:]
        for (group, result) in zip(groups, results) {
            if group.count > 1 { batches += 1 }
            if result.isolated { isolated += group.count }
            for (path, module) in zip(group, result.modules) { modules[path] = module }
        }
        if inventories.count == 8 { inventories.removeFirst() }
        inventories.append(Inventory(compiler: key, digest: digest, modules: modules))
        return modules
    }

    private static func inspect(_ paths: [String], executable: String, directory: URL) throws -> (modules: [Module], isolated: Bool) {
        func run(_ paths: [String]) throws -> CommandOutput {
            try CommandRunner.run(executable, ["-module-file-info", "-x", "pcm"] + paths,
                                  at: directory, allowFailure: true, waitForTerminationSignal: true)
        }
        if paths.count > 1, let output = try? run(paths), output.status == 0, output.stderr.isEmpty,
           let modules = split(output.stdout, paths: paths) {
            return (modules, false)
        }
        // Preserve the original refusal and diagnostic for failed, incomplete,
        // ambiguous or unsupported batches. Never publish a partial listing.
        return (try paths.map { path in
            let output = try run([path])
            guard output.status == 0 else {
                throw ImpactError("PCM \(path): " + String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return try Module.parse(output.text, path: path)
        }, true)
    }

    private static func split(_ data: Data, paths: [String]) -> [Module]? {
        let separator = Data("\nInformation for module file '".utf8)
        var start = data.startIndex, modules: [Module] = []
        for path in paths {
            let end = data.range(of: separator, in: start..<data.endIndex)?.lowerBound ?? data.endIndex
            let bytes = data[start..<end]
            guard bytes.starts(with: "Information for module file '\(path)':\n".utf8),
                  let text = String(data: bytes, encoding: .utf8),
                  let module = try? Module.parse(text, path: path) else { return nil }
            modules.append(module)
            start = end == data.endIndex ? end : end + 1
        }
        return start == data.endIndex ? modules : nil
    }

    struct Module {
        var name = ""
        var map = ""
        var headers = Set<String>()
        var imports: [(String, String)] = []

        static func parse(_ text: String, path: String) throws -> Self {
            var result = Self(), overlays = false, heading = false
            for line in text.components(separatedBy: "\n") {
                if overlays && line.hasPrefix("      ") { throw ImpactError("PCM \(path): unverified VFS overlay \(line)") }
                if line.hasPrefix("Information for module file '") {
                    guard !heading, line == "Information for module file '\(path)':" else { throw ImpactError("PCM heading mismatch: " + path) }
                    heading = true
                } else if line.hasPrefix("  Module name: ") { result.name = String(line.dropFirst("  Module name: ".count)) }
                else if line.hasPrefix("  Module map file: ") { result.map = String(line.dropFirst("  Module map file: ".count)) }
                else if line.hasPrefix("  Input file: ") {
                    var input = String(line.dropFirst("  Input file: ".count))
                    if input.hasSuffix(" [System]") { input.removeLast(" [System]".count) }
                    guard input.hasPrefix("/") else { throw ImpactError("PCM \(path): relative input \(input)") }
                    result.headers.insert(input)
                } else if line.hasPrefix("  Imports module '") {
                    guard let split = line.range(of: "': ") else { throw ImpactError("Malformed PCM import: " + line) }
                    result.imports.append((String(line.dropFirst("  Imports module '".count).prefix(upTo: split.lowerBound)), String(line[split.upperBound...])))
                }
                if line == "    VFS overlay files:" { overlays = true }
            }
            guard heading, overlays, !result.name.isEmpty, !result.headers.isEmpty else {
                throw ImpactError("Incomplete PCM input coverage or overlay inventory: " + path)
            }
            return result
        }
    }
}
