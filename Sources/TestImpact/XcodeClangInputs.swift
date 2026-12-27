// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

extension XcodeResourceInputs {
    final class ClangImporter {
        let derived: URL
        private let packages: PackageClangInputs?
        private let systemInputs: [String: String]
        private let workers: Int
        private var producers: [String: CachedClangInputs] = [:]
        private var pcmChecks = CASImportMap.Reader.PCMChecks()
        private var blobs: [String: String] = [:]
        private var checkedFiles: [String: String] = [:]
        private var cachedFiles: [String: [String: String]] = [:]
        private var modules: [String: (inventory: String, info: ClangModuleInputs)] = [:]
        private var resolvedHeaders: [String: String] = [:]
        private(set) var onlySystemInputs = true
        private(set) var failure: String?
        var packageEvidence: PackageClangInputs.Evidence? { packages?.evidence }

        init(derived: URL, source: URL? = nil, log: String? = nil, packageSeal: CapturedSIL.PackageClangSeal? = nil,
             systemInputs: [String: String] = [:], workers: Int = 1) {
            self.derived = derived
            self.workers = workers
            self.systemInputs = systemInputs
            packages = source.map { PackageClangInputs(source: $0, derived: derived, log: log, seal: packageSeal) }
        }

        /// The caller merges these additional inputs into the compiler seal and
        /// checks them again before publishing. Inventory lookup is local to this
        /// exact compiler invocation, including when a PCM was already inspected.
        @discardableResult
        func record(_ compiler: String, _ arguments: [String], _ imports: [[String: Any]], _ cas: CASImportMap? = nil) -> [String: String] {
            guard onlySystemInputs else { return [:] }
            let module = arguments.firstIndex(of: "-module-name").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } ?? "<unknown>"
            do {
                let packageMaps = try packages?.maps(arguments: arguments, imports: imports) ?? []
                guard let roots = systemClangRoots(compiler: compiler, arguments: arguments, imports: imports, derived: derived,
                    packageMaps: packageMaps, packageSearchRoots: packages?.searchRoots ?? []) else {
                    throw ImpactError("Unsupported Clang driver inputs, macro definitions or module maps: " + arguments.filter { $0.contains("module-map") || $0.contains("overlay") || $0.contains("remap") || $0.hasPrefix("-D") || $0.contains("define-macro") }.joined(separator: " "))
                }
                // Capture spans all target SDKs. Keep only this invocation's
                // platform and shared toolchain, before checking live resolutions.
                let systemInputs = self.systemInputs.filter { path, _ in
                    let original = path.hasPrefix(roots.compilerDeveloper + "/")
                        ? roots.developer + path.dropFirst(roots.compilerDeveloper.count) : path
                    return roots.contains(original)
                }
                var identities: [String: (name: String, map: String)] = [:], basenames: [String: String] = [:], names = Set<String>()
                var cacheKeys: [String: String] = [:]
                for entry in imports where entry["clangModulePath"] != nil {
                    guard let path = entry["clangModulePath"] as? String, path.hasPrefix("/"),
                          let name = entry["moduleName"] as? String, let map = entry["clangModuleMapPath"] as? String,
                          identities[path] == nil, names.insert(name).inserted,
                          Self.regularInput(path) else { throw ImpactError("Missing, duplicate or symlinked PCM identity: " + (entry["moduleName"] as? String ?? "<unknown>") + ": " + (entry["clangModulePath"] as? String ?? "<missing>")) }
                    let basename = URL(fileURLWithPath: path).lastPathComponent
                    guard basenames[basename] == nil else { throw ImpactError("Ambiguous PCM basename: " + basename) }
                    identities[path] = (name, map)
                    cacheKeys[path] = entry["clangModuleCacheKey"] as? String
                    basenames[basename] = path
                }
                // Clang opens serialized relative imports from its working directory.
                // Supply only exact entries from the authenticated import map; never
                // search the checkout, module cache or a neighboring build directory.
                let staging = FileManager.default.temporaryDirectory.appendingPathComponent("clang-inventory-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                for (basename, path) in basenames { try FileManager.default.createSymbolicLink(atPath: staging.appendingPathComponent(basename).path, withDestinationPath: path) }
                let reader = try cas.map { try CASImportMap.Reader($0) }
                var seals: [String: String] = [:]
                for path in identities.keys { seals[path] = try ArtifactFiles.digest(URL(fileURLWithPath: path)) }
                let inventory = try XcodeGraphCache.key(seals)
                // The same PCM may occur in many import maps. Authenticate
                // each invocation's current action-cache mappings against its
                // own on-disk inventory before consulting producer evidence.
                if let reader {
                    let cached = try cacheKeys.map { path, key in
                        guard let digest = seals[path] else { throw ImpactError("Missing PCM digest: " + path) }
                        return (key, digest)
                    }
                    try pcmChecks.verify(cached, with: reader)
                    let needed = Set(cacheKeys.values).filter { producers[$0] == nil }.sorted()
                    let proofs = try BoundedWork.map(needed, workers: CASImportMap.Reader.workers) { key in
                        (key, try CachedClangInputs(reader: reader, key: key))
                    }
                    for (key, proof) in proofs { producers[key] = proof }
                }
                let importedPCMs = CachedClangInputs.Imports(imports)
                // Inspect independent PCMs against this invocation's single
                // read-only import inventory. The staging directory and all
                // authenticated links remain alive until every worker exits.
                let paths = identities.keys.sorted()
                let pending = paths.filter { modules[$0]?.inventory != inventory }
                let inspector = URL(fileURLWithPath: compiler).deletingLastPathComponent().appendingPathComponent("clang").path
                let inspected = try BoundedWork.map(pending, workers: workers) { path in
                    let output = try CommandRunner.run(inspector, ["-module-file-info", "-x", "pcm", path],
                        at: staging, allowFailure: true, waitForTerminationSignal: true)
                    guard output.status == 0 else {
                        throw ImpactError("PCM \(path): " + String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    return (path, try ClangModuleInputs.parse(output.text, path: path))
                }
                for (path, info) in inspected { modules[path] = (inventory, info) }
                var headers = Set<String>()
                for path in paths {
                    guard let info = modules[path]?.info, let identity = identities[path], info.name == identity.name else { throw ImpactError("PCM module identity mismatch: " + path) }
                    var inputs = info.headers
                    if let key = cacheKeys[path] {
                        guard let active = reader, let proof = producers[key] else { throw ImpactError("Missing sealed CAS evidence for PCM: " + path) }
                        try proof.validateIdentity(name: identity.name, map: identity.map, imports: importedPCMs)
                        guard info.map.isEmpty || info.map == identity.map else { throw ImpactError("PCM module/map identity mismatch: " + path) }
                        if cachedFiles[key] == nil { cachedFiles[key] = try proof.files(reader: active, notes: systemInputs.merging(packages?.evidence.files ?? [:]) { saved, _ in saved }, blobs: &blobs) }
                        guard let complete = cachedFiles[key] else { throw ImpactError("Missing cached PCM input coverage: " + path) }
                        guard Self.covers(info.headers, in: complete) else { throw ImpactError("Incomplete cached PCM input coverage: " + path) }
                        let mapPath = URL(fileURLWithPath: identity.map).resolvingSymlinksInPath().path
                        let digest = try ArtifactFiles.digest(URL(fileURLWithPath: identity.map))
                        guard systemInputs[mapPath] == digest || packages?.evidence.files[mapPath] == digest else { throw ImpactError("Missing sealed PCM module map bytes: " + identity.map) }
                        seals[mapPath] = digest
                        for (header, digest) in complete {
                            if checkedFiles[header] != digest {
                                guard try ArtifactFiles.digest(URL(fileURLWithPath: header)) == digest else { throw ImpactError("Substituted cached PCM input: " + header) }
                                checkedFiles[header] = digest
                            }
                            seals[header] = digest
                        }
                        inputs.formUnion(complete.keys)
                    } else if info.map.isEmpty { throw ImpactError("Missing PCM module map identity: " + path) }
                    else if info.map != identity.map { throw ImpactError("PCM module/map identity mismatch: " + path) }
                    for (name, reference) in info.imports {
                        let resolved: String?
                        if reference.hasPrefix("/") { resolved = identities[reference] == nil ? nil : reference }
                        else if reference == URL(fileURLWithPath: reference).lastPathComponent { resolved = basenames[reference] }
                        else { resolved = nil }
                        guard let resolved, identities[resolved]?.name == name else {
                            throw ImpactError("PCM \(path) imports \(name): \(reference): missing or ambiguous authenticated dependency")
                        }
                    }
                    for header in inputs.sorted() {
                        if isSystemHeader(header, roots: roots) { continue }
                        guard try packages?.header(header) == true else { throw ImpactError("PCM \(path): unverified input \(header)") }
                    }
                    headers.formUnion(inputs)
                }
                try packages?.validateHeaderQueries(headers: headers, arguments: arguments)
                seals.merge(packages?.evidence.files ?? [:]) { saved, _ in saved }
                if cas != nil {
                    // Include maps loaded during dependency scanning even when
                    // their modules were not emitted as separate import entries.
                    for (path, digest) in systemInputs {
                        guard isSystemHeader(path, roots: roots), try ArtifactFiles.digest(URL(fileURLWithPath: path)) == digest else {
                            throw ImpactError("Substituted or unbounded sealed PCM module map: " + path)
                        }
                        seals[path] = digest
                    }
                }
                return seals
            } catch {
                onlySystemInputs = false
                failure = "Module \(module): \(error)"
                return [:]
            }
        }

        /// A byte-identical path resolves to itself on both sides of the
        /// subset check. Resolve aliases only where the spellings differ.
        /// Live header bytes and approved roots are still checked separately.
        static func covers(_ headers: Set<String>, in files: [String: String]) -> Bool {
            let unmatched = headers.filter { path in
                guard let index = files.index(forKey: path) else { return true }
                return !files[index].key.utf8.elementsEqual(path.utf8)
            }
            guard !unmatched.isEmpty else { return true }
            func canonical(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
            return Set(unmatched.map(canonical)).isSubset(of: Set(files.keys.map(canonical)))
        }

        private static func regularInput(_ path: String) -> Bool { PackageClangInputs.regular(path) }

        private func isSystemHeader(_ path: String, roots: ClangSystemRoots) -> Bool {
            let resolved: String
            if let cached = resolvedHeaders[path] { resolved = cached }
            else {
                resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                resolvedHeaders[path] = resolved
            }
            if let root = wrapperRoots.first(where: path.hasPrefix) {
                guard !path.split(separator: "/").contains("..") else { return false }
                // The capture helper links its lib directory to this exact
                // toolchain. Resolve the suffix on both sides of that mapping.
                let lib = roots.toolchain + "usr/lib"
                guard wrapperLibrary?.path == URL(fileURLWithPath: lib).resolvingSymlinksInPath().path else { return false }
                let header = URL(fileURLWithPath: lib).appendingPathComponent(String(path.dropFirst(root.count)))
                return resolved.hasPrefix(roots.toolchain) && header.resolvingSymlinksInPath().path == resolved
            }
            // A project path that points into Xcode today may have held
            // different bytes when this archived module was compiled.
            let original = path.hasPrefix(roots.compilerDeveloper + "/")
                ? roots.developer + path.dropFirst(roots.compilerDeveloper.count) : path
            return roots.containsTraversal(original) && roots.contains(resolved)
        }

        private var wrapper: URL { derived.deletingLastPathComponent().appendingPathComponent("SILCapture/wrapper") }

        private lazy var wrapperLibrary: URL? = {
            let lib = wrapper.appendingPathComponent("lib")
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: lib.path), target.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: target).resolvingSymlinksInPath()
        }()

        private lazy var wrapperRoots: [String] = {
            // Clang records the POSIX spelling, while Foundation can preserve /tmp.
            guard let physical = realpath(wrapper.path, nil) else { return [] }
            defer { free(physical) }
            return [wrapper.path + "/lib/", String(cString: physical) + "/lib/"]
        }()
    }

    private struct ClangModuleInputs {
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
