// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

/// A runner can observe source bytes without a Swift call to the edited declaration.
enum XCTestSourceFileAccess {
    private static let cReaders: Set<String> = ["fopen", "freopen", "open", "openat", "opendir", "readlink", "stat", "lstat", "access", "mmap"]
    private static let importedCReaders = cReaders.map { "$sSo" + String($0.utf8.count) + $0 }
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
            return accessNames.contains(name) || cReaders.contains(name)
        }
    }

    struct RunnerInputs {
        private var regions: [String: Set<SourceRegion>] = [:]
        var changedPaths: Set<String>
        var repositoryModules: Set<String>

        init(changedPaths: Set<String>, repositoryModules: Set<String>) {
            self.changedPaths = changedPaths
            self.repositoryModules = repositoryModules
        }

        /// Source coordinates in the compiled graph are head coordinates. Pair
        /// historical readers by declaration identity, never by their old lines.
        mutating func record(base: SwiftSourceSnapshot?, head: SwiftSourceSnapshot, path: String) -> String? {
            guard let current = head.ownershipFileReaders, base == nil || base?.ownershipFileReaders != nil else {
                return "Missing runtime file-access evidence for " + path
            }
            var observed = Set(current)
            if let base, let historical = base.ownershipFileReaders, !historical.isEmpty {
                let old = Set(historical)
                let readers = base.units.filter { old.contains($0.region) }
                guard Set(readers.map(\.region)) == old else { return "Cannot locate historical runtime file accesses in " + path }
                let keys = Set(readers.map(\.key))
                let surviving = head.units.filter { keys.contains($0.key) }
                guard Set(surviving.map(\.key)) == keys else { return "A historical runtime file reader is missing in " + path }
                observed.formUnion(surviving.map(\.region))
            }
            guard observed.isEmpty || head.receiverPhysicalLocations == true else { return "Cannot locate runtime file accesses in " + path }
            // Inlining can attach the physical region to a function in another module.
            if !observed.isEmpty { regions[path, default: []].formUnion(observed) }
            return nil
        }

        func observesSource(_ node: FunctionNode) -> Bool {
            node.regions.contains { location in
                regions[location.path]?.contains(where: location.intersects) == true
            }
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
