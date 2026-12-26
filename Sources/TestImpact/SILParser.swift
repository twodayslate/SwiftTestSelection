// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

public struct SILModule: Codable, Sendable {
    // Join a Trait.scopeProvider witness to its concrete associated conformance
    // after primary-file and module dispatch tables have been merged.
    static let scopeProviderPrefix = "@testing-scope-provider:"
    static let scopeConformancePrefix = "@testing-scope-conformance:"
    static let testingRecordPrefix = "@testing-record:"
    static let argumentEnumPrefix = "@testing-argument-enum:"
    static let argumentProtocolPrefix = "@testing-argument-protocol:"
    static let argumentConformancePrefix = "@testing-argument-conformance:"
    static let argumentInventoryPrefix = "@testing-argument-inventory:"
    static let testVTablePrefix = "@xctest-vtable:"
    /// Bodies imported from another module; source locations alone cannot prove
    /// definition ownership when multiple modules compile the same file.
    public var importedSymbols: Set<String>? = nil
    /// Shared bodies whose declaration owner may need demangling.
    public var sharedSymbols: Set<String>? = nil
    public var functions: [String: FunctionNode]
    public var dispatchTargets: [String: Set<String>]
    /// Concrete imported conformances, keyed by emitting module and declaration.
    /// SIL display names are not globally unique across compilation units.
    public var externalWitnesses: [String: Set<String>]? = nil
}

/// A deliberately conservative reader of textual SIL. It retains function
/// references even when they only escape as values and flags indirect execution.
public enum SILParser {
    static let unparsedFunctionReference = "Unrecognized SIL function reference"
    /// In-memory convenience API. File consumers should use `parse(file:module:sourceRoot:)`.
    public static func parse(_ text: String, module: String, sourceRoot: URL) -> SILModule {
        let state = State(module: module, sourceRoot: sourceRoot)
        var cursor = text.startIndex
        while cursor < text.endIndex {
            withSILAutoreleasePool {
                for _ in 0..<512 where cursor < text.endIndex {
                    let end = text[cursor...].firstIndex { $0 == "\n" || $0 == "\r\n" } ?? text.endIndex
                    state.consume(String(text[cursor..<end]))
                    cursor = end == text.endIndex ? end : text.index(after: end)
                }
            }
        }
        return state.result
    }

    /// Reads bounded chunks; transient storage scales with the longest line, not
    /// the SIL file. Graph nodes and edges necessarily remain resident.
    public static func parse(file: URL, module: String, sourceRoot: URL) throws -> SILModule {
        let state = State(module: module, sourceRoot: sourceRoot)
        try SILLineReader.read(file: file) { state.consume($0) }
        return state.result
    }

    /// Read binders from the function-type prefix only. Type applications in
    /// parameters/results (Array<Element>) do not declare generic parameters.
    /// Unknown/truncated syntax disables concrete narrowing for this function.
    static func genericParameters(in header: String) -> Set<String>? {
        genericParameterOrder(in: header).map(Set.init)
    }

    static func genericParameterOrder(in header: String) -> [String]? {
        guard let marker = header.range(of: ": $") else { return nil }
        var cursor = marker.upperBound
        var names: [String] = []
        func skipWhitespace() {
            while cursor < header.endIndex, header[cursor].isWhitespace { cursor = header.index(after: cursor) }
        }
        func group(_ open: Character, _ close: Character) -> Substring? {
            let start = header.index(after: cursor)
            var depth = 1, quoted = false, escaped = false
            cursor = start
            while cursor < header.endIndex {
                let character = header[cursor]
                if quoted {
                    if escaped { escaped = false }
                    else if character == "\\" { escaped = true }
                    else if character == "\"" { quoted = false }
                } else if character == "\"" { quoted = true }
                else if character == open { depth += 1 }
                else if character == close && !(close == ">" && header[header.index(before: cursor)] == "-") {
                    depth -= 1
                    if depth == 0 {
                        let contents = header[start..<cursor]
                        cursor = header.index(after: cursor)
                        return contents
                    }
                }
                cursor = header.index(after: cursor)
            }
            return nil
        }
        while cursor < header.endIndex {
            skipWhitespace()
            guard cursor < header.endIndex else { return nil }
            switch header[cursor] {
            case "@":
                cursor = header.index(after: cursor)
                let start = cursor
                while cursor < header.endIndex, header[cursor].isLetter || header[cursor].isNumber || header[cursor] == "_" {
                    cursor = header.index(after: cursor)
                }
                guard cursor != start else { return nil }
                if cursor < header.endIndex, header[cursor] == "(" {
                    guard group("(", ")") != nil else { return nil }
                }
            case "<":
                guard let signature = group("<", ">") else { return nil }
                let binders = signature.components(separatedBy: " where ")[0]
                var depth = 0
                let parameters = binders.split { character in
                    if character == "<" { depth += 1 }
                    else if character == ">" { depth -= 1 }
                    return character == "," && depth == 0
                }
                for parameter in parameters {
                    var name = parameter.trimmingCharacters(in: .whitespaces)
                    if name.hasPrefix("each ") { name = String(name.dropFirst(5)) }
                    name = name.components(separatedBy: ":")[0].trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
                    guard !names.contains(name) else { return nil }
                    names.append(name)
                }
            case "(": return names
            default: return nil
            }
        }
        return nil
    }

    private enum Expressions {
        static let location = try! NSRegularExpression(pattern: #"\bloc (?:\* )?"((?:[^"\\]|\\.)+)":([0-9]+):([0-9]+)"#)
        static let function = try! NSRegularExpression(pattern: #"@([^\s:]+)\s*:"#)
        static let dispatch = try! NSRegularExpression(pattern: #"#([^\s:]+).*:\s*@([^\s:]+)"#)
        static let reference = try! NSRegularExpression(pattern: #"^(%[\w]+) = (?:function_ref|dynamic_function_ref|previous_dynamic_function_ref) @([^\s:]+)"#)
        static let method = try! NSRegularExpression(pattern: #"\b(class_method|super_method|witness_method|objc_method|objc_super_method)\b.*#([^\s:]+)"#)
        static let witnessType = try! NSRegularExpression(pattern: #"\bwitness_method \$([\w.]+),"#)
        static let classTable = try! NSRegularExpression(pattern: #"^sil_vtable(?: \[[^\]]+\])* ([\w.]+) \{"#)
        // Macro-generated nominal identifiers can themselves begin with $s.
        // Keep their complete literal receiver identity in the inventory; they
        // are neither native scalar aliases nor permission to ignore effects.
        static let witnessReceiver = #"([\w.]+|\$s\w+)"#
        static let witnessTable = try! NSRegularExpression(pattern: #"^sil_witness_table(?: [\w]+| \[[^\]]+\])* "# + witnessReceiver + #": ([\w.]+) module ([\w]+) \{$"#)
        static let baseProtocol = try! NSRegularExpression(pattern: #"^base_protocol ([\w.]+): "# + witnessReceiver + #": \1 module (\w+)$"#)
        static let associatedScope = try! NSRegularExpression(pattern: #"^associated_conformance \(TestScopeProvider: TestScoping\): "# + witnessReceiver + #": TestScoping module ([\w]+)$"#)
        static let externalWitness = try! NSRegularExpression(pattern: #"^sil_witness_table(?: [\w]+| \[[^\]]+\])* "# + witnessReceiver + #": ([\w.]+) module ([\w]+)$"#)
        static let value = try! NSRegularExpression(pattern: #"^(%[\w]+) ="#)
        static let conversion = try! NSRegularExpression(pattern: #"^(%[\w]+) = (?:thin_to_thick_function|convert_function|convert_escape_to_noescape|copy_value|move_value|begin_borrow|partial_apply)(?: \[[^\]]*\])* (%[\w]+)"#)
        static let metatype = try! NSRegularExpression(pattern: #"@(?:thick|thin|objc_metatype) ([^\r\n]+?)\.(?:Type|Protocol)(?=[, )]|$)"#)
        static let metatypeParameter = try! NSRegularExpression(pattern: #"(%[\w]+) : \$@(?:thick|thin|objc_metatype) ([^\r\n]+?)\.(?:Type|Protocol)(?=[, )]|$)"#)
        static let valueReference = try! NSRegularExpression(pattern: #"%[\w]+"#)
        static let block = try! NSRegularExpression(pattern: #"^(bb[0-9]+)[(:]"#)
        static let nilSwitch = try! NSRegularExpression(pattern: #"^switch_enum_addr (%[\w]+), case #Optional.some!enumelt: (bb[0-9]+), case #Optional.none!enumelt: bb[0-9]+(?:,|$)"#)
        static let receiverCast = try! NSRegularExpression(pattern: #"^(?:%[\w]+ = )?(?:unconditional_checked_cast(?:_addr|_value)?|checked_cast(?:_addr|_value)?_br|unchecked_(?:addr|trivial_bit|bitwise)_cast)\b.*? to (.+)"#)
        static let genericApply = try! NSRegularExpression(pattern: #"^(?:(?:%[\w]+|\(%[\w]+(?:, %[\w]+)*\)) = )?(?<opcode>apply|try_apply|begin_apply|partial_apply)(?: \[[^\]]*\])* (?<callee>%[\w]+)<"#)
        static let allocatingCall = try! NSRegularExpression(pattern: #"^(%\d+) = apply (%\d+)\((%\d+)\) : \$@convention\(method\) \(@thick ([\w.]+)\.Type\) -> @owned \4(?:,|\s|$)"#)
        static let releasedValue = try! NSRegularExpression(pattern: #"^strong_release (%\d+)(?:,|\s|$)"#)
        static let predicateApply = try! NSRegularExpression(pattern: #"^(?:%[\w]+ = )?apply(?: \[[^\]]*\])* %[\w]+\([^\r\n]*\) : \$@(?:noescape @)?callee_guaranteed \(\) -> (?:@out )?Bool$"#)
        static let apply = try! NSRegularExpression(pattern: #"\b(?:apply|try_apply|begin_apply)(?: \[[^\]]*\])* (%[\w]+)"#)
    }

    private final class State {
        let module: String
        let root: String
        // Empty values cache paths outside the source root as well.
        var paths: [String: String] = [:]
        init(module: String, sourceRoot: URL) {
            self.module = module
            self.root = sourceRoot.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        }
        // Resolve releases after reading the vtables, which follow the function bodies.
        struct Allocation: Hashable {
            let type: String
            let initializer: String
        }
        var literalMetatypes: [String: String] = [:]
        var allocationsReleased: [String: Set<Allocation>] = [:]
        var tableInitializers = Set<String>()
        var deallocators: [Allocation: Set<String>] = [:]

        var result: SILModule {
            var bound = functions
            for (caller, allocations) in allocationsReleased {
                for allocation in allocations {
                    if let ids = deallocators[allocation], ids.count == 1, let id = ids.first {
                        bound[caller]?.genericDispatch = nil
                        bound[caller]?.dependencies.insert(id)
                        bound[caller]?.independentDependencies?.insert(id)
                        bound[caller]?.swiftTestingDiscoveryReferences?.insert(id)
                    }
                }
            }
            tables[SILModule.argumentInventoryPrefix + module] = [unparsedValueConformance ? "unparsed" : "version:1"]
            conformances.bind(module: module, into: &tables)
            SwiftTestingArgumentEnums.declarations(declarationPrefix.joined(separator: "\n"), module: module, into: &tables)
            return SILModule(importedSymbols: importedSymbols, sharedSymbols: sharedSymbols, functions: bound,
                             dispatchTargets: tables, externalWitnesses: externalWitnesses)
        }


        private var declarationPrefix: [String] = []
        private var collectingDeclarations = true
        private var declarationBytes = 0
        private var unparsedValueConformance = false

        var importedSymbols = Set<String>()
        var sharedSymbols = Set<String>()
        var functions: [String: FunctionNode] = [:]
        var tables: [String: Set<String>] = [:]
        var testingRecord: String?
        var externalWitnesses: [String: Set<String>] = [:]
        var current: FunctionNode?
        var testingFactoryLines: [String]?
        var taskLocalImmutableStorage = Set<String>()
        var testingRuntimeLines: [String]?
        var genericDispatch: SILGenericDispatch.Builder?
        var branchReferences: SILBranchReferences.Builder?
        var pendingName = ""
        var pendingLocation: SourceRegion?
        var locations: [String: ClosedRange<Int>] = [:]
        var knownValues = Set<String>()
        var pendingFormatters = Set<String>()
        var formattingRequirements = Set<String>()
        var unknownFormatting = false
        var directReferences: [String: String] = [:]
        var recentInstructions: [String] = []
        var currentBlock = ""
        var nilSomePredecessors: [String: String] = [:]
        var unreachableNilSome = false
        var classTable: String?
        var nilActorValues = Set<Substring>()
        var witnessType: String?
        var witnessProtocol: String?
        var conformances = SILConformances()
        var scopeConformance: String?
        var associatedScope: String?
        var genericParameters: Set<String>?
        var metatypeInputs: [String: Set<String>] = [:]
        var headerMetatypeCounts: [String: Int] = [:]
        var usedMetatypeInputs = Set<String>()

        func location(_ line: String) -> SourceRegion? {
            guard line.containsASCII("loc "), let fields = Pattern.groups(Expressions.location, in: line),
                  let lineNumber = Int(fields[1]), lineNumber > 0 else { return nil }
            let rawPath = fields[0].replacingOccurrences(of: #"\""#, with: "\"")
                .replacingOccurrences(of: #"\\"#, with: "\\")
            guard rawPath.hasPrefix("/") else { return nil }
            let relative: String
            if let cached = paths[rawPath] {
                relative = cached
            } else {
                let path = URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath().path
                relative = path.hasPrefix(root) && !path.dropFirst(root.count).hasPrefix(".build/")
                    ? String(path.dropFirst(root.count)) : ""
                // Bound this optimization even for generated SIL with many paths.
                if paths.count >= 4096 { paths.removeAll(keepingCapacity: true) }
                paths[rawPath] = relative
            }
            guard !relative.isEmpty else { return nil }
            return SourceRegion(path: relative, startLine: lineNumber, endLine: lineNumber)
        }

        func addLocation(_ region: SourceRegion) {
            if let range = locations[region.path] {
                locations[region.path] = min(range.lowerBound, region.startLine)...max(range.upperBound, region.endLine)
            } else {
                locations[region.path] = region.startLine...region.endLine
            }
        }

        static func metatypes(_ line: String) -> [String] {
            let text = line as NSString
            return Expressions.metatype.matches(in: line, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range(at: 1)) }
        }

        func consume(_ raw: String) {
            let line = raw.trimmingSILWhitespace()
            guard !line.isEmpty else { return }
            if collectingDeclarations {
                if line.hasPrefix("sil ") || line.hasPrefix("sil_global ") || line.hasPrefix("sil_scope ") ||
                    line.hasPrefix("sil_vtable ") || line.hasPrefix("sil_witness_table ") {
                    collectingDeclarations = false
                } else if !line.hasPrefix("sil_stage ") && !line.hasPrefix("//") {
                    declarationBytes += line.utf8.count
                    if declarationBytes <= 2_000_000 { declarationPrefix.append(line) }
                    else { declarationPrefix.removeAll(); collectingDeclarations = false }
                }
            }
            if current == nil {
                if let record = testingRecord {
                    if line == "}" { testingRecord = nil }
                    else if let reference = Pattern.groups(Expressions.reference, in: line) {
                        tables[record, default: []].insert(reference[1])
                    }
                    return
                }
                if line.hasPrefix("sil_global "), line.contains("[let]"),
                   let symbol = Pattern.groups(Expressions.function, in: line)?.first {
                    taskLocalImmutableStorage.insert(symbol)
                }
                if line.hasPrefix("sil_global "), line.contains("__swift5_tests"), line.contains("[section "),
                   let symbol = Pattern.groups(Expressions.function, in: line)?.first {
                    // An unsupported initializer leaves an empty record. Its
                    // module cannot use registrations to waive a missing suite.
                    let key = SILModule.testingRecordPrefix + module + ":" + symbol
                    tables[key] = []
                    if line.hasSuffix("= {") { testingRecord = key }
                }
                if !line.hasPrefix("sil"), line.hasSuffix(" {") {
                    conformances.openDeclaration(line)
                } else if line == "}" {
                    conformances.closeDeclaration()
                }
                if line.hasPrefix("sil_witness_table") {
                    classTable = nil
                    let table = Pattern.groups(Expressions.witnessTable, in: line)
                    // Generic receivers cannot be a native scalar or one of the
                    // nongeneric enums admitted by the element contract. Unknown
                    // monomorphic headers must not look like an empty inventory.
                    let externalTable = Pattern.groups(Expressions.externalWitness, in: line)
                    if table == nil && externalTable == nil && !SILGenericWitnessHeader.excludesNativeArgumentReceiver(line) {
                        unparsedValueConformance = true
                    }
                    if let table {
                        tables[SILModule.argumentConformancePrefix + table[2] + ":" + table[0], default: []].insert(table[1])
                    }
                    witnessType = table?.first
                    witnessProtocol = table.flatMap { $0[2] == module ? $0[1] : nil }
                    if let witnessType, let witnessProtocol {
                        conformances.beginTable(receiver: witnessType, label: witnessProtocol)
                    }
                    scopeConformance = table.flatMap { $0[1] == "TestScoping" ? SILModule.scopeConformancePrefix + $0[2] + ":" + $0[0] : nil }
                    associatedScope = nil
                    if let fields = externalTable {
                        tables[SILModule.argumentConformancePrefix + fields[2] + ":" + fields[0], default: []].insert(fields[1])
                        externalWitnesses[module + ":" + fields[1] + "@witness:" + fields[0], default: []].insert(fields[2])
                    }
                } else if let witnessType, let witnessProtocol, line.hasPrefix("base_protocol "),
                          let base = Pattern.groups(Expressions.baseProtocol, in: line),
                          base[1] == witnessType, base[2] == module {
                    conformances.recordBase(base[0], receiver: witnessType, label: witnessProtocol)
                } else if witnessType != nil, line.hasPrefix("associated_conformance"),
                          let provider = Pattern.groups(Expressions.associatedScope, in: line) {
                    associatedScope = SILModule.scopeConformancePrefix + provider[1] + ":" + provider[0]
                } else if line.hasPrefix("sil_vtable") {
                    tableInitializers.removeAll(keepingCapacity: true)
                    classTable = Pattern.groups(Expressions.classTable, in: line)?.first
                    witnessType = nil
                    witnessProtocol = nil
                } else if line == "}" {
                    classTable = nil
                    witnessType = nil
                    witnessProtocol = nil
                }
                if line.hasPrefix("// "), !line.hasPrefix("// Isolation:") {
                    let name = String(line.dropFirst(3))
                    pendingName = name.components(separatedBy: ", loc ")[0].components(separatedBy: ", scope ")[0]
                    pendingLocation = location(line)
                }
                if line.hasPrefix("sil "), line.hasSuffix("{"),
                   let match = Pattern.groups(Expressions.function, in: line) {
                    if line.split(separator: " ", maxSplits: 2)[1].hasSuffix("_external") {
                        importedSymbols.insert(match[0])
                    }
                    if line.split(separator: " ", maxSplits: 2)[1] == "shared" { sharedSymbols.insert(match[0]) }
                    current = FunctionNode(id: match[0], module: module, name: pendingName.isEmpty ? match[0] : pendingName)
                    testingFactoryLines = line.hasSuffix("-> @out Test {") ? [] : nil
                    testingRuntimeLines = [line]
                    genericDispatch = SILGenericDispatch.Builder(header: line, module: module)
                    branchReferences = SILBranchReferences.Builder()
                    branchReferences?.consume(line)
                    current!.independentDependencies = []
                    current!.captureModules = [module]
                    current!.fileOperandCallees = []
                    current!.dynamicCallSignatures = []
                    current!.dynamicCallSites = []
                    current!.receiverErrorEffects = []
                    current!.receiverIndirectErrorEffects = []
                    nilActorValues.removeAll(keepingCapacity: true)
                    current!.hasModeledDiscoveryInstructions = true
                    current!.mayDestroyValue = false
                    current!.stateAccesses = []
                    current!.instructionSourceLines = [:]
                    current!.receiverTypeOrigins = []
                    current!.receiverGenericCalls = []
                    literalMetatypes.removeAll(keepingCapacity: true)
                    directReferences = [:]
                    pendingFormatters = []; formattingRequirements = []; unknownFormatting = false
                    recentInstructions = []; currentBlock = ""; nilSomePredecessors = [:]; unreachableNilSome = false
                    metatypeInputs = [:]; usedMetatypeInputs = []; headerMetatypeCounts = [:]
                    for type in Self.metatypes(line) {
                        current!.receiverTypeOrigins?.insert("input:" + type)
                        headerMetatypeCounts[type, default: 0] += 1
                    }
                    // Canonical capture can retain source parameter names (e.g.
                    // Element), while replay usually spells them τ_0_0. A local
                    // nominal type may have the same name; it is not that receiver.
                    genericParameters = SILParser.genericParameters(in: line)
                    locations = [:]
                    knownValues = []
                    if let pendingLocation { addLocation(pendingLocation) }
                    pendingName = ""
                    pendingLocation = nil
                } else if line.containsASCII("#"), let match = Pattern.groups(Expressions.dispatch, in: line) {
                    let key = match[0].components(separatedBy: "!")[0]
                    tables[key, default: []].insert(match[1])
                    if let classTable {
                        if match[0] == classTable + ".init!allocator" {
                            tableInitializers.insert(match[1])
                        } else if match[0] == classTable + ".deinit!deallocator" {
                            for initializer in tableInitializers {
                                deallocators[Allocation(type: classTable, initializer: initializer), default: []].insert(match[1])
                            }
                        }
                    }
                    // Retain the concrete implementation selected for inherited
                    // XCTest entries, including methods from another module.
                    if let classTable, let member = key.split(separator: ".").last, member.hasPrefix("test"),
                       line.contains(" [inherited]") || line.contains(" [override]") {
                        tables[SILModule.testVTablePrefix + module + "." + classTable + "." + member, default: []].insert(match[1])
                    }
                    if let witnessType {
                        if let witnessProtocol {
                            conformances.recordMethod(key, receiver: witnessType, label: witnessProtocol)
                        }
                        tables[key + "@witness:" + witnessType, default: []].insert(match[1])
                        tables[SILGenericDispatch.witnessPrefix + module + ":" + key + "@witness:" + witnessType, default: []].insert(match[1])
                        if key == "Trait.scopeProvider", let associatedScope {
                            tables[SILModule.scopeProviderPrefix + match[1], default: []].insert(associatedScope)
                        }
                        if key == "TestScoping.provideScope", let scopeConformance {
                            tables[scopeConformance, default: []].insert(match[1])
                        }
                    }
                }
                return
            }

            if line.hasPrefix("} // end sil function") {
                current!.regions = locations.map {
                    SourceRegion(path: $0.key, startLine: $0.value.lowerBound, endLine: $0.value.upperBound)
                }.sorted { ($0.path, $0.startLine) < ($1.path, $1.startLine) }
                // Static methods receive an implicit class metatype even when
                // they construct a literal SDK class and never use that input.
                // Only remove an origin when every matching SSA input is unused
                // outside debug instructions. Forwarded/aliased inputs remain.
                for (type, values) in metatypeInputs where values.count == headerMetatypeCounts[type] && values.isDisjoint(with: usedMetatypeInputs) {
                    current!.receiverTypeOrigins?.remove("input:" + type)
                }
                current!.dynamicDeclarationModules = Dictionary(uniqueKeysWithValues: current!.dynamicDeclarations.map { ($0, [module]) })
                if !unknownFormatting, pendingFormatters.isEmpty, !formattingRequirements.isEmpty, current!.receiverGenericCalls != nil {
                    current!.swiftTestingFormattingRequirements = formattingRequirements
                }
                current!.compilerReferences = current!.dependencies
                current!.branchReferences = branchReferences?.finish()
                current!.processEnvironment = branchReferences?.completeLines.flatMap(SILProcessEnvironment.analyze)
                current!.genericDispatch = genericDispatch?.finish()
                current!.swiftTestingTaskLocal = testingRuntimeLines.flatMap { SwiftTestingTaskLocalProof.analyze($0, immutable: taskLocalImmutableStorage) }
                current!.swiftTestingCaseProvider = testingRuntimeLines.flatMap(SwiftTestingCaseProviderProof.analyze)
                let actorBody = testingRuntimeLines.flatMap(SwiftTestingMainActorLifetime.removingVerifiedOperations)
                let runtimeBody = actorBody ?? testingRuntimeLines
                current!.swiftTestingScopeFlow = runtimeBody.flatMap(SwiftTestingRuntimeProof.scopeFlow)
                current!.swiftTestingRuntimeBody = runtimeBody.flatMap(SwiftTestingRuntimeProof.analyze)
                if current!.swiftTestingRuntimeBody == nil, current!.swiftTestingScopeFlow?.modeledOperations == true {
                    current!.swiftTestingRuntimeBody = .init(version: 2, trivialResult: false, scopeForwarding: "cfg")
                }
                if actorBody != nil { current!.swiftTestingRuntimeBody?.mainActorLifetimeVersion = 1 }
                if current!.dependencies.contains(where: SwiftTestingFactoryProof.isFactory) {
                    let evidence = SwiftTestingFactoryProof.analyze(testingFactoryLines ?? [],
                        modeledInstructions: current!.hasModeledDiscoveryInstructions == true)
                    if !evidence.verifiedFactoryCall { current!.hasModeledDiscoveryInstructions = nil }
                    current!.swiftTestingDiscoveryReferences = current!.dependencies.subtracting(evidence.deferredReferences)
                    current!.swiftTestingExistentialTypes = evidence.traitTypes
                    current!.swiftTestingTraitProducers = evidence.traitProducers
                    current!.swiftTestingRuntimeArguments = evidence.runtimeArguments
                    current!.swiftTestingRuntimeTraits = evidence.runtimeTraits
                    if evidence.cleanupIsSDKMetadata { current!.mayDestroyValue = false }
                    current!.swiftTestingCommentOnlyFactory = evidence.commentOnlyFactory
                    current!.swiftTestingEmptyFactory = evidence.emptyFactory
                    current!.swiftTestingDeferredProviderCount = evidence.deferredProviderCount
                    current!.swiftTestingDeferredConditions = evidence.deferredConditions
                    current!.swiftTestingFactoryType = evidence.nominalType
                }
                functions[current!.id] = current!
                current = nil
                return
            }
            if let found = location(line) {
                addLocation(found)
                if !line.hasPrefix("//") {
                    current!.instructionSourceLines?[found.path, default: []].insert(found.startLine)
                }
            }
            if line.hasPrefix("//") { return }
            genericDispatch?.consume(line)
            branchReferences?.consume(line)
            if current!.hasModeledDiscoveryInstructions == true,
               !SwiftTestingDiscoveryEffects.models(line, directReferences: directReferences, nilActors: &nilActorValues) {
                current!.hasModeledDiscoveryInstructions = nil
            }
            if current!.mayDestroyValue == false && SwiftTestingFactoryProof.isCleanup(line) {
                current!.mayDestroyValue = true
            }
            // A literal class metatype, a direct allocating call and a release of
            // its exact SSA result can identify a deallocator through that vtable.
            // Indirect, generic and erased releases keep the normal ARC uncertainty.
            if line.hasPrefix("strong_release "), recentInstructions.count == 2,
               let release = Pattern.groups(Expressions.releasedValue, in: line),
               let call = Pattern.groups(Expressions.allocatingCall, in: recentInstructions[1]),
               release[0] == call[0], literalMetatypes[call[2]] == call[3],
               recentInstructions[0].containsASCII(" = function_ref "),
               let ref = Pattern.groups(Expressions.reference, in: recentInstructions[0]), ref[0] == call[1] {
                allocationsReleased[current!.id, default: []].insert(Allocation(type: call[3], initializer: ref[1]))
            }
            if testingFactoryLines != nil {
                if testingFactoryLines!.count < 1024 { testingFactoryLines!.append(line) }
                else { testingFactoryLines = nil }
            }
            if testingRuntimeLines != nil {
                if testingRuntimeLines!.count < 256 { testingRuntimeLines!.append(line) }
                else { testingRuntimeLines = nil }
            }

            if line.hasPrefix("bb"), let block = Pattern.groups(Expressions.block, in: line)?.first {
                currentBlock = block
                let predecessors = line.components(separatedBy: "// Preds: ")
                unreachableNilSome = predecessors.count == 2 && nilSomePredecessors[block] == predecessors[1].trimmingCharacters(in: .whitespaces)
                recentInstructions = []
            }
            // At -Onone an Optional<Any>.none still has an unreachable `.some`
            // bridge block. Prove only a fresh stack slot initialized to none
            // and switched immediately, with a single compiler-listed predecessor.
            // Any intervening instruction, alias, or second predecessor declines.
            if line.hasPrefix("switch_enum_addr "), let branch = Pattern.groups(Expressions.nilSwitch, in: line), recentInstructions.count == 2,
               recentInstructions[0].hasPrefix(branch[0] + " = alloc_stack $Optional<Any>,"),
               recentInstructions[1].hasPrefix("inject_enum_addr " + branch[0] + ", #Optional.none!enumelt,"), !currentBlock.isEmpty {
                nilSomePredecessors[branch[1]] = currentBlock
            }
            defer {
                if !line.hasPrefix("bb") {
                    recentInstructions.append(line)
                    if recentInstructions.count > 2 { recentInstructions.removeFirst() }
                }
            }

            if line.hasPrefix("bb0(") {
                let text = line as NSString
                for match in Expressions.metatypeParameter.matches(in: line, range: NSRange(location: 0, length: text.length)) {
                    metatypeInputs[text.substring(with: match.range(at: 2)), default: []].insert(text.substring(with: match.range(at: 1)))
                }
            } else if !metatypeInputs.isEmpty && !line.hasPrefix("debug_value ") && !line.hasPrefix("debug_value_addr ") {
                let instruction = String(line.components(separatedBy: " // ")[0])
                let text = instruction as NSString
                for match in Expressions.valueReference.matches(in: instruction, range: NSRange(location: 0, length: text.length)) {
                    usedMetatypeInputs.insert(text.substring(with: match.range))
                }
            }
            if line.containsASCII("cast"), let target = Pattern.groups(Expressions.receiverCast, in: line)?.first {
                // Casts may invoke _ObjectiveCBridgeable witnesses without a
                // function_ref edge. Retain the destination, including metatypes.
                // unchecked_ref_cast only preserves an existing object identity;
                // its producer is audited, and no bridge witness can run.
                let addressType = target.components(separatedBy: " in ")[0]
                var depth = 0, type = ""
                for c in addressType {
                    if c == "," && depth == 0 { break }
                    if c == "<" || c == "[" { depth += 1 }
                    if c == ">" || c == "]" { depth -= 1 }
                    type.append(c)
                }
                current!.receiverTypeOrigins?.insert("cast:" + type.trimmingCharacters(in: CharacterSet(charactersIn: "$ ")))
            }
            if line.containsASCII(" = enum ") {
                if let start = line.firstIndex(of: "#") {
                    let end = line[start...].firstIndex(where: { $0 == "!" || $0 == "," || $0 == " " }) ?? line.endIndex
                    current!.receiverTypeOrigins?.insert("enum:" + line[line.index(after: start)..<end])
                } else { current!.receiverTypeOrigins = nil }
            }
            if line.containsASCII(" = metatype ") {
                let types = Self.metatypes(line)
                if types.count == 1, line.containsASCII(" = metatype $@thick "), let value = line.split(separator: " ").first {
                    literalMetatypes[String(value)] = types[0]
                }
                if types.isEmpty { current!.receiverTypeOrigins = nil }
                else { current!.receiverTypeOrigins?.formUnion(types.map { "literal:" + $0 }) }
            } else if line.containsASCII("value_metatype ") || line.containsASCII("existential_metatype ") {
                current!.receiverTypeOrigins?.insert("dynamic")
            }
            if line.containsASCII("function_ref") {
                if let match = Pattern.groups(Expressions.reference, in: line) {
                    knownValues.insert(match[0])
                    current!.dependencies.insert(match[1])
                    directReferences[match[0]] = match[1]
                    if !line.containsASCII(" : $") || !line.containsASCII(" -> ") {
                        current!.fileOperandCallees = nil
                    } else if line.containsASCII("URL") || line.containsASCII("Pointer<"),
                              let type = line.range(of: " : $") {
                        let end = line.range(of: ", loc ", range: type.upperBound..<line.endIndex)?.lowerBound ?? line.endIndex
                        let signature = line[type.upperBound..<end]
                        if let hasFileInput = XCTestSourceFileAccess.takesFileOperand(signature) {
                            if hasFileInput { current!.fileOperandCallees?.insert(match[1]) }
                        } else { current!.fileOperandCallees = nil }
                    }
                    if SwiftTestingDiscoveryRoots.isStringFormatting(match[1]) { pendingFormatters.insert(match[0]) }
                } else if line.hasPrefix("%"), let assignment = line.firstIndex(of: "="),
                          let opcode = line[line.index(after: assignment)...].split(separator: " ", maxSplits: 1).first,
                          ["function_ref", "dynamic_function_ref", "previous_dynamic_function_ref"].contains(opcode) {
                    // No callee identity is available for the legacy per-reference audit.
                    current!.fileOperandCallees = nil
                    current!.uncertainties.insert(SILParser.unparsedFunctionReference)
                }
            }
            if line.containsASCII("apply"), let match = Expressions.genericApply.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
                let text = line as NSString
                let value = text.substring(with: match.range(withName: "callee"))
                if let symbol = directReferences[value] {
                    let tail = text.substring(from: match.range.location + match.range.length)
                    var depth = 1, arguments = ""
                    var previous: Character?
                    for c in tail {
                        if c == "<" { depth += 1 }
                        if c == ">" && previous != "-" { depth -= 1 }
                        if depth == 0 { break }
                        arguments.append(c)
                        previous = c
                    }
                    if depth == 0 {
                        if SwiftTestingDiscoveryRoots.isStringFormatting(symbol) {
                            pendingFormatters.remove(value)
                            if let requirement = SwiftTestingDiscoveryRoots.formattingRequirement(symbol),
                               let genericParameters, !arguments.isEmpty, !arguments.contains("τ_"),
                               arguments != "Self", !genericParameters.contains(String(arguments.prefix { $0 != "." })),
                               arguments.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }) {
                                formattingRequirements.insert(requirement + "@witness:" + arguments)
                            } else { unknownFormatting = true }
                        }
                        let proof = unreachableNilSome && symbol == SDKReceiverContracts.objectBridge ? SDKReceiverContracts.unreachableNil : arguments
                        current!.receiverGenericCalls?.insert(symbol + "\t" + proof)
                        if SDKReceiverContracts.errorFormatting.contains(symbol),
                           text.substring(with: match.range(withName: "opcode")) != "partial_apply", let point = location(line) {
                            let site = symbol + "\t" + arguments + "\t" + point.path + ":" + String(point.startLine)
                            if current!.assertionFormattingSites == nil { current!.assertionFormattingSites = [] }
                            current!.assertionFormattingSites!.insert(site)
                        }
                    }
                    else { current!.receiverGenericCalls = nil }
                }
                // Generic witness/dynamic calls have no function_ref identity;
                // receiverProof checks their dispatch evidence independently.
            }
            // A thrown error may be formatted implicitly inside XCTest. Keep
            // propagation even when its producer is an otherwise known value.
            if line.hasPrefix("throw ") || line.hasPrefix("throw_addr") { current!.receiverErrorEffects?.insert("throw") }
            if line.hasPrefix("bb"), line.containsASCII("@error") {
                current!.receiverErrorEffects?.insert("throwing callback parameter")
            }
            if line.containsASCII(" = keypath ") {
                // Key paths carry getter/setter and captured-index equality/hash
                // functions without function_ref instructions. Keep those escaped
                // references, including their helpers' dependencies/uncertainty.
                let text = line as NSString
                for match in Expressions.function.matches(in: line, range: NSRange(location: 0, length: text.length)) {
                    current!.dependencies.insert(text.substring(with: match.range(at: 1)))
                }
                current!.uncertainties.insert("Key path access")
            }
            if line.containsASCII("_method"), let match = Pattern.groups(Expressions.method, in: line) {
                if let value = Pattern.groups(Expressions.value, in: line)?.first { knownValues.insert(value) }
                var declaration = match[1].components(separatedBy: "!")[0]
                // Narrow only a concrete nominal receiver. Generic, existential,
                // compound and unfamiliar forms retain the broad candidate set.
                if match[0] == "witness_method", let type = Pattern.groups(Expressions.witnessType, in: line)?.first,
                   !type.contains("τ_"), !["Self", "T", "U", "V"].contains(type), genericParameters?.contains(type.components(separatedBy: ".")[0]) == false {
                    declaration += "@witness:" + type
                }
                if match[0] == "witness_method", genericParameters == nil {
                    current!.uncertainties.insert("Unresolved project dispatch: " + declaration)
                }
                if let start = line.range(of: "#" + match[1]),
                   let end = line.range(of: match[0] == "witness_method" ? " : $" : ", $", range: start.upperBound..<line.endIndex) {
                    let signature = String(line[start.upperBound..<end.lowerBound])
                    let call = match[0] + " " + match[1] + signature
                    current!.dynamicCallSignatures?.insert(call)
                    if ExternalHelperEffects.tracksReceiverCallSite(declaration) || declaration == "XCUIApplication.launchEnvironment" || XCTestFoundationCallbacks.coders[declaration] != nil {
                        if let point = location(line), let fields = Pattern.groups(Expressions.location, in: line),
                           let column = Int(fields[2]), column > 0 {
                            current!.dynamicCallSites?.insert(call + "\t" + point.path + "\t" + String(point.startLine) + "\t" + String(column))
                        } else {
                            current!.dynamicCallSites?.insert(call + "\t<unknown>")
                        }
                    }
                } else { current!.dynamicCallSignatures = nil }
                current!.dynamicDeclarations.insert(declaration)
                current!.uncertainties.insert("Dynamic dispatch: \(match[0]) \(match[1])")
            }
            // Retain dependency flow through common function-value conversions.
            if line.containsASCII(" = "), let match = Pattern.groups(Expressions.conversion, in: line), knownValues.contains(match[1]) {
                knownValues.insert(match[0])
                if let symbol = directReferences[match[1]] { directReferences[match[0]] = symbol }
            }
            if line.containsASCII("apply "), let match = Pattern.groups(Expressions.apply, in: line), !knownValues.contains(match[0]) {
                current!.uncertainties.insert("Indirect function invocation")
                // A nonthrowing predicate loaded from a local collection cannot
                // propagate a Swift error into XCTest's catch-and-format path.
                // Keep ordinary indirect-call uncertainty: this is not evidence
                // about the callback implementation or its other effects.
                let instruction = line.components(separatedBy: ", loc ")[0].components(separatedBy: " // ")[0]
                if Expressions.predicateApply.firstMatch(in: instruction, range: NSRange(instruction.startIndex..., in: instruction)) == nil {
                    current!.receiverIndirectErrorEffects?.insert("Unproven indirect error effect: " + instruction)
                }
            }
            if line.containsASCII("global_addr ") || line.containsASCII("global_value ") {
                if let start = line.firstIndex(of: "@") {
                    let end = line[start...].firstIndex(of: " ") ?? line.endIndex
                    current!.stateAccesses?.insert("global:" + line[line.index(after: start)..<end])
                } else { current!.stateAccesses = nil }
            }
            if line.containsASCII("ref_element_addr ") {
                if let start = line.firstIndex(of: "#") {
                    let end = line[start...].firstIndex(where: { $0 == "," || $0 == " " }) ?? line.endIndex
                    current!.stateAccesses?.insert("field:" + line[line.index(after: start)..<end])
                } else { current!.stateAccesses = nil }
            }
            if line.containsASCII("global_addr ") || line.containsASCII("global_value ") {
                current!.uncertainties.insert("Global state access")
            }
            if line.containsASCII("global_addr ") || line.containsASCII("global_value ") || line.containsASCII("ref_element_addr ") {
                current!.uncertainties.insert("Shared state access")
            }
            if line.containsASCII("builtin \""), line.containsASCII("RawPointer") {
                current!.uncertainties.insert("Raw pointer operation")
            }
        }
    }
}

// SIL keywords are ASCII. Avoid Foundation's Unicode substring-search machinery
// on every instruction; Unicode source paths and identifiers stay intact.
private extension String {
    func containsASCII(_ token: StaticString) -> Bool {
        token.withUTF8Buffer { needle in
            let bytes = utf8
            guard let first = needle.first else { return true }
            for start in bytes.indices where bytes[start] == first {
                var cursor = start
                var matched = true
                for byte in needle {
                    guard cursor != bytes.endIndex, bytes[cursor] == byte else { matched = false; break }
                    bytes.formIndex(after: &cursor)
                }
                if matched {
                    // Preserve Foundation matching at a Unicode grapheme edge.
                    // Ordinary SIL instruction tokens stay on the byte fast path.
                    if cursor != bytes.endIndex, bytes[cursor] >= 128 {
                        return contains(String(decoding: needle, as: UTF8.self))
                    }
                    return true
                }
            }
            return false
        }
    }

    func trimmingSILWhitespace() -> String {
        let bytes = utf8
        func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
        let trimmed = bytes.drop(while: isSpace).reversed().drop(while: isSpace).reversed()
        // Preserve Foundation's handling of non-ASCII whitespace at either edge.
        if let first = trimmed.first, first >= 128 { return trimmingCharacters(in: .whitespacesAndNewlines) }
        if let last = trimmed.last, last >= 128 { return trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(decoding: trimmed, as: UTF8.self)
    }
}
