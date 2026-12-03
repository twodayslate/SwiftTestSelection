// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

/// A runner can observe source bytes without a Swift call to the edited declaration.
enum XCTestSourceFileAccess {
    private static let cReaders: Set<String> = ["fopen", "freopen", "open", "openat", "opendir", "readlink", "stat", "lstat", "access", "mmap"]
    private static let importedCReaders = cReaders.map { "$sSo" + String($0.utf8.count) + $0 }
    // These can read a file URL supplied by the bundle, independently of any #file default.
    private static let cfURLReaders: Set<String> = ["CFReadStreamCreateWithFile", "CFURLCreateDataAndPropertiesFromResource"]
    private static let importedCFURLReaders = cfURLReaders.map { "$sSo" + String($0.utf8.count) + $0 }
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

    static let arrayAppend = "$sSa6append10contentsOfyqd__n_t7ElementQyd__RszSTRd__lF"
    static let arrayAppendUSR = "s:" + arrayAppend.dropFirst(2)
    private static let attributedTypes: Set<String> = ["NSAttributedString", "NSMutableAttributedString"]
    private static let attributedURLSymbols = attributedTypes.flatMap { type in
        let owner = "$sSo" + String(type.utf8.count) + type + "C"
        return ["", "5UIKitE", "6AppKitE", "10FoundationE"].flatMap { overlay in
            ["3url", "7fileURL"].map { owner + overlay + $0 + "7options18documentAttributes" }
        }
    }

    /// A custom Sequence can read files from its iterator. Keep that possibility
    /// unless the argument is an array literal or has an array-typed lexical binding.
    private static func isArrayInput(_ expression: ExprSyntax) -> Bool {
        if expression.is(ArrayExprSyntax.self) { return true }
        // Assignment can change an array's contents while preserving its static type.
        guard let binding = XCTestPredicateDispatch.binding(of: expression, at: Syntax(expression), allowMutableLocal: true) else { return false }
        if let parameter = binding.parent?.as(FunctionParameterSyntax.self) {
            return parameter.type.is(ArrayTypeSyntax.self)
        }
        guard let local = binding.parent?.parent?.as(PatternBindingSyntax.self) else { return false }
        if let type = local.typeAnnotation?.type { return type.is(ArrayTypeSyntax.self) }
        return local.initializer?.value.is(ArrayExprSyntax.self) == true
    }

    /// Nil means no observation. A nonempty set identifies every ambiguous label
    /// in the unit. Each needs an independent compiler binding before exclusion.
    static func fileObservation(_ node: Syntax, values: [String], locations: SourceLocationConverter) -> Set<UInt64>? {
        if values.contains(where: { $0.hasPrefix("filePath:") || $0.hasPrefix("file:") || $0.hasPrefix("fileID:") }) { return [] }
        var appends = Set<UInt64>()
        for token in node.tokens(viewMode: .sourceAccurate) {
            if case .stringSegment = token.tokenKind, token.text.lowercased().contains(".swift") { return [] }
            guard let name = token.identifier?.name, token.parent?.is(MacroExpansionExprSyntax.self) != true else { continue }
            if name == "url" || name == "fileURL" {
                let labels = [name, "options", "documentAttributes"]
                if let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                   let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self),
                   call.arguments.map({ $0.label?.identifier?.name }) == labels { return [] }
                if let argument = token.parent?.as(DeclNameArgumentSyntax.self),
                   let reference = argument.parent?.parent?.as(DeclNameArgumentsSyntax.self),
                   reference.arguments.map({ $0.name.identifier?.name }) == labels { return [] }
            }
            guard accessNames.contains(name) || metadataReads.contains(name) || cReaders.contains(name) || cfURLReaders.contains(name) else { continue }
            guard name == "contentsOf", let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                  let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self), call.arguments.count == 1,
                  let member = call.calledExpression.as(MemberAccessExprSyntax.self),
                  member.declName.baseName.identifier?.name == "append", isArrayInput(argument.expression) else { return [] }
            let point = locations.location(for: member.declName.baseName.positionAfterSkippingLeadingTrivia)
            appends.insert(UInt64(point.line) << 32 | UInt64(point.column))
        }
        return appends.isEmpty ? nil : appends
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
            if name == "NSMutableAttributedString.read" || attributedTypes.contains(where: { name == $0 + ".init" }) {
                let signatures = node.dynamicCallSignatures?.filter { $0.contains(" " + name + "!") } ?? []
                return signatures.isEmpty || signatures.contains { $0.contains(" -> (URL,") || $0.contains(" -> (NSURL,") }
            }
            return metadataReads.contains(String(name.split(separator: ".").last ?? ""))
        } || (node.compilerReferences ?? node.dependencies).contains { symbol in
            if cfURLReaders.contains(symbol) || importedCFURLReaders.contains(where: symbol.hasPrefix) { return true }
            if symbol.hasPrefix("$sSo12NSURLSessionC") {
                return sessionSymbols.contains(where: symbol.hasPrefix) || symbol.hasPrefix("$sSo12NSURLSessionC10FoundationE6upload3for8fromFile")
            }
            if symbol.hasPrefix("$sSo"), attributedURLSymbols.contains(where: symbol.hasPrefix) { return true }
            return symbol.hasPrefix("$s10Foundation3URLV5lines") || symbol.hasPrefix("$s10Foundation3URLV13resourceBytes") ||
                (symbol.contains("esource") && metadataReads.contains(where: symbol.contains))
        }
    }

    struct RunnerInputs {
        private var regions: [String: Set<SourceRegion>] = [:]
        private var arrayAppends: [String: Set<SourceRegion>] = [:]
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
        mutating func record(base: SwiftSourceSnapshot?, head: SwiftSourceSnapshot, path: String, reuseAppendBindings: Bool = false) -> String? {
            guard let current = head.ownershipFileObservations, base == nil || base?.ownershipFileObservations != nil else {
                return "Missing runtime file-access evidence for " + path
            }
            var observed = Set(current)
            let bindings = head.indexedArrayAppendSites ?? []
            func verified(_ unit: SourceUnit) -> Bool {
                guard let sites = unit.fileObservationAppendSites, !sites.isEmpty else { return false }
                return sites.isSubset(of: bindings)
            }
            var verifiedRegions = Set<SourceRegion>()
            if !bindings.isEmpty, head.receiverPhysicalLocations == true {
                let byRegion = Dictionary(grouping: head.units, by: \.region)
                verifiedRegions = observed.filter { byRegion[$0]?.allSatisfy(verified) == true }
            }
            observed.subtract(verifiedRegions)
            if !verifiedRegions.isEmpty { arrayAppends[path, default: []].formUnion(verifiedRegions) }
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
                        if reuseAppendBindings, reader.fileObservationAppendSites?.isEmpty == false,
                           peers.count == 1, let peer = peers.first, verifiedRegions.contains(peer.region),
                           (peer.syntaxFingerprint ?? peer.fingerprint) == (reader.syntaxFingerprint ?? reader.fingerprint),
                           peer.conditionalBranch == reader.conditionalBranch { continue }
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
        func canReadFiles(_ node: FunctionNode) -> Bool {
            if node.dynamicDeclarations.contains(where: { name in
                name.hasPrefix("FileManager.") || name.hasPrefix("FileHandle.") || name.hasPrefix("InputStream.")
            }) { return true }
            return (node.compilerReferences ?? node.dependencies).contains { symbol in
                if symbol == arrayAppend,
                   node.regions.contains(where: { region in arrayAppends[region.path]?.contains(where: region.intersects) == true }),
                   let calls = node.receiverGenericCalls {
                    let prefix = symbol + "\t"
                    let arguments = calls.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
                    // A custom Sequence can perform I/O while Swift.Array iterates it.
                    if !arguments.isEmpty, arguments.allSatisfy({ args in
                        guard let comma = args.firstIndex(of: ",") else { return false }
                        return args[comma...] == ", Array<" + args[..<comma] + ">"
                    }) { return false }
                }
                return symbol.contains("10contentsOf") || symbol.contains("14contentsOfFile") ||
                    symbol.contains("14forReadingFrom") || symbol.contains("NSInputStreamC") ||
                    symbol.contains("NSFileHandleC") || cReaders.contains(symbol) || importedCReaders.contains(where: symbol.hasPrefix)
            }
        }
    }
}
