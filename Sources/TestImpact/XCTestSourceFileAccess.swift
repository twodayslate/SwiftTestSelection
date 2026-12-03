// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

/// A runner can observe source bytes without a Swift call to the edited declaration.
enum XCTestSourceFileAccess {
    private static let cReaders: Set<String> = ["fopen", "freopen", "open", "openat", "opendir", "readlink", "stat", "lstat", "access", "mmap"]
    private static let importedCReaders = cReaders.map { "$sSo" + String($0.utf8.count) + $0 }
    // Swift URL, its NSURL overlay, and the corresponding Core Foundation APIs.
    private static let metadataReads: Set<String> = [
        "resourceValues", "resourceValuesForKeys", "getResourceValue", "getPromisedItemResourceValue",
        "promisedItemResourceValues", "promisedItemResourceValuesForKeys", "checkResourceIsReachable",
        "checkPromisedItemIsReachable", "checkResourceIsReachableAndReturnError", "checkPromisedItemIsReachableAndReturnError",
        "CFURLCopyResourcePropertyForKey", "CFURLCopyResourcePropertiesForKeys", "CFURLResourceIsReachable"
    ]
    private static let accessNames: Set<String> = [
        "FileHandle", "NSFileHandle", "InputStream", "NSInputStream", "FileWrapper", "NSFileWrapper",
        "atPath", "contentsAtPath", "contentsOf", "contentsOfDirectory", "contentsOfFile", "contentsOfURL", "contentsOfFileAtPath",
        "fileExists", "subpathsOfDirectory", "subpaths", "enumerator", "attributesOfItem", "isReadableFile",
        "filePath", "fileURLWithPath", "currentDirectoryPath", "URLByResolvingBookmarkData"
    ]

    static func observesFiles(_ node: Syntax, locations: [String]) -> Bool {
        // Bare parameter defaults represent the caller's file. An evaluated
        // literal can flow through arbitrary wrappers, including package code.
        if locations.contains(where: { $0.hasPrefix("filePath:") || $0.hasPrefix("file:") || $0.hasPrefix("fileID:") }) { return true }
        return node.tokens(viewMode: .sourceAccurate).contains { token in
            if case .stringSegment = token.tokenKind { return token.text.lowercased().contains(".swift") }
            guard let name = token.identifier?.name else { return false }
            if token.parent?.is(MacroExpansionExprSyntax.self) == true { return false }
            return accessNames.contains(name) || metadataReads.contains(name) || cReaders.contains(name)
        }
    }

    // The Foundation overlay calls these methods directly. Objective-C task
    // factories appear as dynamic declarations even when their URL is loaded
    // from configuration and never spelled as a file path in Swift.
    private static let sessionReads: Set<String> = ["data", "bytes", "download", "dataTask", "downloadTask", "uploadTask", "dataTaskPublisher"]
    private static let sessionSymbols = sessionReads.map { "$sSo12NSURLSessionC10FoundationE" + String($0.utf8.count) + $0 }

    static func readsURL(_ node: FunctionNode) -> Bool {
        node.dynamicDeclarations.contains { name in
            if name.hasPrefix("URLSession.") {
                return sessionReads.contains(String(name.dropFirst("URLSession.".count)))
            }
            return metadataReads.contains(String(name.split(separator: ".").last ?? ""))
        } || (node.compilerReferences ?? node.dependencies).contains { symbol in
            if symbol.hasPrefix("$sSo12NSURLSessionC") {
                return sessionSymbols.contains(where: symbol.hasPrefix) || symbol.hasPrefix("$sSo12NSURLSessionC10FoundationE6upload3for8fromFile")
            }
            return symbol.hasPrefix("$s10Foundation3URLV5lines") || symbol.hasPrefix("$s10Foundation3URLV13resourceBytes") ||
                (symbol.contains("esource") && metadataReads.contains(where: symbol.contains))
        }
    }

    struct RunnerInputs {
        private var regions: [String: Set<SourceRegion>] = [:]
        private var callerFileDefaults: [String: Set<SourceRegion>] = [:]
        private(set) var hasUnlocatedDefault = false
        var changedPaths: Set<String>
        var repositoryModules: Set<String>

        init(changedPaths: Set<String>, repositoryModules: Set<String>) {
            self.changedPaths = changedPaths
            self.repositoryModules = repositoryModules
        }

        /// Source coordinates in the compiled graph are head coordinates. Pair
        /// historical readers by declaration identity, never by their old lines.
        mutating func record(base: SwiftSourceSnapshot?, head: SwiftSourceSnapshot, path: String) -> String? {
            guard let current = head.ownershipFileObservations, base == nil || base?.ownershipFileObservations != nil else {
                return "Missing runtime file-access evidence for " + path
            }
            var observed = Set(current)
            func receivesFile(_ unit: SourceUnit) -> Bool {
                unit.locationDefaultKinds?.isDisjoint(with: ["filePath", "file", "fileID"]) != true
            }
            var defaults = Set(head.units.filter(receivesFile).map(\.region))
            if let base, let historical = base.ownershipFileObservations {
                let old = Set(historical)
                let readers = base.units.filter { old.contains($0.region) }
                guard Set(readers.map(\.region)) == old else { return "Cannot locate historical runtime file accesses in " + path }
                let priorDefaults = base.units.filter(receivesFile)
                if !readers.isEmpty || !priorDefaults.isEmpty {
                    let headUnits = Dictionary(grouping: head.units, by: \.key)
                    for reader in readers {
                        guard let peers = headUnits[reader.key] else { return "A historical runtime file reader is missing in " + path }
                        observed.formUnion(peers.map(\.region))
                    }
                    for unit in priorDefaults {
                        if let peers = headUnits[unit.key] { defaults.formUnion(peers.map(\.region)) }
                        else { hasUnlocatedDefault = true }
                    }
                }
            }
            guard observed.isEmpty || head.receiverPhysicalLocations == true else { return "Cannot locate runtime file accesses in " + path }
            // Inlining can attach the physical region to a function in another module.
            if !observed.isEmpty { regions[path, default: []].formUnion(observed) }
            if !defaults.isEmpty {
                if head.receiverPhysicalLocations == true { callerFileDefaults[path, default: []].formUnion(defaults) }
                else { hasUnlocatedDefault = true }
            }
            return nil
        }

        func observesSource(_ node: FunctionNode) -> Bool {
            node.regions.contains { location in
                regions[location.path]?.contains(where: location.intersects) == true
            }
        }

        func receivesCallerFile(_ node: FunctionNode) -> Bool {
            node.regions.contains { location in callerFileDefaults[location.path]?.contains(where: location.intersects) == true }
        }

        /// Calls can supply a compiler-generated default #filePath even when
        /// it isn't spelled in their source. Keep coverage if that path can
        /// reach an external file reader via the test's compiled dependencies.
        static func canReadFiles(_ node: FunctionNode) -> Bool {
            if node.dynamicDeclarations.contains(where: { name in
                name.hasPrefix("FileManager.") || name.hasPrefix("FileHandle.") || name.hasPrefix("InputStream.")
            }) { return true }
            return (node.compilerReferences ?? node.dependencies).contains { symbol in
                symbol.contains("10contentsOf") || symbol.contains("14contentsOfFile") ||
                    symbol.contains("14forReadingFrom") || symbol.contains("NSInputStreamC") ||
                    symbol.contains("NSFileHandleC") || cReaders.contains(symbol) || importedCReaders.contains(where: symbol.hasPrefix)
            }
        }
    }
}
