// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

/// A runner can observe source bytes without a Swift call to the edited declaration.
enum XCTestSourceFileAccess {
    static func isFileInputCandidate(_ node: FunctionNode, in graph: DependencyGraph) -> Bool {
        mayReadExternalFile(node, in: graph) || hasUnverifiedFileArguments(node, in: graph) ||
            node.fileOperandCallees?.isEmpty == false || node.dynamicDeclarations.contains {
                $0.hasPrefix("FileManager.") || $0.hasPrefix("FileHandle.") || $0.hasPrefix("InputStream.")
            }
    }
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
    static func fileObservation(_ node: Syntax, values: [String], locations: SourceLocationConverter,
                                predicateSubjects: Set<Int>) -> FileObservation? {
        if values.contains(where: { $0.hasPrefix("filePath:") || $0.hasPrefix("file:") || $0.hasPrefix("fileID:") }) { return .init() }
        var candidates = FileObservation()
        func position(_ token: TokenSyntax) -> UInt64 {
            let point = locations.location(for: token.positionAfterSkippingLeadingTrivia)
            return UInt64(point.line) << 32 | UInt64(point.column)
        }
        func isReader(_ callee: ExprSyntax, types: Set<String>) -> Bool {
            if let member = callee.as(MemberAccessExprSyntax.self), member.base == nil, member.declName.baseName.text == "init" {
                // The compiler indexes the chosen contextual initializer at the init token.
                candidates.initializers.insert(position(member.declName.baseName))
                return false
            }
            return isConstructor(callee, of: types)
        }
        for token in node.tokens(viewMode: .sourceAccurate) {
            if !predicateSubjects.isEmpty, predicateSubjects.contains(token.positionAfterSkippingLeadingTrivia.utf8Offset) { return .init() }
            if case .stringSegment = token.tokenKind, token.text.lowercased().contains(".swift") { return .init() }
            guard let name = token.identifier?.name, token.parent?.is(MacroExpansionExprSyntax.self) != true else { continue }
            if name == "url" || name == "fileURL" || name == "filename" {
                let labels = [name, "options", "documentAttributes"]
                if let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                   let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self) {
                    if name != "filename", call.arguments.map({ $0.label?.identifier?.name }) == labels { return .init() }
                    if name != "fileURL", call.arguments.count == 1, isReader(call.calledExpression, types: ["CGDataProvider"]) { return .init() }
                }
                if let argument = token.parent?.as(DeclNameArgumentSyntax.self),
                   let reference = argument.parent?.parent?.as(DeclNameArgumentsSyntax.self) {
                    if name != "filename", reference.arguments.map({ $0.name.identifier?.name }) == labels { return .init() }
                    if name != "fileURL", reference.arguments.count == 1, let member = reference.parent?.parent?.as(MemberAccessExprSyntax.self),
                       isReader(ExprSyntax(member), types: ["CGDataProvider"]) { return .init() }
                }
            }
            // These native overlays erase the path to String or a C pointer.
            // Preserve the historical reader even when its call was edited away.
            if let owners = pathConstructors[name] {
                func matchesLabels(_ labels: [String?]) -> Bool {
                    switch name {
                    case "path": labels.starts(with: ["type", "path", "oflag", "mode", "queue"])
                    case "request": labels.starts(with: ["request", "delegate"])
                    default: true
                    }
                }
                if let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                   let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self),
                   matchesLabels(call.arguments.map { $0.label?.identifier?.name }),
                   isReader(call.calledExpression, types: owners) { return .init() }
                if let argument = token.parent?.as(DeclNameArgumentSyntax.self),
                   let reference = argument.parent?.parent?.as(DeclNameArgumentsSyntax.self),
                   matchesLabels(reference.arguments.map { $0.name.identifier?.name }),
                   let member = reference.parent?.parent?.as(MemberAccessExprSyntax.self),
                   isReader(ExprSyntax(member), types: owners) { return .init() }
            }
            if connectionMethods.contains(name), let member = token.parent?.parent?.as(MemberAccessExprSyntax.self),
               let base = member.base, isConstructor(base, of: ["NSURLConnection"]) { return .init() }
            guard accessNames.contains(name) || metadataReads.contains(name) || cReaders.contains(name) || cfFileReaders.contains(name) else { continue }
            guard name == "contentsOf", let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                  let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self), call.arguments.count == 1,
                  let member = call.calledExpression.as(MemberAccessExprSyntax.self),
                  member.declName.baseName.identifier?.name == "append", isArrayInput(argument.expression, arrayTypes: &candidates.arrayTypes, locations: locations) else { return .init() }
            candidates.appends.insert(position(member.declName.baseName))
        }
        return candidates.appends.isEmpty && candidates.initializers.isEmpty ? nil : candidates
    }

    private static let pathConstructors: [String: Set<String>] = [
        "path": ["DispatchIO"], "contentsOfMappedFile": ["NSData", "NSMutableData"], "request": ["NSURLConnection"]
    ]
    private static let connectionMethods: Set<String> = ["sendSynchronousRequest", "sendAsynchronousRequest"]

    private static func isConstructor(_ expression: ExprSyntax, of types: Set<String>) -> Bool {
        if let member = expression.as(MemberAccessExprSyntax.self) {
            if member.declName.baseName.text == "init" { return member.base.map { isConstructor($0, of: types) } ?? false }
            return types.contains(member.declName.baseName.text)
        }
        return expression.as(DeclReferenceExprSyntax.self).map { types.contains($0.baseName.text) } == true
    }

    // The Foundation overlay calls these methods directly. Objective-C task
    // factories appear as dynamic declarations even when their URL is loaded
    // from configuration and never spelled as a file path in Swift.
    private static let sessionReads: Set<String> = ["data", "bytes", "download", "dataTask", "downloadTask", "uploadTask", "dataTaskPublisher"]
    private static let sessionSymbols = sessionReads.map { "$sSo12NSURLSessionC10FoundationE" + String($0.utf8.count) + $0 }
    private static let dataPathInitializers = ["$sSo6NSDataC", "$sSo13NSMutableDataC"].flatMap { type in
        ["14contentsOfFile", "20contentsOfMappedFile"].map { type + $0 }
    }
    private static let requestValueProperties = [
        "3urlAA3URLVSg", "10httpMethodSSSg", "11cachePolicySo017NSURLRequestCacheD0V", "15timeoutIntervalSd",
        "8httpBodyAA4DataVSg", "19allHTTPHeaderFieldsSDyS2SGSg", "18networkServiceTypeSo019NSURLRequestNetworkdE0V",
        "23httpShouldHandleCookiesSb", "23httpShouldUsePipeliningSb"
    ].flatMap { property in ["vg", "vs"].map { "$s10Foundation10URLRequestV" + property + $0 } }

    // Foundation exposes these URL components as both properties and methods.
    // Omitting percentEncoded emits a separate default-argument function.
    private static let urlComponentAccessors = ["4path", "4host", "4user", "8password", "5query", "8fragment"].flatMap { name in
        let result = name == "4path" ? "SS" : "SSSg"
        let component = "$s10Foundation3URLV" + name
        let method = component + "14percentEncoded" + result + "Sb_tF"
        return [component + result + "vg", method, method + "fA_"]
    }

    // These Foundation operations inspect or pass through the URL or request.
    private static let urlValueFunctions = Set([
        "06isFileB0Sbvg", "13pathExtensionSSvg", "14absoluteStringSSvg", "08absoluteB0ACvg", "14relativeStringSSvg", "17lastPathComponentSSvg",
        "19_bridgeToObjectiveCSo5NSURLCyF", "6schemeSSSgvg", "4portSiSgvg"
    ].map { "$s10Foundation3URLV" + $0 } + [
        "3url11cachePolicy15timeoutIntervalAcA3URLV_So017NSURLRequestCacheE0VSdtcfC", "19_bridgeToObjectiveCSo12NSURLRequestCyF",
        "5value18forHTTPHeaderFieldSSSgSS_tF", "8setValue_18forHTTPHeaderFieldySSSg_SStF", "8addValue_18forHTTPHeaderFieldySS_SStF"
    ].map { "$s10Foundation10URLRequestV" + $0 } + urlComponentAccessors + requestValueProperties +
        ["fA0_", "fA1_"].map { "$s" + urlRequestInitializerUSR.dropFirst(2) + $0 })

    // Objective-C declaration types can spell effects before their result arrow.
    private static func formalParameters(in signature: Substring) -> (inputs: Substring, result: Substring)? {
        var start = signature.startIndex, depth = 0, genericDepth = 0
        for index in signature.indices {
            // A generic constraint can itself contain a complete function type.
            // Only a parenthesis outside that constraint can introduce formals.
            if signature[index] == "<" { genericDepth += 1; continue }
            if signature[index] == ">", index > signature.startIndex, signature[signature.index(before: index)] != "-" {
                genericDepth -= 1
                continue
            }
            guard genericDepth == 0 else { continue }
            if signature[index] == "(" {
                if depth == 0 { start = index }
                depth += 1
            } else if signature[index] == ")" {
                depth -= 1
                guard depth == 0 else { continue }
                var tail = signature[signature.index(after: index)...]
                for effect in [" async", " throws", " rethrows"] where tail.hasPrefix(effect) {
                    tail = tail.dropFirst(effect.count)
                    if tail.first == "(", let end = tail.firstIndex(of: ")") { tail = tail[tail.index(after: end)...] }
                }
                if tail.hasPrefix(" -> ") { return (signature[signature.index(after: start)..<index], tail.dropFirst(4)) }
            }
        }
        return nil
    }

    private static let urlOperand = try! NSRegularExpression(pattern: #"\b(?:(?:URL|NSURL|CFURL)\b(?!\.(?:Type|Protocol)\b)|(?:URLRequest|NSURLRequest|NSMutableURLRequest)\b(?!\.))"#)
    private static let cStringPointer = try! NSRegularExpression(pattern: #"\A(?:Swift\.)?Unsafe(?:Mutable)?Pointer<(?:Swift\.)?(?:CChar|Int8)>\z"#)

    /// A URL can arrive in a collection or through a provider closure.
    /// For C strings, require the pointer itself as a direct operand.
    static func takesFileOperand(_ signature: Substring, curried: Bool = false) -> Bool? {
        guard signature.contains("URL") || signature.contains("Pointer<") else { return false }
        guard let formals = formalParameters(in: signature) else { return nil }
        if curried {
            // Dynamic declarations separate the receiver from the argument list.
            // Check both, while leaving a function-valued result unexamined.
            guard let operands = formalParameters(in: formals.result), let receiver = containsFileOperand(formals.inputs),
                  let arguments = containsFileOperand(operands.inputs) else { return nil }
            return receiver || arguments
        }
        return containsFileOperand(formals.inputs)
    }

    private static func containsFileOperand(_ inputs: Substring) -> Bool? {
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
            guard !words.prefix(while: { $0.hasPrefix("@") }).contains("@out") else { return false }
            if argument.contains("URL") {
                let input = String(argument)
                if urlOperand.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)) != nil { return true }
            }
            guard !argument.contains("->"), var type = words.last, words.dropLast().allSatisfy({ $0.hasPrefix("@") }) else { return false }
            if let wrapper = ["Optional<", "Swift.Optional<"].first(where: type.hasPrefix), type.last == ">" {
                type = type.dropFirst(wrapper.count).dropLast()
            } else if type.last == "?" {
                type = type.dropLast()
            }
            let name = String(type)
            return cStringPointer.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
    }

    // These entry points inspect bytes already in memory. Use their exact
    // C identities and SDK thunks to keep similarly named callees opaque.
    private static let cStringValueFunctions: Set<String> = [
        "strlen", "strnlen", "strcmp", "strncmp", "$sSS7cStringSSSPys4Int8VG_tcfC",
        "$sSo6strlenySiSPys4Int8VGFTo", "$sSo7strnlenySiSPys4Int8VGSg_SitFTo",
        "$sSo6strcmpys5Int32VSPys4Int8VGSg_AGtFTo", "$sSo7strncmpys5Int32VSPys4Int8VGSg_AGSitFTo"
    ]
    private static let fileValueFunctions = urlValueFunctions.union(cStringValueFunctions)

    // Earlier captures kept symbol identities without complete formal argument
    // inventories. These exact SDK and standard-library entry points take no
    // file operand. Their caller's closures and other references are audited separately.
    private static let legacyValueReferences: Set<String> = [
        "$s10Foundation3URLV6stringACSgSSh_tcfC",
        "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC", "$sSa5countSivg",
        "$ss27_allocateUninitializedArrayySayxG_BptBwlF", "$sSa22_allocateUninitializedySayxG_SpyxGtSiFZ",
        "$sSaySayxGqd__c7ElementQyd__RszSTRd__lufC", "$ss10_expectEnd2of2isyx_5IndexQztSlRzlF",
        "$ss15ContiguousArrayVAByxGycfC", "$ss15ContiguousArrayV6appendyyxnF", "$ss15ContiguousArrayV15reserveCapacityyySiF",
        "$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF",
        "$ss18_fatalErrorMessage__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF"
    ]

    static func hasUnverifiedFileArguments(_ node: FunctionNode, in graph: DependencyGraph) -> Bool {
        guard node.fileOperandCallees == nil else { return false }
        if node.uncertainties.contains(SILParser.unparsedFunctionReference) { return true }
        return (node.compilerReferences ?? node.dependencies).contains {
            graph.functions[$0] == nil && !legacyValueReferences.contains($0) && !fileValueFunctions.contains($0) &&
                !SDKReceiverContracts.comparisonConsumers.contains($0)
        }
    }

    static func mayReadExternalFile(_ node: FunctionNode, in graph: DependencyGraph) -> Bool {
        // Follow captured callees through the graph. An opaque callee may read
        // the input even when neither its name nor its caller mentions a file.
        if node.fileOperandCallees?.contains(where: {
            graph.functions[$0] == nil && !fileValueFunctions.contains($0)
        }) == true { return true }
        if node.dynamicCallSignatures?.contains(where: { call in
            guard let type = call.range(of: " : "), call[type.upperBound...].contains(" -> ") else { return true }
            return takesFileOperand(call[type.upperBound...], curried: true) != false
        }) == true { return true }
        return node.dynamicDeclarations.contains { name in
            if name.hasPrefix("NSURLConnection.") {
                guard name == "NSURLConnection.start" || connectionMethods.contains(String(name.dropFirst("NSURLConnection.".count))) else { return false }
                return node.dynamicCallSignatures?.contains { $0.hasPrefix("objc_") && $0.contains(" " + name + "!foreign : ") } ?? true
            }
            if name == "NSData.init" || name == "NSMutableData.init" {
                // Both contentsOfFile and contentsOfMappedFile import as a single
                // String. Base64 and other in-memory overloads have distinct inputs.
                return node.dynamicCallSignatures?.contains {
                    $0.hasPrefix("objc_") && $0.contains(" " + name + "!initializer.foreign : ") &&
                        ($0.contains(" -> (String) ->") || $0.contains(" -> (String, NSData.ReadingOptions)"))
                } ?? true
            }
            if name.hasPrefix("URLSession.") {
                return sessionReads.contains(String(name.dropFirst("URLSession.".count)))
            }
            if name == "NSMutableAttributedString.read" || attributedTypes.contains(where: { name == $0 + ".init" }) {
                let signatures = node.dynamicCallSignatures?.filter { $0.contains(" " + name + "!") } ?? []
                return signatures.isEmpty || signatures.contains { $0.contains(" -> (URL,") || $0.contains(" -> (NSURL,") }
            }
            return metadataReads.contains(String(name.split(separator: ".").last ?? ""))
        } || (node.compilerReferences ?? node.dependencies).contains { symbol in
            if dataPathInitializers.contains(where: symbol.hasPrefix) { return true }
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
        private var comparisonSources = Set<String>()
        private var emptyPredicateFormats: [String: Set<SourceRegion>] = [:]
        private var comparisonShadows: Set<String>? = []
        private let formattingExtensions: Set<String>?
        private let typeRevisions: [[String: OwnershipTypeIndex]]
        private let reviewedWitnessImports: Bool
        private let runtimeModules: Set<String>?
        private let closedValueStorage: Bool
        private let reviewedWitnesses: [HelperOwnershipRuntimeWitnessReview]
        private let reviewedFiles: [HelperOwnershipRuntimeFileReview]
        private static let formattingProtocols: Set<String> = [
            "TextOutputStreamable", "CustomStringConvertible", "CustomDebugStringConvertible", "CustomReflectable"
        ]
        private(set) var hasUnlocatedDefault = false
        var changedPaths: Set<String>
        var repositoryModules: Set<String>

        init(changedPaths: Set<String>, repositoryModules: Set<String>, formattingExtensions: Set<String>? = nil,
             sourceRevisions: [[String: SwiftSourceSnapshot]] = [], reviewedWitnessImports: Bool = false,
             runtimeModules: Set<String>? = nil, reviewedWitnesses: [HelperOwnershipRuntimeWitnessReview] = [],
             reviewedFiles: [HelperOwnershipRuntimeFileReview] = []) {
            self.changedPaths = changedPaths
            self.repositoryModules = repositoryModules
            self.formattingExtensions = formattingExtensions
            self.reviewedWitnessImports = reviewedWitnessImports
            self.runtimeModules = runtimeModules
            self.reviewedWitnesses = reviewedWitnesses
            self.reviewedFiles = reviewedFiles
            closedValueStorage = sourceRevisions.count == 2 && sourceRevisions.allSatisfy { !$0.isEmpty } &&
                XCTestRuntimeEffects.closedValueStorage(sourceRevisions.map { Array($0.values) })
            typeRevisions = sourceRevisions.map { revision in
                Dictionary(grouping: revision.keys) { String($0.prefix { $0 != ":" }) }.mapValues { keys in
                    OwnershipTypeIndex(keys.compactMap { revision[$0] }, module: String(keys[0].prefix { $0 != ":" }))
                }
            }
        }

        /// Shared SDK thunks merge captures from independent test processes.
        /// Only a complete, reviewed runner import closure can separate them.
        /// Missing origins or a bridge-capable module in this runner still fail.
        func verifiesBridgeOrigins(_ origins: Set<String>?, modules: Set<String>) -> Bool {
            guard let origins, !origins.isEmpty else { return false }
            let active = reviewedWitnessImports ? runtimeModules.map(origins.intersection) ?? origins : origins
            return !active.isEmpty && active.isSubset(of: modules)
        }

        /// Dispatch tables are merged across all captured processes. A complete
        /// reviewed import inventory can discard candidates contributed only by
        /// another process. Explicit references (including escaped callbacks)
        /// always survive, even when the callee was captured elsewhere.
        func runtimeDependencies(of node: FunctionNode, in graph: DependencyGraph) -> Set<String> {
            guard reviewedWitnessImports, let runtimeModules, !runtimeModules.isEmpty,
                  let references = node.compilerReferences else { return node.dependencies }
            let closedComparisons = !hasUnverifiedRuntimeWitness(node, in: graph)
            let reviewedSymbols = reviewedWitnessSymbols(in: node)
            return node.dependencies.filter { id in
                // The verified substitutions close these SDK value/collection
                // witnesses. Walking an uninstantiated serialized body would
                // expand its generic dispatch to unrelated conformances. Input
                // producers and callback references remain caller dependencies.
                if closedComparisons && references.contains(id) &&
                    (SDKReceiverContracts.consumesComparisonWitness(id) || reviewedSymbols.contains(id)) { return false }
                if references.contains(id) { return true }
                guard let origins = graph.functions[id]?.captureModules, !origins.isEmpty else { return true }
                return !origins.isDisjoint(with: runtimeModules)
            }
        }

        func hasClosedImportedEnumEquality(_ node: FunctionNode) -> Bool {
            guard reviewedWitnessImports, let runtimeModules, !runtimeModules.isEmpty,
                  let operand = SDKReceiverContracts.importedEnumEqualityWitnesses[node.id],
                  comparisonShadows?.isDisjoint(with: operand.split(separator: ".").map(String.init)) == true,
                  let origins = node.captureModules, !origins.isDisjoint(with: runtimeModules),
                  node.regions.isEmpty, node.dynamicDeclarations.isEmpty, node.uncertainties.isEmpty,
                  node.hasModeledDiscoveryInstructions == true, node.stateAccesses == [],
                  node.receiverIndirectErrorEffects == [],
                  node.compilerReferences == [SDKReceiverContracts.rawRepresentableEquality],
                  node.dependencies == node.compilerReferences,
                  node.receiverGenericCalls == [SDKReceiverContracts.rawRepresentableEquality + "\t" + operand] else { return false }
            return true
        }

        func verifiedFoundationOperands(in node: FunctionNode) -> Set<String> {
            let reviewed = reviewedWitnessSymbols(in: node)
            guard reviewedWitnessImports, closedValueStorage, let calls = node.receiverGenericCalls,
                  let shadows = comparisonShadows, !node.regions.isEmpty,
                  node.regions.allSatisfy({ comparisonSources.contains($0.path) }) else { return reviewed }
            return reviewed.union((node.compilerReferences ?? []).filter { symbol in
                // The concrete String bridge has no generic substitutions.
                // Its NSString operand still needs the complete, two-revision
                // proof excluding project Foundation storage subclasses.
                if symbol == SDKReceiverContracts.stringFromObjectiveC {
                    return shadows.isDisjoint(with: ["String", "NSString", "Swift", "Foundation"])
                }
                guard symbol.contains("BridgeFromObjectiveC"), SDKReceiverContracts.generic.contains(symbol) else { return false }
                let prefix = symbol + "\t"
                let arguments = calls.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
                return !arguments.isEmpty && arguments.allSatisfy { arguments in
                    guard let names = SDKReceiverContracts.closedCollectionBridgeTypes(arguments, for: symbol) else { return false }
                    return names.allSatisfy { $0.split(separator: ".").allSatisfy { !shadows.contains(String($0)) } }
                }
            })
        }

        static func formattingExtensionTypes(in revisions: [[String: SwiftSourceSnapshot]], runnerKeys: Set<String>,
                                             reviewedWitnessImports: Bool = false) -> Set<String>? {
            var owners = Set<String>()
            for revision in revisions {
                let runner = revision.filter { runnerKeys.contains($0.key) }
                guard runner.values.allSatisfy({ $0.units.allSatisfy {
                    $0.receiverUnsupportedImports.map { reviewedWitnessImports || $0.isEmpty } == true
                } }) else { return nil }
                guard runner.values.contains(where: { $0.identifierNames?.isDisjoint(with: formattingProtocols) != true }) else { continue }
                let modules = Dictionary(grouping: runner.keys) { String($0.prefix { $0 != ":" }) }
                for (module, keys) in modules {
                    let index = OwnershipTypeIndex(keys.compactMap { runner[$0] }, module: module)
                    guard let extensions = index.extendedSDKTypes() else { return nil }
                    owners.formUnion(extensions)
                }
            }
            return owners
        }

        private static func dictionaryViewShadows(_ names: Set<String>, in source: SwiftSourceSnapshot, index: OwnershipTypeIndex?) -> Set<String> {
            let views = names.intersection(SDKReceiverContracts.dictionaryViewNames)
            guard !views.isEmpty, let members = source.dispatchMembers else { return views }
            // An extension can introduce a nested type through a dictionary alias in another file.
            let nested = Set(members.map(SDKTestHelperSyntax.canonicalName)).union(source.units.filter { $0.kind == "type" }
                .map { SDKTestHelperSyntax.canonicalName($0.scope) })
            var shadows = Set<String>()
            for unit in source.units where unit.kind == "extension" {
                let owner = SDKTestHelperSyntax.canonicalName(unit.scope)
                let declarations = views.filter { nested.contains(owner + "." + $0) }
                guard !declarations.isEmpty else { continue }
                if index?.isProjectNominal(owner, in: source) == true { continue }
                if let type = SwiftSourceSnapshot.nominalTypeName(owner),
                   case .nominal? = source.ownershipTypeBindings?[type]?.kind { continue }
                shadows.formUnion(declarations)
            }
            return shadows
        }

        static func valueLifetimeBlocker(in source: SwiftSourceSnapshot, path: String,
                                        reviewedActorImports: Bool = false,
                                        reviewedSDKCleanup: Bool = false,
                                        reviewedRuntimeQueries: Bool = false,
                                        reviewedTestingImports: Bool = false) -> String? {
            // A release inside an SDK collection, an erased value or a closure
            // can run a deinitializer or an SDK cleanup callback without a
            // captured call edge. The SIL lifetime flag is not a complete typed
            // destruction proof. Until such a proof exists, authenticate absence
            // in *both* complete runner revisions before applying an ownership exclusion.
            // @retroactive is a compiler conformance modifier. Older
            // inventories label it as an unresolved attribute, but it
            // cannot synthesize a destructor or any other declaration.
            let onlyConformanceModifiers = source.helperDeclarationsComplete == false &&
                source.helperDeclarationIssues?.isEmpty == false &&
                source.helperDeclarationIssues?.allSatisfy({ $0.kind == "unresolved-attribute" && $0.spelling == "@retroactive" }) == true
            let onlyReviewedActors = reviewedActorImports && source.helperDeclarationIssues?.isEmpty == false &&
                source.helperDeclarationIssues?.allSatisfy({
                    $0.kind == "unresolved-global-actor" && ["@MainActor", "@Swift.MainActor"].contains($0.spelling)
                }) == true
            // The version 3 Testing review authenticates the captured runner,
            // imports and unchanged declarations at both revisions. These SDK
            // macros and the global actor do not waive destruction checks.
            let onlyReviewedTesting = reviewedTestingImports && supportsTestingImports(in: source) &&
                source.helperDeclarationIssues?.isEmpty == false && source.helperDeclarationIssues?.allSatisfy({ issue in
                    switch issue.kind {
                    case "unresolved-attribute": ["@Test", "@Testing.Test", "@Suite", "@Testing.Suite"].contains(issue.spelling)
                    case "expression-macro": ["#expect", "#require"].contains(issue.spelling)
                    case "unresolved-global-actor": ["@MainActor", "@Swift.MainActor"].contains(issue.spelling)
                    default: false
                    }
                }) == true
            guard source.helperDeclarationsComplete == true || onlyConformanceModifiers || onlyReviewedActors || onlyReviewedTesting,
                  let members = source.dispatchMembers, let identifiers = source.identifierNames else {
                return "Missing runner value-lifetime evidence in " + path
            }
            if members.contains(where: { $0.hasSuffix(".deinit") }) {
                return "Runner value destruction can invoke a project deinitializer in " + path
            }
            if !identifiers.isDisjoint(with: ["XCTestObservation", "XCTestObservationCenter"]) {
                return "Runner events can invoke an unmodeled XCTest observer in " + path
            }
            // Runtime-created classes or changed isa/method tables invalidate
            // the source hierarchy used by positive SDK value contracts.
            if identifiers.contains(where: { name in
                if reviewedRuntimeQueries && ["class_getClassMethod", "class_getInstanceMethod"].contains(name) { return false }
                return ["objc_", "class_", "object_", "method_", "protocol_", "ivar_", "imp_"].contains(where: name.hasPrefix)
            }) {
                return "Runner runtime metadata can invoke unmodeled callbacks in " + path
            }
            // CF/CG owners can store project C callbacks in their runtime
            // objects. Even assigning nil to an Optional, erasing an owner to
            // Any, or leaving scope can invoke one registered by another test.
            // Checking calls in the consumer therefore cannot close this edge.
            // Keep only the plain geometry value types inside the supported
            // boundary; do not enumerate individual callback APIs or consumers.
            let geometry: Set<String> = ["CGFloat", "CGPoint", "CGSize", "CGRect", "CGVector", "CGAffineTransform"]
            let opaqueOwner = identifiers.contains {
                ($0.hasPrefix("CF") || $0.hasPrefix("CG")) && !geometry.contains($0)
            }
            // UIKit/Core Animation teardown can detach retained children and
            // enter project lifecycle overrides without a call in the releasing
            // test. Keep these owner families opaque, including subclasses,
            // aliases and inferred constructor results in either revision.
            // Import/namespace names, Swift unsigned integers (also prefixed
            // UI) and plain geometry structs own no callbacks.
            let uiValues: Set<String> = ["UInt", "UInt8", "UInt16", "UInt32", "UInt64", "UInt128",
                                         "UIEdgeInsets", "UIDirectionalEdgeInsets", "UIOffset", "CATransform3D"]
            let opaqueUI = identifiers.contains { name in
                guard !uiValues.contains(name), !["UIKit", "UI", "CA"].contains(name) else { return false }
                return name.hasPrefix("UI") || name.hasPrefix("CA")
            }
            // Foundation no-copy buffers and pointer collections can also own
            // Swift or C cleanup callbacks. Include initializer references and
            // aliases, not just call syntax. Unmanaged/pointer construction
            // cannot establish a closed lifetime either, including cast or C-function aliases.
            // Legacy C factories can infer the table and callback struct types,
            // never spelling NSMapTable/NSHashTable or an unsafe pointer type.
            // Include their zoned/copy variants and callback struct references;
            // erased or collection-held owners still invoke cleanup on release.
            let pointerTables = ["NSMapTable", "NSHashTable", "NSCreateMapTable", "NSCreateHashTable",
                                 "NSCopyMapTable", "NSCopyHashTable"]
            let opaqueStorage = identifiers.contains {
                ["bytesNoCopy", "deallocator", "Unmanaged", "OpaquePointer", "unsafeBitCast", "unsafeDowncast", "convention"].contains($0) ||
                    pointerTables.contains(where: $0.hasPrefix) ||
                    $0.hasPrefix("NSPointer") || $0.hasPrefix("Unsafe") || $0.hasPrefix("AutoreleasingUnsafe") || $0.hasPrefix("withUnsafe")
            }
            // Releasing an I/O owner can run a Dispatch cleanup handler or
            // close a writer and notify a separately registered reader. Keep
            // handles, pipes and streams opaque, including inferred owners,
            // aliases and stored constructor references. Foundation can also
            // re-export Dispatch without an explicit import.
            let ioOwners: Set<String> = ["DispatchIO", "OS_dispatch_io", "FileHandle", "NSFileHandle", "Pipe", "NSPipe",
                                         "Stream", "NSStream", "InputStream", "NSInputStream", "OutputStream", "NSOutputStream"]
            let opaqueIO = !identifiers.isDisjoint(with: ioOwners) || identifiers.contains { $0.hasPrefix("dispatch_io_") }
            // Swift KVO handles deregister on release, dispatching removeObserver
            // to the observed object. Async stream iterators invoke termination
            // handlers on destruction. Assigning nil, erasing an owner or
            // leaving scope has no compiler edge to these callbacks. Include
            // registration and hook spellings so inferred handles, method
            // references and Objective-C selector aliases cannot evade the
            // complete-runner lifetime check. Old captures already retain this
            // identifier/selector evidence; no source-only purity backfill is needed.
            // NSCache teardown evicts its entries and can enter a separately
            // registered delegate. Keep the owner and eviction hooks opaque:
            // an erased cache release has no explicit SDK call to audit.
            let callbackLifetime: Set<String> = ["NSKeyValueObservation", "observe", "removeObserver",
                                                "AsyncStream", "AsyncThrowingStream", "onTermination", "cleanupHandler",
                                                "closeOnDealloc", "readabilityHandler", "writeabilityHandler",
                                                "NSCache", "NSCacheDelegate", "willEvictObject"]
            let lifetimeNames = Set(identifiers.map(SDKTestHelperSyntax.canonicalName)).union(
                (source.ownershipElementDispatch?.selectors ?? []).compactMap {
                    SDKTestHelperSyntax.canonicalName($0).split(separator: ".").last.map(String.init)
                })
            if !reviewedSDKCleanup && (opaqueOwner || opaqueUI || opaqueStorage || opaqueIO || !lifetimeNames.isDisjoint(with: callbackLifetime)) {
                return "Runner value destruction can invoke an unmodeled SDK cleanup callback in " + path
            }
            return nil
        }

        static func supportsTestingImports(in source: SwiftSourceSnapshot) -> Bool {
            source.helperImportsLocal == true && source.units.allSatisfy {
                $0.receiverUnsupportedImports?.isSubset(of: ["import Testing", "import XCUIAutomation"]) == true
            }
        }

        /// Source coordinates in the compiled graph are head coordinates. Pair
        /// historical readers by declaration identity, never by their old lines.
        mutating func record(base: SwiftSourceSnapshot?, head: SwiftSourceSnapshot, path: String, reuseFileBindings: Bool = false, graph: DependencyGraph? = nil, module: String? = nil) -> String? {
            guard let current = head.ownershipFileObservations, base == nil || base?.ownershipFileObservations != nil else {
                return "Missing runtime file-access evidence for " + path
            }
            let snapshots = [base, head].compactMap { $0 }
            for (revision, source) in snapshots.enumerated() {
                if let names = source.ownershipDeclaredNames, source.helperImportsLocal == true {
                    comparisonShadows?.formUnion(names.intersection(SDKReceiverContracts.comparisonBindingNames))
                    let indices = typeRevisions.count == 2 ? typeRevisions[base == nil ? 1 : revision] : [:]
                    let index: OwnershipTypeIndex?
                    if let module { index = indices[module] }
                    else {
                        let matching = indices.values.filter { $0.sources.contains { $0.units.first?.region.path == path } }
                        index = matching.count == 1 ? matching.first : nil
                    }
                    comparisonShadows?.formUnion(Self.dictionaryViewShadows(names, in: source, index: index))
                } else { comparisonShadows = nil }
            }
            if snapshots.allSatisfy({ $0.units.allSatisfy {
                $0.receiverUnsupportedImports.map { reviewedWitnessImports || $0.isEmpty } == true
            } }) {
                comparisonSources.insert(path)
                if let base, head.receiverPhysicalLocations == true, base.receiverPhysicalLocations == true {
                    let historical = Dictionary(grouping: base.units, by: \.key)
                    for unit in head.units where unit.kind == "function" {
                        guard let peers = historical[unit.key], peers.count == 1, let old = peers.first,
                              Self.hasOnlyClosedPredicateFormats(unit, in: head, allowStringParameters: reviewedWitnessImports && closedValueStorage),
                              Self.hasOnlyClosedPredicateFormats(old, in: base, allowStringParameters: reviewedWitnessImports && closedValueStorage) else { continue }
                        emptyPredicateFormats[path, default: []].insert(unit.region)
                    }
                }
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
                          [".init(url:)", ".init(filename:)", ".init(contentsOfMappedFile:)"].contains(where: body.name.hasSuffix),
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
            // A default argument has the parameter's source location, which
            // also intersects its entire enclosing declaration. Do not inherit
            // that declaration's file reads when this separately captured body
            // only constructs a value. Missing or opaque instruction evidence,
            // calls, state accesses and cleanup still require the source audit.
            if node.name.hasPrefix("default argument "),
               node.hasModeledDiscoveryInstructions == true, node.mayDestroyValue == false,
               node.compilerReferences == [], node.dependencies.isEmpty,
               node.dynamicDeclarations.isEmpty, node.uncertainties.isEmpty,
               node.stateAccesses == [], node.receiverErrorEffects == [],
               node.receiverIndirectErrorEffects == [] { return false }
            return node.regions.contains { location in
                regions[location.path]?.contains(where: location.intersects) == true
            }
        }

        private static func hasOnlyClosedPredicateFormats(_ unit: SourceUnit, in source: SwiftSourceSnapshot, allowStringParameters: Bool = false) -> Bool {
            if source.helperImportsLocal == true,
               source.ownershipPredicateAudit?.literalConstructorRegions?.contains(unit.region) == true { return true }
            if allowStringParameters, source.helperImportsLocal == true,
               source.ownershipPredicateAudit?.stringParameterConstructorRegions?.contains(unit.region) == true { return true }
            // Reuse the authenticated call-arity inventory. A bare initializer
            // reference or another format call cannot authenticate an SDK
            // varargs invocation merely because one empty constructor exists.
            guard source.helperImportsLocal == true, source.ownershipPredicateAudit != nil,
                  let references = source.helperReferences else { return false }
            let calls = references.filter { signature, uses in
                signature.contains("(format:") && (uses.callers.contains(unit.region.startLine) ||
                    uses.unsupportedLines.contains { unit.region.startLine <= $0 && $0 <= unit.region.endLine })
            }
            return !calls.isEmpty && calls.allSatisfy { signature, uses in
                signature == "NSPredicate(format:)" && uses.declarations.isEmpty &&
                    uses.callers.contains(unit.region.startLine) &&
                    (!uses.unsupported || !uses.unsupportedLines.isEmpty) &&
                    !uses.unsupportedLines.contains { unit.region.startLine <= $0 && $0 <= unit.region.endLine }
            }
        }

        func hasUnverifiedRuntimeWitness(_ node: FunctionNode, in graph: DependencyGraph, verifiedBridges: Set<String> = []) -> Bool {
            let reviewed = reviewedWitnessSymbols(in: node)
            let consumers = (node.compilerReferences ?? node.dependencies).filter { symbol in
                guard SDKReceiverContracts.consumesRuntimeWitness(symbol) else { return false }
                if verifiedBridges.contains(symbol) { return false }
                if reviewed.contains(symbol) { return false }
                if symbol.hasPrefix("$sSo11NSPredicateC10FoundationE6format"),
                   comparisonShadows?.isDisjoint(with: ["NSPredicate", "Foundation", "String", "StringLiteralType", "Swift"]) == true,
                   !node.regions.isEmpty,
                   node.regions.allSatisfy({ region in
                       emptyPredicateFormats[region.path]?.contains { owner in
                           owner.startLine <= region.startLine && region.endLine <= owner.endLine
                       } == true
                   }) { return false }
                return true
            }
            guard !consumers.isEmpty else { return false }
            guard let calls = node.receiverGenericCalls else { return true }
            let shadows: Set<String>
            if SDKReceiverContracts.collections.contains(node.id), node.regions.isEmpty {
                // A serialized standard-library body such as Collection.map
                // has no project source. Its ContiguousArray<T> is bound in Swift.
                shadows = []
            } else if reviewedWitnessImports, node.regions.isEmpty,
                      !repositoryModules.contains(node.module),
                      let origins = node.captureModules, !origins.isEmpty,
                      let runtimeModules, origins.isSubset(of: runtimeModules),
                      let comparisonShadows {
                // Build-time SIL from a pinned package need not have checkout-
                // relative locations. Version 4 reviews authenticate bindings
                // in these exact compiled dependency bodies as well as imports.
                // This supplies identity only; every operand still needs a
                // closed SDK contract below. Never apply it to an unlocated
                // repository body or a body captured in another process.
                shadows = comparisonShadows
            } else {
                guard let comparisonShadows, let imports = graph.compilerImplicitImports?[node.module],
                      (reviewedWitnessImports || imports.isSubset(of: SDKTestHelperSyntax.trustedCallerModules)), !node.regions.isEmpty,
                      node.regions.allSatisfy({ comparisonSources.contains($0.path) }) else { return true }
                shadows = comparisonShadows
            }
            return consumers.contains { symbol in
                let prefix = symbol + "\t"
                let uses = Set(calls.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
                // Diagnostic sites are sparse but can corroborate another
                // substitution in an older or incomplete generic-call inventory.
                let sites = (node.assertionFormattingSites ?? []).filter { $0.hasPrefix(prefix) }
                guard !uses.isEmpty, sites.allSatisfy({ site in
                    let fields = site.dropFirst(prefix.count).split(separator: "\t", maxSplits: 1)
                    return fields.count == 2 && uses.contains(String(fields[0]))
                }) else { return true }
                return uses.contains { arguments in
                    guard let names = SDKReceiverContracts.runtimeWitnessTypeNames(arguments, for: symbol,
                        formattingExtensions: formattingExtensions,
                        reviewedStorage: reviewedWitnessImports && node.regions.isEmpty && !repositoryModules.contains(node.module)) else { return true }
                    return names.contains { name in
                        name.split(separator: ".").contains { shadows.contains(String($0)) }
                    }
                }
            }
        }

        /// These contracts apply only after the enclosing comparison review
        /// matches. They cannot waive repository source, file, selector, KVC or
        /// callback checks. Explicit operand producers stay in the call graph.
        func reviewedWitnessSymbols(in node: FunctionNode) -> Set<String> {
            guard reviewedWitnessImports, node.regions.isEmpty, !repositoryModules.contains(node.module),
                  let origins = node.captureModules, let runtimeModules, !origins.isDisjoint(with: runtimeModules),
                  let review = reviewedWitnesses.first(where: { $0.caller == node.id }), review.matches(node) else { return [] }
            return Set(review.symbols)
        }

        func hasReviewedFileInputs(_ node: FunctionNode) -> Bool {
            guard reviewedWitnessImports, node.regions.isEmpty, !repositoryModules.contains(node.module),
                  let origins = node.captureModules, let runtimeModules, !origins.isDisjoint(with: runtimeModules),
                  let review = reviewedFiles.first(where: { $0.caller == node.id }) else { return false }
            return review.matches(node)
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
