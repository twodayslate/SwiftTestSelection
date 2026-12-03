// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

/// A runner can observe source bytes without a Swift call to the edited declaration.
enum XCTestSourceFileAccess {
    private static let cReaders: Set<String> = [
        "fopen", "freopen", "open", "openat", "opendir", "readlink", "stat", "lstat", "fstatat",
        "getattrlist", "getattrlistat", "access", "mmap"
    ]
    private static let importedCReaders = cReaders.map { "$sSo" + String($0.utf8.count) + $0 }
    // These can open a path supplied by the bundle, independently of any #file default.
    private static let cfFileReaders: Set<String> = [
        "CFReadStreamCreateWithFile", "CFURLCreateDataAndPropertiesFromResource",
        "CGDataProviderCreateWithFilename", "CGDataProviderCreateWithURL"
    ]
    private static let importedCFFileReaders = cfFileReaders.map { "$sSo" + String($0.utf8.count) + $0 }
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
    // SIL prints both substitutions as "Element, Array<Element>". Match the whole
    // repeated element type so tuples, nested generics and function types stay intact.
    private static let arrayAppendArguments = try! NSRegularExpression(pattern: #"\A(.+), Array<\1>\z"#)
    static let urlRequestInitializerUSR = "s:10Foundation10URLRequestV3url11cachePolicy15timeoutIntervalAcA3URLV_So017NSURLRequestCacheE0VSdtcfc"
    private static let attributedTypes: Set<String> = ["NSAttributedString", "NSMutableAttributedString"]
    private static let attributedURLSymbols = attributedTypes.flatMap { type in
        let owner = "$sSo" + String(type.utf8.count) + type + "C"
        return ["", "5UIKitE", "6AppKitE", "10FoundationE"].flatMap { overlay in
            ["3url", "7fileURL"].map { owner + overlay + $0 + "7options18documentAttributes" }
        }
    }

    /// A custom Sequence can read files from its iterator. Keep that possibility
    /// unless the argument is an array literal or has an array-typed lexical binding.
    private static func isArrayInput(_ expression: ExprSyntax, arrayTypes: inout Set<UInt64>, locations: SourceLocationConverter) -> Bool {
        if expression.is(ArrayExprSyntax.self) { return true }
        // Assignment can change an array's contents while preserving its static type.
        guard let binding = XCTestPredicateDispatch.binding(of: expression, at: Syntax(expression), allowMutableLocal: true) else { return false }
        let local = binding.parent?.parent?.as(PatternBindingSyntax.self)
        guard let type = binding.parent?.as(FunctionParameterSyntax.self)?.type ?? local?.typeAnnotation?.type else {
            return local?.initializer?.value.is(ArrayExprSyntax.self) == true
        }
        if type.is(ArrayTypeSyntax.self) { return true }
        // The printed SIL specialization also says Array<Int> for a shadowing
        // Sequence named Array. Require the index to bind this exact type token.
        guard let name = type.as(IdentifierTypeSyntax.self)?.name ?? type.as(MemberTypeSyntax.self)?.name,
              name.identifier?.name == "Array" else { return false }
        let point = locations.location(for: name.positionAfterSkippingLeadingTrivia)
        arrayTypes.insert(UInt64(point.line) << 32 | UInt64(point.column))
        return true
    }

    struct FileObservation {
        var appends = Set<UInt64>()
        var arrayTypes = Set<UInt64>()
        var initializers = Set<UInt64>()
    }

    /// Nil means no observation. An empty observation represents an unconditional
    /// reader. Otherwise every candidate token needs its own compiler binding.
    static func fileObservation(_ node: Syntax, values: [String], locations: SourceLocationConverter) -> FileObservation? {
        if values.contains(where: { $0.hasPrefix("filePath:") || $0.hasPrefix("file:") || $0.hasPrefix("fileID:") }) { return .init() }
        var candidates = FileObservation()
        func position(_ token: TokenSyntax) -> UInt64 {
            let point = locations.location(for: token.positionAfterSkippingLeadingTrivia)
            return UInt64(point.line) << 32 | UInt64(point.column)
        }
        func isReader(_ callee: ExprSyntax) -> Bool {
            if let member = callee.as(MemberAccessExprSyntax.self), member.base == nil, member.declName.baseName.text == "init" {
                // The compiler indexes the chosen contextual initializer at the init token.
                candidates.initializers.insert(position(member.declName.baseName))
                return false
            }
            return isDataProviderConstructor(callee)
        }
        for token in node.tokens(viewMode: .sourceAccurate) {
            if case .stringSegment = token.tokenKind, token.text.lowercased().contains(".swift") { return .init() }
            guard let name = token.identifier?.name, token.parent?.is(MacroExpansionExprSyntax.self) != true else { continue }
            if name == "url" || name == "fileURL" || name == "filename" {
                let labels = [name, "options", "documentAttributes"]
                if let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                   let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self) {
                    if name != "filename", call.arguments.map({ $0.label?.identifier?.name }) == labels { return .init() }
                    if name != "fileURL", call.arguments.count == 1, isReader(call.calledExpression) { return .init() }
                }
                if let argument = token.parent?.as(DeclNameArgumentSyntax.self),
                   let reference = argument.parent?.parent?.as(DeclNameArgumentsSyntax.self) {
                    if name != "filename", reference.arguments.map({ $0.name.identifier?.name }) == labels { return .init() }
                    if name != "fileURL", reference.arguments.count == 1, let member = reference.parent?.parent?.as(MemberAccessExprSyntax.self),
                       isReader(ExprSyntax(member)) { return .init() }
                }
            }
            guard accessNames.contains(name) || metadataReads.contains(name) || cReaders.contains(name) || cfFileReaders.contains(name) else { continue }
            guard name == "contentsOf", let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                  let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self), call.arguments.count == 1,
                  let member = call.calledExpression.as(MemberAccessExprSyntax.self),
                  member.declName.baseName.identifier?.name == "append", isArrayInput(argument.expression, arrayTypes: &candidates.arrayTypes, locations: locations) else { return .init() }
            candidates.appends.insert(position(member.declName.baseName))
        }
        return candidates.appends.isEmpty && candidates.initializers.isEmpty ? nil : candidates
    }

    private static func isDataProviderConstructor(_ expression: ExprSyntax) -> Bool {
        if let member = expression.as(MemberAccessExprSyntax.self) {
            if member.declName.baseName.text == "init" { return member.base.map(isDataProviderConstructor) ?? false }
            return member.declName.baseName.identifier?.name == "CGDataProvider"
        }
        return expression.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name == "CGDataProvider"
    }

    // The Foundation overlay calls these methods directly. Objective-C task
    // factories appear as dynamic declarations even when their URL is loaded
    // from configuration and never spelled as a file path in Swift.
    private static let sessionReads: Set<String> = ["data", "bytes", "download", "dataTask", "downloadTask", "uploadTask", "dataTaskPublisher"]
    private static let sessionSymbols = sessionReads.map { "$sSo12NSURLSessionC10FoundationE" + String($0.utf8.count) + $0 }

    private static let urlValue = try! NSRegularExpression(pattern: #"\b(?:URL|NSURL|CFURL)\b(?!\.(?:Type|Protocol)\b)"#)
    // These Foundation operations inspect or pass through the URL value itself.
    private static let urlValueFunctions = Set([
        "06isFileB0Sbvg", "13pathExtensionSSvg", "14absoluteStringSSvg", "14relativeStringSSvg", "17lastPathComponentSSvg",
        "19_bridgeToObjectiveCSo5NSURLCyF", "4hostSSSgvg", "4pathSSvg", "6schemeSSSgvg"
    ].map { "$s10Foundation3URLV" + $0 } + [
        "$s10Foundation10URLRequestV3url11cachePolicy15timeoutIntervalAcA3URLV_So017NSURLRequestCacheE0VSdtcfC"
    ])

    private static func formalParameters(in signature: Substring) -> ClosedRange<String.Index>? {
        var start = signature.startIndex, depth = 0
        for index in signature.indices {
            if signature[index] == "(" {
                if depth == 0 { start = index }
                depth += 1
            } else if signature[index] == ")" {
                depth -= 1
                let tail = signature[signature.index(after: index)...]
                if depth == 0, tail.hasPrefix(" -> ") { return start...index }
            }
        }
        return nil
    }

    static func takesURLArgument(_ signature: Substring, curried: Bool = false) -> Bool {
        guard signature.contains("URL"), let parameters = formalParameters(in: signature) else { return false }
        let inputs = String(signature[parameters])
        if urlValue.firstMatch(in: inputs, range: NSRange(inputs.startIndex..., in: inputs)) != nil { return true }
        // Objective-C SIL declarations present the receiver as the first parameter list.
        let tail = signature[signature.index(after: parameters.upperBound)...]
        return curried && takesURLArgument(tail.dropFirst(4))
    }

    private static let cStringPointer = try! NSRegularExpression(pattern: #"\A(?:Swift\.)?Unsafe(?:Mutable)?Pointer<(?:Swift\.)?(?:CChar|Int8)>\z"#)

    /// A foreign function can open a C string that its caller passes directly as a path.
    static func takesCPathArgument(_ signature: Substring) -> Bool? {
        guard signature.contains("@convention(c)"), signature.contains("Pointer<") else { return false }
        guard let parameters = formalParameters(in: signature) else { return nil }
        guard signature[..<parameters.lowerBound].split(whereSeparator: \.isWhitespace)
                .first(where: { $0.hasPrefix("@convention(") }) == "@convention(c)" else { return false }
        let inputs = signature[parameters].dropFirst().dropLast()
        var closers = [Character](), previous: Character?, balanced = true
        let arguments = inputs.split { c in
            defer { previous = c }
            switch c {
            case "(": closers.append(")")
            case "[": closers.append("]")
            case "<": closers.append(">")
            case ">" where previous == "-": break
            case ")", "]", ">": if closers.popLast() != c { balanced = false }
            default: break
            }
            return c == "," && closers.isEmpty
        }
        guard balanced, closers.isEmpty else { return nil }
        return arguments.contains { argument in
            let words = argument.split(whereSeparator: \.isWhitespace)
            guard var type = words.last, words.dropLast().allSatisfy({ $0.hasPrefix("@") && $0 != "@out" }) else { return false }
            if let wrapper = ["Optional<", "Swift.Optional<"].first(where: type.hasPrefix), type.last == ">" {
                type = type.dropFirst(wrapper.count).dropLast()
            }
            let name = String(type)
            return cStringPointer.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
    }

    // These libc entry points inspect bytes already in memory. Use their exact
    // C identities and SDK thunks to keep similarly named callees opaque.
    private static let cStringValueFunctions: Set<String> = [
        "strlen", "strnlen", "strcmp", "strncmp",
        "$sSo6strlenySiSPys4Int8VGFTo", "$sSo7strnlenySiSPys4Int8VGSg_SitFTo",
        "$sSo6strcmpys5Int32VSPys4Int8VGSg_AGtFTo", "$sSo7strncmpys5Int32VSPys4Int8VGSg_AGSitFTo"
    ]
    private static let fileValueFunctions = urlValueFunctions.union(cStringValueFunctions)

    // Earlier captures kept symbol identities without complete formal argument
    // inventories. These exact SDK and standard-library entry points take no
    // file operand. Their caller's closures and other references are audited separately.
    private static let legacyValueReferences: Set<String> = [
        "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF",
        "$s10Foundation3URLV6stringACSgSSh_tcfC", "$s10Foundation10URLRequestV10httpMethodSSSgvg",
        "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC", "$sSa5countSivg",
        "$ss27_allocateUninitializedArrayySayxG_BptBwlF", "$sSa22_allocateUninitializedySayxG_SpyxGtSiFZ",
        "$sSaySayxGqd__c7ElementQyd__RszSTRd__lufC", "$ss10_expectEnd2of2isyx_5IndexQztSlRzlF",
        "$ss15ContiguousArrayVAByxGycfC", "$ss15ContiguousArrayV6appendyyxnF", "$ss15ContiguousArrayV15reserveCapacityyySiF",
        "$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF",
        "$ss18_fatalErrorMessage__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF"
    ]

    static func hasUnverifiedFileArguments(_ node: FunctionNode, in graph: DependencyGraph) -> Bool {
        guard node.fileArgumentInventory == nil else { return false }
        return (node.compilerReferences ?? node.dependencies).contains {
            graph.functions[$0] == nil && !legacyValueReferences.contains($0) && !fileValueFunctions.contains($0)
        }
    }

    static func mayReadExternalFile(_ node: FunctionNode, in graph: DependencyGraph) -> Bool {
        // Follow captured callees through the graph. An opaque callee may read
        // the input even when neither its name nor its caller mentions a file.
        if node.fileArgumentInventory?.contains(where: {
            graph.functions[$0] == nil && !fileValueFunctions.contains($0)
        }) == true { return true }
        if node.dynamicCallSignatures?.contains(where: { call in
            guard call.hasPrefix("objc_"), call.contains("URL"), let type = call.range(of: " : ") else { return false }
            return takesURLArgument(call[type.upperBound...], curried: true)
        }) == true { return true }
        return node.dynamicDeclarations.contains { name in
            if name.hasPrefix("URLSession.") {
                return sessionReads.contains(String(name.dropFirst("URLSession.".count)))
            }
            if name == "NSMutableAttributedString.read" || attributedTypes.contains(where: { name == $0 + ".init" }) {
                let signatures = node.dynamicCallSignatures?.filter { $0.contains(" " + name + "!") } ?? []
                return signatures.isEmpty || signatures.contains { $0.contains(" -> (URL,") || $0.contains(" -> (NSURL,") }
            }
            return metadataReads.contains(String(name.split(separator: ".").last ?? ""))
        } || (node.compilerReferences ?? node.dependencies).contains { symbol in
            // The filename initializer accepts a C string. Its compiler identity survives URL-to-path conversion.
            if cfFileReaders.contains(symbol) || importedCFFileReaders.contains(where: symbol.hasPrefix) ||
                symbol.hasPrefix("$sSo17CGDataProviderRefa3url") || symbol.hasPrefix("$sSo17CGDataProviderRefa8filename") { return true }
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
        mutating func record(base: SwiftSourceSnapshot?, head: SwiftSourceSnapshot, path: String, reuseFileBindings: Bool = false, graph: DependencyGraph? = nil) -> String? {
            guard let current = head.ownershipFileObservations, base == nil || base?.ownershipFileObservations != nil else {
                return "Missing runtime file-access evidence for " + path
            }
            var observed = Set(current)
            let appends = head.indexedArrayAppendSites ?? []
            let arrayTypes = head.indexedArrayTypeSites ?? []
            let initializers = head.indexedFileInitializers ?? [:]
            func verified(_ unit: SourceUnit) -> Bool {
                guard unit.hasFileBindingCandidates, (unit.fileObservationAppendSites ?? []).isSubset(of: appends),
                      (unit.fileObservationArrayTypeSites ?? []).isSubset(of: arrayTypes) else { return false }
                for site in unit.fileObservationInitializerSites ?? [] {
                    guard let usr = initializers[site] else { return false }
                    if usr == urlRequestInitializerUSR { continue }
                    // Resolve Swift's initializing USR (cfc) to its allocating
                    // entry (cfC). A memberwise value constructor just assembles
                    // its fields. An opaque path-taking call or ARC cleanup needs
                    // coverage regardless of which module emitted the body.
                    guard usr.hasPrefix("s:"), usr.hasSuffix("cfc") else { return false }
                    let allocator = "$s" + usr.dropFirst(2).dropLast() + "C"
                    // Defaults execute at the call site, outside the audited
                    // allocator. The compiler's full name must account for
                    // every parameter of this single-argument source call.
                    guard let body = graph?.functions[allocator],
                          body.name.hasSuffix(".init(url:)") || body.name.hasSuffix(".init(filename:)"),
                          body.hasModeledDiscoveryInstructions == true, body.mayDestroyValue == false,
                          body.compilerReferences == [], body.dependencies.isEmpty, body.dynamicDeclarations.isEmpty,
                          body.stateAccesses == [], body.uncertainties.isEmpty else { return false }
                }
                return true
            }
            var verifiedRegions = Set<SourceRegion>()
            if (!appends.isEmpty || !initializers.isEmpty), head.receiverPhysicalLocations == true {
                let byRegion = Dictionary(grouping: head.units, by: \.region)
                verifiedRegions = observed.filter { byRegion[$0]?.allSatisfy(verified) == true }
                let verifiedAppends = head.units.filter { $0.fileObservationAppendSites?.isEmpty == false && verifiedRegions.contains($0.region) }
                if !verifiedAppends.isEmpty { arrayAppends[path, default: []].formUnion(verifiedAppends.map(\.region)) }
            }
            observed.subtract(verifiedRegions)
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
                        if reuseFileBindings, reader.hasFileBindingCandidates,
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
                        arrayAppendArguments.firstMatch(in: args, range: NSRange(args.startIndex..., in: args)) != nil
                    }) { return false }
                }
                return symbol.contains("10contentsOf") || symbol.contains("14contentsOfFile") ||
                    symbol.contains("14forReadingFrom") || symbol.contains("NSInputStreamC") ||
                    symbol.contains("NSFileHandleC") || cReaders.contains(symbol) || importedCReaders.contains(where: symbol.hasPrefix)
            }
        }
    }
}
