// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A bounded, unchanged source-control package closure. Arbitrary project headers
/// and generated native source do not qualify for this proof.
final class PackageClangInputs {
    struct Evidence: Codable, Sendable {
        var files: [String: String] = [:]
        var inventories: [String: String] = [:]

        func validationFailure() -> String? {
            for (path, digest) in files.sorted(by: { $0.key < $1.key }) {
                guard PackageClangInputs.regular(path), (try? ArtifactFiles.digest(URL(fileURLWithPath: path))) == digest else {
                    return "Package Clang input changed or became a symlink: " + path
                }
            }
            for (path, digest) in inventories.sorted(by: { $0.key < $1.key }) {
                guard let inventory = try? PackageClangInputs.inventory(URL(fileURLWithPath: path)),
                      (try? XcodeGraphCache.key(inventory)) == digest else { return "Package Clang inventory changed: " + path }
            }
            return nil
        }
    }
    private let source: URL
    private let derived: URL
    private let log: String?
    private let seal: CapturedSIL.PackageClangSeal?
    private let sealedFiles: [String: String]
    private var packages = Set<String>()
    private var maps: Set<String> = []
    private var headerQueries: [String: [String]] = [:]
    private(set) var searchRoots: Set<String> = []
    private(set) var evidence = Evidence()
    private func logical(_ path: String) -> String { XcodeResourceInputs.path(path, relativeTo: "") ?? path }
    private func containsFile(_ path: String) -> Bool { evidence.files.keys.contains { logical($0) == logical(path) } }

    init(source: URL, derived: URL, log: String?, seal: CapturedSIL.PackageClangSeal?) {
        self.source = source
        self.derived = derived
        self.log = log
        self.seal = seal
        var normalized: [String: String] = [:]
        for (path, digest) in seal?.files ?? [:] {
            let key = XcodeResourceInputs.path(path, relativeTo: "") ?? path
            if let old = normalized[key], old != digest { normalized[key] = "ambiguous" }
            else { normalized[key] = digest }
        }
        sealedFiles = normalized
    }

    func maps(arguments: [String], imports: [[String: Any]]) throws -> Set<String> {
        var candidates = Set(imports.compactMap { $0["clangModuleMapPath"] as? String })
        let args = arguments.filter { !["-Xcc", "-Xfrontend"].contains($0) }
        for i in args.indices {
            if args[i].hasPrefix("-fmodule-map-file=") { candidates.insert(String(args[i].dropFirst("-fmodule-map-file=".count))) }
            if args[i] == "-fmodule-map-file" {
                guard i + 1 < args.count else { throw ImpactError("Missing module map operand") }
                candidates.insert(args[i + 1])
            }
        }
        for path in candidates.sorted() {
            let prefix = logical(derived.path) + "/SourcePackages/checkouts/"
            let generated = logical(derived.path) + "/Build/Intermediates.noindex/"
            if logical(path).hasPrefix(prefix) || logical(path).hasPrefix(generated) {
                try authenticateMap(path)
            }
        }
        return maps.intersection(candidates)
    }

    func header(_ path: String) throws -> Bool {
        if maps.contains(where: { logical($0) == logical(path) }) { return true }
        guard logical(path).hasPrefix(logical(derived.path) + "/SourcePackages/checkouts/") else { return false }
        try authenticatePackage(containing: path)
        guard containsFile(path), Self.regular(path) else { return false }
        var text = try String(contentsOfFile: path, encoding: .utf8)
            .replacingOccurrences(of: "\\\r\n", with: "").replacingOccurrences(of: "\\\n", with: "").replacingOccurrences(of: "\\\r", with: "")
        guard !text.contains("??"), !text.contains("R\"") else { throw ImpactError("Unsupported package header lexing: " + path) }
        // Comments are preprocessing whitespace. Preserve quoted tokens so a
        // comment marker in a string cannot hide a subsequent directive.
        let lexical = try NSRegularExpression(pattern: #"\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|/\*[\s\S]*?\*/|//[^\r\n]*"#)
        for match in lexical.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let range = Range(match.range, in: text)!
            let token = text[range]
            if token.hasPrefix("/*") || token.hasPrefix("//") { text.replaceSubrange(range, with: token.map { $0.isNewline ? $0 : " " }) }
        }
        // Token pasting and computed pragmas can hide a file-reading construct
        // from this deliberately bounded lexical audit.
        guard text.range(of: #"(?m)^\s*(?:#|%:)\s*(embed|include_next)\b|__has_(embed|include_next)|\.incbin|##|%:%:|\b(__asm__|__asm|asm|_Pragma|__pragma|include_alias)\b"#, options: .regularExpression) == nil else {
            throw ImpactError("Unsupported transitive package header read: " + path)
        }
        let tokens = try NSRegularExpression(pattern: #"\b__has_include\b"#)
        let literals = try NSRegularExpression(pattern: #"\b__has_include\s*\(\s*<([^>\r\n]+)>\s*\)"#)
        let range = NSRange(text.startIndex..., in: text)
        let queries = literals.matches(in: text, range: range)
        guard tokens.numberOfMatches(in: text, range: range) == queries.count else {
            throw ImpactError("Unsupported package header existence probe: " + path)
        }
        headerQueries[path] = queries.map { String(text[Range($0.range(at: 1), in: text)!]) }
        return true
    }

    /// UIKitNavigationShim uses two positive platform-header probes. Require
    /// the selected SDK's actual header in the inspected transitive closure;
    /// missing, package-relative and macro-computed probes remain unaccounted.
    func validateHeaderQueries(headers: Set<String>, arguments: [String]) throws {
        let active = headerQueries.filter { headers.contains($0.key) && !$0.value.isEmpty }
        guard !active.isEmpty else { return }
        let flags = arguments.filter { !["-Xcc", "-Xfrontend"].contains($0) }
        guard let index = arguments.firstIndex(of: "-sdk"), index + 1 < arguments.count,
              !flags.contains(where: { ["-nostdinc", "-nostdsysteminc", "-nobuiltininc", "-isysroot", "--sysroot", "-resource-dir"].contains(where: $0.hasPrefix) }) else {
            throw ImpactError("Unsupported search override for package header existence probe: " + active.keys.sorted()[0])
        }
        let sdk = URL(fileURLWithPath: arguments[index + 1]).resolvingSymlinksInPath().path
        let observed = Set(headers.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        for (file, queries) in active.sorted(by: { $0.key < $1.key }) {
            for query in queries {
                let relative: String
                switch query {
                case "TargetConditionals.h": relative = "usr/include/TargetConditionals.h"
                case "UIKit/UIKit.h": relative = "System/Library/Frameworks/UIKit.framework/Headers/UIKit.h"
                default: throw ImpactError("Unaccounted package header existence probe \(query): " + file)
                }
                let input = URL(fileURLWithPath: sdk).appendingPathComponent(relative)
                guard observed.contains(input.resolvingSymlinksInPath().path), Self.regular(input.path) else {
                    throw ImpactError("Unaccounted package header existence probe \(query), missing SDK input \(input.path): " + file)
                }
            }
        }
    }

    private func authenticateMap(_ path: String) throws {
        if maps.contains(path) { return }
        guard Self.regular(path), let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw ImpactError("Missing or symlinked package module map: " + path)
        }
        // Deliberately small module-map grammar: no extern modules, excluded or
        // textual headers, inferred submodules, configuration macros or directives.
        let pattern = #"\A\s*module\s+([A-Za-z_][A-Za-z_0-9]*)\s*\{\s*((?:(?:header|umbrella)\s+\"[^\"\\\r\n]+\"\s*)+)(?:export\s+\*\s*)?\}\s*\z"#
        let regex = try NSRegularExpression(pattern: pattern)
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let nameRange = Range(match.range(at: 1), in: text), let bodyRange = Range(match.range(at: 2), in: text) else {
            throw ImpactError("Unsupported package module map directives: " + path)
        }
        let name = String(text[nameRange]), body = String(text[bodyRange])
        let entries = try NSRegularExpression(pattern: #"(header|umbrella)\s+\"([^\"]+)\""#)
        var packageRoots = Set<String>()
        for entry in entries.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            let kind = String(body[Range(entry.range(at: 1), in: body)!])
            let operand = String(body[Range(entry.range(at: 2), in: body)!])
            guard !operand.split(separator: "/").contains("..") else { throw ImpactError("Unbounded package map input: " + operand) }
            let file = operand.hasPrefix("/") ? URL(fileURLWithPath: operand) : URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(operand)
            let package = try authenticatePackage(containing: file.path)
            packageRoots.insert(package)
            if kind == "header" {
                guard containsFile(file.path) else { throw ImpactError("Untracked package map header: " + file.path) }
            } else {
                let members = evidence.files.keys.filter { logical($0).hasPrefix(logical(file.path) + "/") }
                guard !members.isEmpty else { throw ImpactError("Empty or unverified package umbrella: " + file.path) }
                searchRoots.insert(file.path + "/")
            }
            searchRoots.insert(file.deletingLastPathComponent().path + "/")
        }
        guard packageRoots.count == 1 else { throw ImpactError("Ambiguous package module map: " + path) }
        if logical(path).hasPrefix(logical(derived.path) + "/SourcePackages/checkouts/") { _ = try authenticatePackage(containing: path) }
        else {
            guard let log else { throw ImpactError("Missing XCBuild producer for generated package map: " + path) }
            let build = try XcodeBuildEvidence(log: log, root: source, derived: derived)
            let inputs = try build.packageModuleMap(path: path, name: name, contents: text)
            evidence.files.merge(inputs) { old, _ in old }
        }
        evidence.files[path] = XcodeGraphCache.digest(Data(text.utf8))
        maps.insert(path)
    }

    @discardableResult
    private func authenticatePackage(containing path: String) throws -> String {
        let checkouts = derived.appendingPathComponent("SourcePackages/checkouts")
        let prefix = logical(checkouts.path) + "/"
        guard logical(path).hasPrefix(prefix), !path.split(separator: "/").contains(".."),
              let name = logical(path).dropFirst(prefix.count).split(separator: "/").first else { throw ImpactError("Header outside pinned package closure: " + path) }
        let package = String(name), root = checkouts.appendingPathComponent(package)
        if packages.contains(package) { return root.path }
        guard let seal, seal.failures[package] == nil, sealedFiles.keys.contains(where: { $0.hasPrefix(XcodeResourceInputs.path(root.path, relativeTo: "")! + "/") }) else {
            throw ImpactError("Package \(package) lacks unchanged build-time input evidence: " + (seal?.failures[package] ?? path))
        }
        let sourceFiles = try ArtifactFiles.manifest(at: source)
        let pins = try XcodeResourceInputs.pins(root: source, files: sourceFiles)
        guard let revisions = pins[package.lowercased()], revisions.count == 1, let revision = revisions.first,
              XcodeResourceInputs.path(root.resolvingSymlinksInPath().path, relativeTo: "") == XcodeResourceInputs.path(root.path, relativeTo: "") else { throw ImpactError("Unpinned or escaping package checkout: " + root.path) }
        for (file, digest) in sourceFiles where (file as NSString).lastPathComponent == "Package.resolved" { evidence.files[source.appendingPathComponent(file).path] = digest }
        let listing = try CommandRunner.run("git", ["--no-replace-objects", "ls-tree", "-rz", revision, "--"], at: root)
        var expected: [String: String] = [:]
        for record in listing.stdout.split(separator: 0) {
            guard let tab = record.firstIndex(of: 9), let relative = String(data: record[(tab + 1)...], encoding: .utf8) else { throw ImpactError("Invalid package tree: " + package) }
            let fields = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, ["100644", "100755"].contains(fields[0]), fields[1] == "blob" else { throw ImpactError("Package contains symlink or submodule: " + relative) }
            let file = root.appendingPathComponent(relative)
            guard Self.regular(file.path) else { throw ImpactError("Missing or symlinked package input: " + file.path) }
            let bytes = try Data(contentsOf: file)
            #if canImport(CryptoKit)
            let object = Data("blob \(bytes.count)\0".utf8) + bytes
            let blob = fields[2].count == 40 ? Insecure.SHA1.hash(data: object).map { String(format: "%02x", $0) }.joined() : SHA256.hash(data: object).map { String(format: "%02x", $0) }.joined()
            guard blob == fields[2] else { throw ImpactError("Package input differs from pin \(package)@\(revision): " + file.path) }
            #else
            throw ImpactError("Package authentication requires CryptoKit")
            #endif
            let digest = XcodeGraphCache.digest(bytes)
            guard sealedFiles[XcodeResourceInputs.path(file.path, relativeTo: "")!] == digest else { throw ImpactError("Package input differs from build-time seal: " + file.path) }
            expected[relative] = digest
        }
        guard !expected.isEmpty, try Self.inventory(root) == expected else { throw ImpactError("Added, missing or substituted package input: " + root.path) }
        evidence.inventories[root.path] = try XcodeGraphCache.key(expected)
        for (relative, digest) in expected { evidence.files[root.appendingPathComponent(relative).path] = digest }
        packages.insert(package)
        return root.path
    }

    static func regular(_ path: String) -> Bool {
        guard !path.utf8.contains(0), !path.split(separator: "/").contains("..") else { return false }
        #if os(macOS)
        // Check the entire path in one kernel walk. Keep the portable walk
        // below for systems without this flag and the two OS-owned aliases.
        if path.hasPrefix("/") {
            var info = stat()
            if fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0 {
                return info.st_mode & S_IFMT == S_IFREG
            }
            if errno != EINVAL && errno != ENOTSUP && !path.hasPrefix("/tmp/") && !path.hasPrefix("/var/") {
                return false
            }
        }
        #endif
        var file = URL(fileURLWithPath: path)
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
        while file.path != "/" {
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: file.path) {
                guard (file.path == "/var" && ["/private/var", "private/var"].contains(target)) ||
                      (file.path == "/tmp" && ["/private/tmp", "private/tmp"].contains(target)) else { return false }
            }
            file.deleteLastPathComponent()
        }
        return true
    }

    static func inventory(_ root: URL) throws -> [String: String] {
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { throw ImpactError("Unreadable package: " + root.path) }
        var result: [String: String] = [:]
        for case let file as URL in entries {
            if file.lastPathComponent == ".git" { entries.skipDescendants(); continue }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw ImpactError("Package symlink: " + file.path) }
            if values.isRegularFile == true { result[String(XcodeResourceInputs.path(file.path, relativeTo: "")!.dropFirst(XcodeResourceInputs.path(root.path, relativeTo: "")!.count + 1))] = try ArtifactFiles.digest(file) }
        }
        return result
    }
}
