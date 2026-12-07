// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Consumer-reviewed access boundary, sealed by the same helper as the SIL.
/// This is an explicit contract, not a claim that arbitrary plugins are pure.
struct CapturedMacroInputs: Decodable, Sendable {
    static let contractName = ".swift-test-selection-macro-inputs.json"
    var version: Int
    var contract: String
    var files: [String: String]
    var packages: [String: String]
    var modules: [String: String]

    private static func canonical(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Xcode and the frontend can spell the same sealed root as /tmp and
    /// /private/tmp. Resolve that root alias, but reject binary/resource
    /// symlinks underneath it rather than following them into unknown inputs.
    private static func boundedProduct(_ file: URL, root: String) throws -> Bool {
        var current = file
        while current.path != "/" {
            if canonical(current.path) == root { return true }
            guard try current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return false }
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { return false }
            current = parent
        }
        return false
    }

    func validate(root: URL, derived: URL) throws {
        guard version == 1, let sourceRoot = Self.canonical(root.path), contract == sourceRoot + "/" + Self.contractName,
              files[contract] != nil, !packages.isEmpty, !modules.isEmpty,
              let declaration = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: contract))) as? [String: Any],
              let pins = declaration["packages"] as? [String: String], Set(pins.keys) == Set(packages.keys),
              let plugins = declaration["plugins"] as? [[String: String]], plugins.count == modules.count,
              plugins.allSatisfy({ $0["access"] == "syntax-and-declared-files" && $0["module"].flatMap { modules[$0] } == $0["package"] }) else {
            throw ImpactError("Missing or stale macro plugin input contract: \(contract)")
        }
        for (path, hash) in files {
            let url = URL(fileURLWithPath: path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, Self.canonical(path) == path,
                  try ArtifactFiles.digest(url) == hash else {
                throw ImpactError("Macro plugin package/resource input changed or is a symlink: \(path)")
            }
        }
        for (package, path) in packages {
            let expected = Self.canonical(derived.path).map { $0 + "/SourcePackages/checkouts/" + package }
            let url = URL(fileURLWithPath: path)
            guard path == expected, Self.canonical(path) == path,
                  let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                throw ImpactError("Unbounded macro package checkout: \(package): \(path)")
            }
            var paths = Set<String>()
            while let file = enumerator.nextObject() as? URL {
                if file.lastPathComponent == ".git" { enumerator.skipDescendants(); continue }
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw ImpactError("Unbounded macro package symlink: \(package): \(file.path)") }
                if values.isRegularFile == true { paths.insert(file.path) }
            }
            let expectedPaths = Set(files.keys.filter { $0.hasPrefix(path + "/") })
            guard !paths.isEmpty, paths == expectedPaths else {
                let difference = paths.symmetricDifference(expectedPaths).sorted().first ?? path
                throw ImpactError("Macro package resource inventory changed: \(package): \(difference)")
            }
        }
    }

    func authenticate(executable operand: String, consumer: String, inputDirectory: URL, capture: CapturedSIL) throws -> (String, String) {
        guard let separator = operand.lastIndex(of: "#") else {
            throw ImpactError("Module \(consumer): macro plugin executable lacks its #module boundary: \(operand)")
        }
        let path = URL(fileURLWithPath: String(operand[..<separator]), relativeTo: inputDirectory).absoluteURL
        let module = String(operand[operand.index(after: separator)...])
        func failure(_ reason: String) -> ImpactError { ImpactError("Module \(consumer): macro plugin \(module) (\(path.path)): \(reason)") }
        guard let package = modules[module], let packageRoot = packages[package] else {
            throw failure("missing explicit syntax-and-declared-files contract for its package/resource reads")
        }
        guard let seal = capture.buildSeal, let productRoot = Self.canonical(seal.productsDirectory.path),
              let binary = Self.canonical(path.path), binary.hasPrefix(productRoot + "/"),
              try Self.boundedProduct(path, root: productRoot),
              let hash = capture.pluginBinaries[binary],
              seal.products[String(binary.dropFirst(productRoot.count + 1))] == hash,
              try ArtifactFiles.digest(path) == hash else {
            throw failure("missing, stale or unbounded loaded binary evidence in the captured products")
        }
        guard capture.modules[module] != nil, let sources = capture.moduleSources[module], !sources.isEmpty,
              sources.allSatisfy({ $0.hasPrefix(packageRoot + "/") && files[$0] == capture.fingerprints[$0] }) else {
            throw failure("missing complete compiler source evidence under pinned package \(package)")
        }
        return (binary, hash)
    }
}
