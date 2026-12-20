// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SwiftParser
import SwiftSyntax

/// These SDK entry points can invoke project callbacks without a captured
/// call edge to the observer, override or protocol implementation.
enum XCTestFoundationCallbacks {
    static let coders = ["JSONDecoder.decode": "JSONDecoder", "JSONEncoder.encode": "JSONEncoder",
                         "PropertyListDecoder.decode": "PropertyListDecoder", "PropertyListEncoder.encode": "PropertyListEncoder"]

    private static let callbacks: Set<String> = [
        "NSObject.copy", "NSObject.mutableCopy", "NSCopying.copy", "NSMutableCopying.mutableCopy",
        "Operation.start", "Operation.main", "BlockOperation.main", "OperationQueue.addOperation", "OperationQueue.addOperations",
        // Posting can enter observers registered by a separate test root.
        "NotificationCenter.post", "NotificationQueue.enqueue",
        "DistributedNotificationCenter.post", "DistributedNotificationCenter.postNotificationName",
        // Execution and invalidation can enter callbacks stored by another root.
        "RunLoop.run", "RunLoop.acceptInput", "Timer.fire", "Timer.invalidate",
        "NSKeyedArchiver.archivedData", "NSKeyedArchiver.archiveRootObject", "NSKeyedUnarchiver.unarchiveObject",
        "NSKeyedUnarchiver.unarchivedObject", "NSKeyedUnarchiver.unarchiveTopLevelObjectWithData"
    ]
    private static let codingMethods: Set<String> = ["decodeObject", "decodeTopLevelObject", "encodeObject",
        "encodeRootObject", "encodeConditionalObject", "encodeBycopyObject", "encodeByrefObject"]
    private static let codingOwners: Set<String> = ["NSCoder", "NSKeyedArchiver", "NSKeyedUnarchiver"]
    private static let arrayCollections: Set<String> = ["NSArray", "NSMutableArray"]
    static let noncopyingArrayInitializers = Set(arrayCollections.flatMap { owner in
        let prefix = "$sSo" + String(owner.count) + owner + "C5arrayABSayypG_"
        return [prefix + "tcfC", prefix + "tcfcTO"]
    })
    private static let objectCollections: Set<String> = ["NSArray", "NSMutableArray", "NSDictionary", "NSMutableDictionary",
        "NSSet", "NSMutableSet", "NSCountedSet", "NSOrderedSet", "NSMutableOrderedSet", "NSHashTable", "NSMapTable", "NSCache"]
    // Inherited SDK implementations can call a subclass's primitive accessors
    // without a caller edge to that override (for example NSString.isEqual(to:)
    // calls length/character(at:)). A nominal Foundation receiver is not a
    // closed implementation, including for constructors that copy another value.
    private static let primitiveValueOwners: Set<String> = [
        "NSString", "NSMutableString", "NSData", "NSMutableData", "NSDate", "NSNumber", "NSDecimalNumber", "NSValue",
        "NSAttributedString", "NSMutableAttributedString", "NSCharacterSet", "NSMutableCharacterSet",
        "NSCalendar", "NSLocale", "NSTimeZone", "NSURL", "NSError"
    ]
    private static let errorBridgeSymbols = [
        "_convertErrorToNSError", "_convertNSErrorToError", "_bridgeNSErrorToError"
    ].map { "$s10Foundation" + String($0.utf8.count) + $0 } + ["_swift_stdlib_bridgeErrorToNSError"]
    private static let collectionValueMethods: Set<String> = ["count", "class", "superclass", "capacity", "weakObjects",
        "strongToStrongObjects", "strongToWeakObjects", "weakToStrongObjects", "weakToWeakObjects"]
    private static let collectionInitializerSymbols = objectCollections.flatMap { owner in
        let prefix = "$sSo" + String(owner.count) + owner + "C"
        // Noncopying arrays still bridge their elements. Those overloads have
        // a separate source-module proof below; copyItems always needs coverage.
        let members = arrayCollections.contains(owner) ? ["5array9copyItems", "5coder"] :
            ["array", "objects", "object", "set", "dictionary", "orderedSet", "coder"].map { String($0.count) + $0 }
        return members.map { prefix + $0 }
    } + ["$sSo12NSDictionaryC10FoundationE17dictionaryLiteral"]
    private static let codingOverlays: [String: [String]] = [
        "NSCoder": ["decodeObject", "decodeTopLevelObject", "decodeArrayOfObjects", "decodeDictionary"],
        "NSKeyedArchiver": ["encodeEncodable"],
        "NSKeyedUnarchiver": ["decodeDecodable", "decodeTopLevelDecodable", "unarchiveTopLevelObjectWithData",
                              "unarchivedObject", "unarchivedArrayOfObjects", "unarchivedDictionary"]
    ]
    private static let codingOverlaySymbols: [String] = codingOverlays.flatMap { owner, methods in
        let prefix = "$sSo" + String(owner.count) + owner + "C10FoundationE"
        return methods.map { prefix + String($0.count) + $0 }
    }
    private static let coderMethodSymbols = coders.map { declaration, owner in
        let method = String(declaration.dropFirst(owner.count + 1))
        return "$s10Foundation" + String(owner.count) + owner + "C" + String(method.count) + method
    }

    // These owners can invoke callbacks stored in the receiver or its operands.
    // A Progress can propagate changes to another progress object; a formatter
    // or measurement can enter a UnitConverter hidden in a cached unit. An
    // item provider enters writing/reading protocols and stored load handlers.
    // Its initializer already invokes writableTypeIdentifiersForItemProvider.
    // Keep the entire owner boundary opaque rather than listing individual methods.
    private static func ownsCallbacks(_ owner: String) -> Bool {
        owner == "NSItemProvider" || owner == "NSItemProviderWriting" || owner == "NSItemProviderReading" ||
            owner == "Progress" || owner == "NSProgress" || owner == "Measurement" || owner == "NSMeasurement" ||
            owner == "Dimension" || owner == "NSDimension" || owner.hasPrefix("Unit") || owner.hasPrefix("NSUnit") ||
            owner.hasSuffix("Formatter")
    }

    private static func ownedCallbackReference(_ symbol: String) -> Bool {
        // Measurement's generic operations are Swift function_refs. Imported
        // allocating/forwarding thunks and method references carry the Clang
        // owner instead, including NSMeasurementFormatter's Swift overlays.
        let encoded: Substring
        if symbol.hasPrefix("$sSo") { encoded = symbol.dropFirst(4) }
        else if symbol.hasPrefix("$s10Foundation") { encoded = symbol.dropFirst(14) }
        else { return false }
        let digits = encoded.prefix(while: \.isNumber)
        guard let count = Int(digits), count > 0, encoded.count > digits.count + count else { return false }
        let owner = encoded.dropFirst(digits.count).prefix(count)
        let kind = encoded.dropFirst(digits.count + count).first
        guard kind == "C" || kind == "V" else { return false }
        return ownsCallbacks(String(owner))
    }

    private static func mentionsCallbackType(_ type: String) -> Bool {
        // This is a veto, never a proof of SDK identity: a shadowed spelling
        // may retain extra coverage but cannot make an exclusion safe.
        type.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.contains { ownsCallbacks(String($0)) }
    }

    struct CodingSite: Codable, Hashable, Sendable {
        let call: String
        let bindings: Set<String>
        var context: String? = nil
    }

    /// Trust the default SDK strategy only on a freshly constructed coder with
    /// an explicitly identified standard-library operand. A stored decoder may
    /// have a custom key/data/date strategy even for an otherwise stock type.
    static func codingSites(in identifiers: [String: [TokenSyntax]], locations: SourceLocationConverter, path: String) -> [CodingSite]? {
        var result: [CodingSite] = []
        for method in ["encode", "decode"] {
            for token in identifiers[method] ?? [] {
                guard let member = token.parent?.parent?.as(MemberAccessExprSyntax.self),
                      member.declName.baseName.id == token.id,
                      let call = member.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == member.id,
                      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
                      let receiver = member.base?.as(FunctionCallExprSyntax.self), receiver.arguments.isEmpty,
                      receiver.trailingClosure == nil, receiver.additionalTrailingClosures.isEmpty else { continue }
                let written = receiver.calledExpression.trimmedDescription
                let owner = written.hasPrefix("Foundation.") ? String(written.dropFirst("Foundation.".count)) : written
                let decl = owner + "." + method
                guard coders[decl] == owner, let first = call.arguments.first, first.label == nil else { continue }
                var bindings: Set<String> = [owner == written ? owner : "Foundation"]
                if method == "decode" {
                    guard call.arguments.count == 2, call.arguments.last?.label?.text == "from",
                          let meta = first.expression.as(MemberAccessExprSyntax.self), meta.declName.baseName.text == "self",
                          let type = meta.base, let binding = scalarBinding(type.trimmedDescription) else { continue }
                    bindings.insert(binding)
                } else {
                    guard call.arguments.count == 1, let binding = encodedScalarBinding(first.expression, at: Syntax(call)) else { continue }
                    bindings.insert(binding)
                }
                result.append(CodingSite(call: decl + "\t" + SDKReceiverCallSyntax.point(for: token, locations: locations, path: path),
                                         bindings: bindings, context: codingContext(of: Syntax(call))))
            }
        }
        return result.isEmpty ? nil : result
    }

    /// Keep the compiled head coordinate, but pair callers by their tokens and
    /// lexical owner. Unrelated edits before the caller can move every SIL line.
    private static func codingContext(of call: Syntax) -> String? {
        var parts: [String] = [], node = call.parent
        var hasFunction = false
        while let current = node {
            if current.is(FunctionDeclSyntax.self) {
                hasFunction = true
                parts.append(contentsOf: current.tokens(viewMode: .sourceAccurate).map(\.text))
            } else if let group = current.asProtocol(DeclGroupSyntax.self) {
                parts.append(contentsOf: current.tokens(viewMode: .sourceAccurate)
                    .prefix { $0.position < group.memberBlock.leftBrace.position }.map(\.text))
            }
            node = current.parent
        }
        return hasFunction ? XcodeGraphCache.digest(Data(parts.joined(separator: "\u{0}").utf8)) : nil
    }

    private static func scalarBinding(_ spelling: String) -> String? {
        if XCTestPredicateDispatch.scalarTypes.contains(spelling) { return spelling }
        if spelling.hasPrefix("Swift."), XCTestPredicateDispatch.scalarTypes.contains(String(spelling.dropFirst(6))) { return "Swift" }
        return nil
    }

    private static func encodedScalarBinding(_ value: ExprSyntax, at use: Syntax) -> String? {
        if value.is(IntegerLiteralExprSyntax.self) { return "IntegerLiteralType" }
        if value.is(FloatLiteralExprSyntax.self) { return "FloatLiteralType" }
        if value.is(BooleanLiteralExprSyntax.self) { return "BooleanLiteralType" }
        if value.as(StringLiteralExprSyntax.self)?.representedLiteralValue != nil { return "StringLiteralType" }
        guard let token = XCTestPredicateDispatch.binding(of: value, at: use, allowMutableLocal: true) else { return nil }
        let type = token.parent?.as(FunctionParameterSyntax.self)?.type ?? token.parent?.parent?.as(PatternBindingSyntax.self)?.typeAnnotation?.type
        return type.flatMap { scalarBinding($0.trimmedDescription) }
    }

    static func verifiedSites(base: [String: SwiftSourceSnapshot], head: [String: SwiftSourceSnapshot], keys: Set<String>,
                              imports: [String: Set<String>]?) -> [String: Set<String>] {
        guard keys.contains(where: { head[$0]?.ownershipCodingSites != nil }) else { return [:] }
        var shadows = Set<String>()
        for key in keys {
            for source in [base[key], head[key]].compactMap({ $0 }) {
                guard source.helperImportsLocal == true, let names = source.ownershipDeclaredNames else { return [:] }
                shadows.formUnion(names)
            }
        }
        var result: [String: Set<String>] = [:]
        for key in keys {
            let module = String(key.prefix { $0 != ":" })
            guard imports?[module]?.isSubset(of: SDKTestHelperSyntax.trustedCallerModules) == true,
                  let old = base[key], let new = head[key], old.receiverPhysicalLocations == true, new.receiverPhysicalLocations == true,
                  [old, new].allSatisfy({ $0.units.allSatisfy { $0.receiverUnsupportedImports?.isEmpty == true } }),
                  let before = old.ownershipCodingSites, let after = new.ownershipCodingSites else { continue }
            for site in after where site.bindings.isDisjoint(with: shadows) && before.contains(where: {
                $0.bindings == site.bindings && ($0 == site || (site.context != nil && $0.context == site.context))
            }) {
                result[module, default: []].insert(site.call)
            }
        }
        return result
    }

    /// An erased [Any] argument hides its element witnesses from SIL. Permit
    /// noncopying array constructors only when both complete runner revisions
    /// rule out project bridging and element destruction, including aliases
    /// and refining protocols. Erased element releases can hide deinitializers.
    static func noncopyingArrayModules(base: [String: SwiftSourceSnapshot], head: [String: SwiftSourceSnapshot],
                                      keys: Set<String>, imports: [String: Set<String>]?, reviewedImports: Bool = false) -> Set<String> {
        let bridgingProtocols: Set<String> = ["_ObjectiveCBridgeable", "ReferenceConvertible", "Error", "LocalizedError",
            "CustomNSError", "RecoverableError", "_ObjectiveCBridgeableError", "_BridgedNSError", "_BridgedStoredNSError"]
        let modules = Dictionary(grouping: keys) { String($0.prefix { $0 != ":" }) }
        let verified = Set<String>(modules.compactMap { module, files in
            guard imports?[module].map({ reviewedImports || $0.isSubset(of: SDKTestHelperSyntax.trustedCallerModules) }) == true,
                  files.allSatisfy({ key in
                      [base[key], head[key]].allSatisfy { source in
                          guard let source, source.helperImportsLocal == true,
                                source.helperDeclarationsComplete == true || (reviewedImports &&
                                    source.helperDeclarationIssues?.isEmpty == false &&
                                    source.helperDeclarationIssues?.allSatisfy({
                                        $0.kind == "unresolved-global-actor" && ["@MainActor", "@Swift.MainActor"].contains($0.spelling)
                                    }) == true),
                                let names = source.identifierNames, names.isDisjoint(with: bridgingProtocols),
                                let members = source.dispatchMembers,
                                !members.contains(where: { $0.hasSuffix(".deinit") }) else { return false }
                          return source.units.allSatisfy {
                              $0.receiverUnsupportedImports.map { reviewedImports || $0.isEmpty } == true
                          }
                      }
                  }) else { return nil }
            return module
        })
        // Erased arguments can arrive from another runner module, independently
        // of the module that emitted a shared SDK forwarding thunk.
        return verified.count == modules.count ? verified : []
    }

    static func mayInvokeCallback(_ node: FunctionNode, verifiedCodingSites sites: Set<String>, noncopyingArrays: Bool = false,
                                  reviewedBridges: Set<String> = []) -> Bool {
        if !node.dynamicDeclarations.isDisjoint(with: callbacks) { return true }
        // A foreign implementation can invoke an Objective-C protocol operand
        // without a SIL witness or caller edge to the project implementation.
        // An existential result can likewise expose an unverified receiver.
        // Do not require each SDK protocol consumer to have a named entry here.
        if node.dynamicCallSignatures?.contains(where: { signature in
            guard signature.hasPrefix("objc_method "), let colon = signature.firstIndex(of: ":") else { return false }
            return signature[signature.index(after: colon)...]
                .split { !$0.isLetter && !$0.isNumber && $0 != "_" }.contains("any")
        }) == true { return true }
        // Operators such as Measurement.== and < lower to protocol witnesses,
        // losing the Foundation owner in the declaration. Inspect their
        // metatypes and generic substitutions, including a generic project
        // adapter whose own body only records an unconstrained T witness.
        if node.receiverTypeOrigins?.contains(where: mentionsCallbackType) == true ||
            node.receiverGenericCalls?.contains(where: { call in
                let fields = call.split(separator: "\t", maxSplits: 1)
                return fields.count == 2 && mentionsCallbackType(String(fields[1]))
            }) == true { return true }
        if node.dynamicCallSignatures?.contains(where: { $0.hasPrefix("witness_method ") }) == true,
           node.receiverTypeOrigins == nil || node.receiverGenericCalls == nil { return true }
        for decl in node.dynamicDeclarations {
            let parts = decl.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            if primitiveValueOwners.contains(parts[0]) || ownsCallbacks(parts[0]) { return true }
            if codingOwners.contains(parts[0]), codingMethods.contains(parts[1]) { return true }
            if codingOwners.contains(parts[0]), parts[1] == "encode",
               mayUseArgument(" -> (Any", in: decl, node: node) { return true }
            // Equality, hashing, copying and collection-to-collection operations
            // dispatch to the stored objects, including methods with no object
            // argument such as an equality check against another collection.
            if objectCollections.contains(parts[0]) {
                if parts[1] == "init" {
                    if mayUseArgument("NSCoder", in: decl, node: node) { return true }
                    if arrayCollections.contains(parts[0]) {
                        if mayUseArgument("Bool", in: decl, node: node) ||
                            (!noncopyingArrays && mayUseArgument("Any", in: decl, node: node)) { return true }
                    } else if mayUseArgument("Any", in: decl, node: node) || mayUseArgument("NSCopying", in: decl, node: node) { return true }
                } else if !collectionValueMethods.contains(parts[1]) { return true }
            }
            if coders[decl] != nil, !verifiedCoder(decl, node: node, sites: sites) { return true }
        }
        return (node.compilerReferences ?? node.dependencies).contains { symbol in
            if reviewedBridges.contains(symbol) { return false }
            return ownedCallbackReference(symbol) || coreFoundationCallback(symbol) || errorBridgeSymbols.contains(where: symbol.hasPrefix) ||
                // Bridging NSString/NSData/etc. into Swift can enter a
                // subclass's primitive getters inside Foundation. The result
                // being a Swift value does not close the input object's type.
                ((symbol.hasPrefix("$s10Foundation") || symbol.contains("10FoundationE")) && symbol.contains("BridgeFromObjectiveC")) ||
                // This initializer also enters NSData accessors, but its
                // function_ref does not use a BridgeFromObjectiveC spelling.
                symbol.hasPrefix("$s10Foundation4DataV11referencing") ||
                coderMethodSymbols.contains(where: symbol.hasPrefix) || codingOverlaySymbols.contains(where: symbol.hasPrefix) ||
                symbol == "$ss5ErrorP10FoundationE20localizedDescriptionSSvg" ||
                collectionInitializerSymbols.contains(where: symbol.hasPrefix) ||
                (!noncopyingArrays && arrayCollections.contains { owner in
                    let prefix = "$sSo" + String(owner.count) + owner + "C"
                    return symbol.hasPrefix(prefix + "5array") || symbol.hasPrefix(prefix + "10FoundationE12arrayLiteral")
                })
        }
    }

    /// Core Foundation can dispatch Objective-C hashing, equality, description
    /// and primitive accessors on toll-free-bridged Foundation subclasses.
    /// Clang-imported calls are function_refs, so checking only
    /// dynamicDeclarations misses these callbacks, including CFStringGetLength.
    /// Foundation and XCTest can re-export these APIs without an explicit CF import.
    /// Run loops and graphics contexts can enter callbacks registered elsewhere,
    /// including timer/source contexts and patterns installed in a cached context.
    /// Core Graphics consumers also dispatch through CFData and CFString operands.
    private static func importedCName(_ symbol: String) -> Substring? {
        if symbol.hasPrefix("$sSo") {
            let encoded = symbol.dropFirst(4)
            let digits = encoded.prefix(while: \.isNumber)
            guard let count = Int(digits), count > 0, encoded.count >= digits.count + count else { return nil }
            return encoded.dropFirst(digits.count).prefix(count)
        }
        return symbol[...]
    }

    /// Exact producer reviews may close SDK value storage and graphics inputs.
    /// They do not approve run loops, notifications, timers or other scheduling
    /// APIs whose callbacks can come from an unrelated root.
    static func supportsOperandReview(_ symbol: String) -> Bool {
        if symbol == SDKReceiverContracts.stringFromObjectiveC { return true }
        if symbol == "$ss5ErrorP10FoundationE20localizedDescriptionSSvg" || errorBridgeSymbols.contains(where: symbol.hasPrefix) { return true }
        guard let name = importedCName(symbol) else { return false }
        return ["CFData", "CFString", "CGDataProvider", "CGColorSpace", "CGFont", "CGContext"].contains(where: name.hasPrefix)
    }

    private static func coreFoundationCallback(_ symbol: String) -> Bool {
        guard let name = importedCName(symbol) else { return false }
        return ["CFHash", "CFEqual", "CFCopyDescription", "CFCopyFormattingDescription", "CFShow", "CFShowStr"].contains(String(name)) ||
            ["CFArray", "CFBag", "CFBinaryHeap", "CFDictionary", "CFSet", "CFTree",
             "CFString", "CFAttributedString", "CFData", "CFDate", "CFNumber", "CFBoolean",
             "CFCharacterSet", "CFCalendar", "CFLocale", "CFTimeZone", "CFURL", "CFError",
             "CFReadStream", "CFWriteStream", "CFRunLoop", "CFNotificationCenter",
             "CGDataProvider", "CGColorSpace", "CGFont", "CGContext"].contains(where: name.hasPrefix)
    }

    private static func signatures(for declaration: String, in node: FunctionNode) -> Set<String> {
        let signatures = node.dynamicCallSignatures ?? []
        return signatures.filter { $0.contains(" " + declaration + "!") || $0.contains(" " + declaration + " : ") }
    }

    private static func mayUseArgument(_ argument: String, in declaration: String, node: FunctionNode) -> Bool {
        let matching = signatures(for: declaration, in: node)
        return matching.isEmpty || matching.contains(where: { $0.contains(argument) })
    }

    static func hasVerifiedCodingContract(_ declaration: String, node: FunctionNode, sites: Set<String>) -> Bool {
        coders[declaration] != nil && verifiedCoder(declaration, node: node, sites: sites)
    }

    private static func verifiedCoder(_ declaration: String, node: FunctionNode, sites: Set<String>) -> Bool {
        guard let locations = node.dynamicCallSites else { return false }
        let matching = signatures(for: declaration, in: node)
        guard !matching.isEmpty, let owner = coders[declaration] else { return false }
        return matching.allSatisfy { signature in
            let start = "class_method " + declaration + " : <"
            guard signature.hasPrefix(start) else { return false }
            let argument = signature.dropFirst(start.count).prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            guard !argument.isEmpty else { return false }
            let generic = String(argument)
            let overload = declaration.hasSuffix(".decode")
                ? " where " + generic + " : Decodable> (" + owner + ") -> (" + generic + ".Type, Data) throws -> " + generic
                : " where " + generic + " : Encodable> (" + owner + ") -> (" + generic + ") throws -> Data"
            guard signature == start + generic + overload else { return false }
            let prefix = signature + "\t"
            let calls = locations.filter { $0.hasPrefix(prefix) }
            return !calls.isEmpty && calls.allSatisfy { sites.contains(declaration + "\t" + $0.dropFirst(prefix.count)) }
        }
    }
}
