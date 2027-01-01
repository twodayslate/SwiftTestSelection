// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

extension XcodeResourceInputs {
    final class ClangImporter {
        let derived: URL
        private let packages: PackageClangInputs?
        private let systemInputs: [String: String]
        private let workers: Int
        private var producerContext: CASImportMap.Reader?
        private(set) var sharedProducers = 0
        private var producers: [String: CachedClangInputs] = [:]
        private var pcmChecks = CASImportMap.Reader.PCMChecks()
        private var blobs: [String: String] = [:]
        private var checkedFiles: [String: String] = [:]
        private var cachedFiles: [String: [String: String]] = [:]
        private(set) var inspections = PCMInspections()
        func verifyInspectors() throws {
            try inspections.verifyInspectors()
            if ProcessInfo.processInfo.environment["IMPACT_PROFILE_BINDINGS"] == "1" {
                let summary = "PCM inspection: requested=\(inspections.requested) reused=\(inspections.reused) " +
                    "batches=\(inspections.batches) isolated=\(inspections.isolated) sharedProducers=\(sharedProducers)\n"
                FileHandle.standardError.write(Data(summary.utf8))
            }
        }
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
        func record(_ compiler: String, _ arguments: [String], _ imports: [[String: Any]], _ cas: CASImportMap? = nil,
                    _ batch: CachedClangInputs.Batch? = nil) -> [String: String] {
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
                let reader = try cas.map { try CASImportMap.Reader($0, profile: batch?.outputs.reader.profile) }
                if reader != producerContext {
                    producerContext = reader
                    producers.removeAll()
                    cachedFiles.removeAll()
                    blobs.removeAll()
                    checkedFiles.removeAll()
                    pcmChecks = .init()
                }
                let paths = identities.keys.sorted()
                var seals: [String: String] = [:]
                for (path, digest) in try BoundedWork.map(paths, workers: workers, { path in
                    (path, try ArtifactFiles.digest(URL(fileURLWithPath: path)))
                }) {
                    seals[path] = digest
                }
                // The same PCM may occur in many import maps. Authenticate
                // each invocation's current action-cache mappings against its
                // own on-disk inventory before consulting producer evidence.
                if let reader {
                    let cached = try cacheKeys.map { path, key in
                        guard let digest = seals[path] else { throw ImpactError("Missing PCM digest: " + path) }
                        return (key, digest)
                    }
                    let verifyStart = reader.profile == nil ? nil : ContinuousClock.now
                    try pcmChecks.verify(cached, with: reader, initial: batch?.outputs)
                    reader.profile?.record("pcmCheck", since: verifyStart)
                    let keys = Set(cacheKeys.values)
                    for key in keys where producers[key] == nil {
                        if let decoded = batch?.producer(key, for: reader) {
                            producers[key] = decoded
                            sharedProducers += 1
                        }
                    }
                    let needed = keys.filter { producers[$0] == nil }.sorted()
                    // Only direct imports without a seal may decode their own
                    // producer. A missing entry in a supplied batch is a refusal.
                    guard batch == nil || needed.isEmpty else {
                        throw ImpactError("Missing sealed Clang producer evidence")
                    }
                    let proofs = try BoundedWork.map(needed, workers: CASImportMap.Reader.workers) { key in
                        (key, try CachedClangInputs(reader: reader, key: key))
                    }
                    for (key, proof) in proofs { producers[key] = proof }
                }
                let importedPCMs = CachedClangInputs.Imports(imports)
                let profile = reader?.profile
                let inspectionStart = profile == nil ? nil : ContinuousClock.now
                let modules = try inspections.read(compiler: compiler, inventory: seals, workers: workers)
                profile?.record("moduleInfo", since: inspectionStart)
                // Authenticate the producer's module and every import in this
                // invocation before asking the toolchain to decode its tree.
                var pending: [String: CachedClangInputs] = [:]
                for path in paths {
                    guard let key = cacheKeys[path] else { continue }
                    guard reader != nil, let proof = producers[key], let identity = identities[path],
                          let info = modules[path], info.name == identity.name else {
                        throw ImpactError("Missing or mismatched sealed CAS evidence for PCM: " + path)
                    }
                    try proof.validateIdentity(name: identity.name, map: identity.map, imports: importedPCMs)
                    guard info.map.isEmpty || info.map == identity.map else { throw ImpactError("PCM module/map identity mismatch: " + path) }
                    let mapPath = URL(fileURLWithPath: identity.map).resolvingSymlinksInPath().path
                    let digest = try ArtifactFiles.digest(URL(fileURLWithPath: identity.map))
                    guard systemInputs[mapPath] == digest || packages?.evidence.files[mapPath] == digest else { throw ImpactError("Missing sealed PCM module map bytes: " + identity.map) }
                    seals[mapPath] = digest
                    if cachedFiles[key] == nil { pending[key] = proof }
                }
                if let reader, !pending.isEmpty {
                    let start = profile == nil ? nil : ContinuousClock.now
                    let notes = systemInputs.merging(packages?.evidence.files ?? [:]) { saved, _ in saved }
                    let inputs = try CachedClangInputs.files(pending, reader: reader, notes: notes, blobs: &blobs)
                    cachedFiles.merge(inputs) { saved, _ in saved }
                    profile?.record("includeFiles", since: start)
                }
                var headers = Set<String>()
                for path in paths {
                    guard let info = modules[path], let identity = identities[path], info.name == identity.name else { throw ImpactError("PCM module identity mismatch: " + path) }
                    var inputs = info.headers
                    if let key = cacheKeys[path] {
                        guard let complete = cachedFiles[key] else { throw ImpactError("Missing cached PCM input coverage: " + path) }
                        guard Self.covers(info.headers, in: complete) else { throw ImpactError("Incomplete cached PCM input coverage: " + path) }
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
            // Most SDK paths have no parent references. Avoid splitting every
            // component again, while keeping the POSIX walk for all traversals.
            guard roots.contains(resolved) else { return false }
            return original.contains("..") ? roots.containsTraversal(original) : roots.contains(original)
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
}
