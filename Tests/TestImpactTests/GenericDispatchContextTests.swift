// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(.serialized, arguments: ["separate", "direct", "notes", "both", "relay", "recursive", "unknown", "directEdge", "contextEdge", "escaped", "mixedEscape", "typedInput", "missing", "version", "origins", "missingOrigin", "witness", "conflicting", "ambiguous", "collision"])
func compiledGenericDispatchPreservesConcreteContexts(scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario)
}

@Test(.serialized, arguments: ["marker", "sameType", "refined"], ["separate", "notes"])
func genericDispatchThroughConstrainedDefaultWitness(layout: String, scenario: String) throws {
    let implementation: String, conformances: String
    switch layout {
    case "marker": (implementation, conformances) = ("Feature where Self: Marker", "Feature, Marker")
    case "sameType": (implementation, conformances) = ("Feature where Kind == Int", "Feature")
    default: (implementation, conformances) = ("Child", "Child")
    }
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Marker {}
    protocol Feature { associatedtype Kind = Int; var value: Int { get }; func reduce() -> Int }
    protocol Child: Feature {}
    extension \(implementation) { func reduce() -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    """, conformances: conformances)
}

@Test(.serialized, arguments: ["[Int]", "Int?", "[String: [Int?]]", "(a: Int, b: Int)", "Void", "Result<Int, Error>"],
      ["separate", "notes"])
func genericDispatchThroughCompoundConstraint(kind: String, scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Feature { associatedtype Kind = \(kind); var value: Int { get }; func reduce() -> Int }
    extension Feature where Kind == \(kind) { func reduce() -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    """)
}

@Test(.serialized, arguments: ["separate", "notes", "missingBase"])
func genericDispatchThroughParentDefaultWitness(scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol HasValue { var value: Int { get } }
    protocol Feature: HasValue { func reduce() -> Int }
    extension HasValue { func reduce() -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    """)
}

@Test(.serialized, arguments: ["separate", "notes", "missingProvider", "missingRequirement", "ambiguousProvider"])
func genericDispatchThroughIndependentProtocolDefault(scenario: String) throws {
    try verifyIndependentDefault(scenario, conformances: "Feature, Other")
}

@Test(.serialized, arguments: ["...", "..<"], ["separate", "notes"])
func genericDispatchThroughProtocolWithRangeOperator(symbol: String, scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Feature { func reduce() -> Int }
    enum Group {
        protocol Other {
            static func \(symbol) (lhs: Self, rhs: Self) -> Int
            var value: Int { get }
        }
    }
    extension Group.Other {
        static func \(symbol) (lhs: Self, rhs: Self) -> Int { 1 }
        func reduce() -> Int { value }
    }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    """, conformances: "Feature, Group.Other")
}

@Test(.serialized, arguments: ["separate", "notes", "missingProviderLink", "missingRequirementLink"])
func genericDispatchThroughInheritedIndependentDefault(scenario: String) throws {
    try verifyIndependentDefault(scenario, conformances: "Combined")
}

@Test(.serialized, arguments: ["Feature, Provider", "Both", "nested"], ["separate", "notes"])
func genericDispatchThroughIndependentConformances(layout: String, scenario: String) throws {
    let nested = layout == "nested"
    try verifyIndependentDefault(scenario, conformances: nested ? "Feature, Other" : layout, nested: nested)
}

@Test(.serialized, arguments: ["direct", "argument", "independent", "inherited"], ["separate", "notes"])
func genericDispatchThroughNestedProtocols(layout: String, scenario: String) throws {
    let independent = layout == "independent" || layout == "inherited"
    let argument = layout == "argument"
    let conformances = layout == "inherited" ? "Group.Combined" : independent ? "Group.Feature, Group.Other" : "Group.Feature"
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    enum Group {
        protocol Feature {
            \(independent ? "" : "var value: Int { get }")
            func reduce(\(argument ? "_ arg: Int" : "")) -> Int
        }
        protocol Other { var value: Int { get } }
        protocol Combined: Feature, Other {}
    }
    extension Group.\(independent ? "Other" : "Feature") {
        func reduce(\(argument ? "_ arg: Int" : "")) -> Int { value }
    }
    func send<R: Group.Feature>(_ feature: R) -> Int { feature.reduce(\(argument ? "0" : "")) }
    """, conformances: conformances)
}

@Test(.serialized, arguments: ["@MainActor Feature, Other", "nonisolated Feature, nonisolated Other",
                              "Feature, @preconcurrency Other"], ["separate", "notes"])
func genericDispatchThroughAnnotatedConformances(conformances: String, scenario: String) throws {
    try verifyIndependentDefault(scenario, conformances: conformances)
}

@Test(.serialized, arguments: ["indirect enum", "@_spi(Private) public struct"], ["separate", "notes"])
func genericDispatchThroughModifiedDeclarations(kind: String, scenario: String) throws {
    try verifyIndependentDefault(scenario, conformances: "Feature, Other", kind: kind)
}

private func verifyIndependentDefault(_ scenario: String, conformances: String, nested: Bool = false, kind: String = "struct") throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Feature { func reduce() -> Int }
    protocol Other { var value: Int { get } }
    protocol Provider: Other {}
    protocol Combined: Feature, Provider {}
    typealias Both = Feature & Other
    enum Namespace {}
    extension Other { func reduce() -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    """, conformances: conformances, kind: kind, nested: nested)
}

@Test(.serialized, arguments: ["AnyObject", "Base", "GenericBase<Int>"], ["separate", "notes"])
func genericDispatchThroughClassConstrainedWitness(constraint: String, scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    class Base {}
    class GenericBase<T> {}
    protocol Feature { var value: Int { get }; func reduce() -> Int }
    extension Feature where Self: \(constraint) { func reduce() -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    """, conformances: constraint == "AnyObject" ? "Feature" : "\(constraint), Feature", kind: "final class")
}

@Test(.serialized, arguments: ["separate", "notes"])
func genericDispatchThroughAdditionalBounds(scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    class Base<T> {}
    class Sub: Base<Int> {}
    protocol Feature: ~Copyable { associatedtype Kind = Sub; var value: Int { get }; func reduce() -> Int }
    extension Feature where Self: ~Copyable, Kind: Base<Int> { func reduce() -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    """)
}

@Test(.serialized, arguments: ["borrowing", "consuming", "borrowOwned", "retainBorrowed", "loadAndRetain"],
      ["separate", "notes"])
func genericDispatchThroughOwnershipWitness(layout: String, scenario: String) throws {
    let classBound = !["borrowing", "loadAndRetain"].contains(layout)
    let requirement = ["consuming", "borrowOwned"].contains(layout) ? "consuming " : ""
    let implementation = layout == "borrowing" ? "borrowing " : layout == "borrowOwned" ? "" : "consuming "
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Feature\(classBound ? ": AnyObject" : "") { var value: Int { get }; \(requirement)func reduce() -> Int }
    extension Feature\(layout == "loadAndRetain" ? " where Self: AnyObject" : "") {
        \(implementation)func reduce() -> Int { value }
    }
    func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
    """, kind: layout == "borrowing" ? "struct" : "final class")
}

@Test(.serialized, arguments: ["separate", "notes", "missingRefinement", "differentConstraint"])
func genericDispatchThroughRefinedCombinedWitness(scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Marker {}
    protocol Feature {
        associatedtype Result
        var value: Result { get }
        func reduce(_ state: inout Int, action: Int) -> Result
    }
    protocol Child: Feature {}
    protocol Grandchild: Child {}
    extension Grandchild where Self: Marker {
        func reduce(_ state: inout Int, action: Int) -> Result { state += action; return value }
    }
    func send<R: Feature>(_ feature: R) -> Int where R.Result == Int {
        var state = 0
        return feature.reduce(&state, action: 1)
    }
    """, conformances: "Grandchild, Marker")
}

@Test(.serialized, arguments: ["argument", "inout", "indirect"], ["separate", "notes"])
func genericDispatchThroughDefaultWitness(layout: String, scenario: String) throws {
    let signature: String, implementation: String, call: String
    switch layout {
    case "argument":
        signature = "reduce(_ arg: Int) -> Int"
        implementation = "value + arg"
        call = "feature.reduce(0)"
    case "inout":
        signature = "reduce(_ state: inout Int) -> Int"
        implementation = "state += 1; return value"
        call = "var state = 0; return feature.reduce(&state)"
    default:
        signature = "reduce() -> Result"
        implementation = "value"
        call = "feature.reduce()"
    }
    let indirect = layout == "indirect"
    let value = indirect ? "associatedtype Result; var value: Result" : "var value: Int"
    let constraint = indirect ? " where R.Result == Int" : ""
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Feature { \(value) { get }; func \(signature) }
    extension Feature { func \(signature) { \(implementation) } }
    func send<R: Feature>(_ feature: R) -> Int\(constraint) { \(call) }
    """)
}

@Test(.serialized, arguments: ["separate", "notes", "unknown", "escaped", "missingForwarder", "oldForwarder",
                              "differentMethod", "oldMethod", "ambiguousGetter"])
func genericDispatchThroughCombinedDefaultWitness(scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Feature<Result> {
        associatedtype Result
        var value: Result { get }
        func reduce(_ state: inout Int, action: Int) -> Result
    }
    extension Feature {
        func reduce(_ state: inout Int, action: Int) -> Result { state += action; return value }
    }
    func send<R: Feature>(_ feature: R) -> Int where R.Result == Int {
        var state = 0
        return feature.reduce(&state, action: 1)
    }
    func unknown(_ feature: any Feature<Int>) -> Int { send(feature) }
    func escape<R: Feature>(_ feature: R) -> () -> Int where R.Result == Int { { send(feature) } }
    """)
}

@Test(.serialized, arguments: ["separate", "notes"])
func genericDispatchThroughAssociatedReducerWitness(scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    struct Effect<Action> { let value: Int; let action: Action }
    protocol Feature {
        associatedtype State = Int
        associatedtype Action = Int
        var value: Int { get }
        func reduce(_ state: inout State, action: Action) -> Effect<Action>
    }
    extension Feature {
        func reduce(_ state: inout State, action: Action) -> Effect<Action> { Effect(value: value, action: action) }
    }
    func send<R: Feature>(_ feature: R) -> Int where R.State == Int, R.Action == Int {
        var state = 0
        return feature.reduce(&state, action: 1).value
    }
    """)
}

@Test(.serialized, arguments: ["separate", "notes"])
func genericDispatchThroughOptionalResult(scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Feature { associatedtype Result; var value: Result { get }; func reduce() -> Result }
    extension Feature { func reduce() -> Result { value } }
    func send<R: Feature>(_ feature: R) -> Int where R.Result == Int? { feature.reduce() ?? 0 }
    """, valueType: "Int?")
}

@Test(.serialized, arguments: ["[Int]", "[String: [Int?]]"], ["separate", "notes"])
func genericDispatchThroughGenericState(state: String, scenario: String) throws {
    try verifyCompiledGenericDispatch(scenario: scenario, common: """
    protocol Feature {
        associatedtype State = \(state)
        var value: Int { get }
        func reduce(_ state: inout State) -> Int
    }
    extension Feature { func reduce(_ state: inout State) -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int where R.State == \(state) {
        var state = \(state)()
        return feature.reduce(&state)
    }
    """)
}

@Test func genericDispatchDirectProtocolsRequireLocalWitnessTables() {
    let parsed = SILParser.parse("""
    @MainActor @_inheritsConvenienceInitializers final class Sharing : Base<Int, Decoy, String>, Feature, Missing, Foreign {
    }
    extension Sharing : Other {
    }
    sil_witness_table hidden Sharing: Feature module Fixture {
      base_protocol Parent: Sharing: Parent module Fixture
    }
    sil_witness_table hidden Sharing: Parent module Fixture {
    }
    sil_witness_table hidden Sharing: Decoy module Fixture {
    }
    sil_witness_table hidden Sharing: Other module Fixture {
    }
    sil_witness_table hidden Notes: Missing module Fixture {
    }
    sil_witness_table hidden Sharing: Foreign module Elsewhere {
    }
    """, module: "Fixture", sourceRoot: FileManager.default.temporaryDirectory)
    let key = SILGenericDispatch.directProtocolKey(module: "Fixture", receiver: "Sharing")
    #expect(parsed.dispatchTargets[key] == ["Feature", "Other"])
}

@Test func genericDispatchKeepsConformancesInTheirDeclaringScope() {
    let parsed = SILParser.parse("""
    enum Namespace {
      enum Inner {
        struct Sharing : Feature & Other {
        }
      }
    }
    extension Namespace.Inner.Sharing : Extra {
    }
    enum Sibling {
      struct Sharing : Other {
      }
    }
    struct Sharing : Base<Int, Feature & Other, String>, Extra {
    }
    sil_witness_table hidden Namespace.Inner.Sharing: Feature module Fixture {
    }
    sil_witness_table hidden Namespace.Inner.Sharing: Other module Fixture {
    }
    sil_witness_table hidden Namespace.Inner.Sharing: Extra module Fixture {
    }
    sil_witness_table hidden Sibling.Sharing: Feature module Fixture {
    }
    sil_witness_table hidden Sibling.Sharing: Other module Fixture {
    }
    sil_witness_table hidden Sharing: Feature module Fixture {
    }
    sil_witness_table hidden Sharing: Other module Fixture {
    }
    sil_witness_table hidden Sharing: Extra module Fixture {
    }
    """, module: "Fixture", sourceRoot: FileManager.default.temporaryDirectory)
    func direct(_ name: String) -> Set<String>? {
        parsed.dispatchTargets[SILGenericDispatch.directProtocolKey(module: "Fixture", receiver: name)]
    }
    #expect(direct("Namespace.Inner.Sharing") == ["Feature", "Other", "Extra"])
    #expect(direct("Sibling.Sharing") == ["Other"])
    #expect(direct("Sharing") == ["Extra"])
}

@Test func genericDispatchBaseProtocolsRequireMatchingConformance() {
    let parsed = SILParser.parse("""
    sil_witness_table hidden Sharing: Child module Fixture {
      base_protocol Feature: Sharing: Feature module Fixture
      base_protocol OtherReceiver: Notes: OtherReceiver module Fixture
      base_protocol OtherModule: Sharing: OtherModule module Other
      base_protocol Mismatch: Sharing: Different module Fixture
    }
    sil_witness_table hidden Sharing: Child module Other {
      base_protocol OtherTable: Sharing: OtherTable module Fixture
    }
    """, module: "Fixture", sourceRoot: FileManager.default.temporaryDirectory)
    let key = SILGenericDispatch.baseProtocolKey(module: "Fixture", receiver: "Sharing", derived: "Child")
    #expect(parsed.dispatchTargets[key] == ["Feature"])
}

@Test func genericDispatchRejectsConflictingProtocolNames() {
    let parsed = SILParser.parse("""
    struct Sharing : A.Feature, Other {
    }
    struct Notes : A.Feature, B.Feature {
    }
    sil_witness_table hidden Sharing: Feature module Fixture {
      method #B.Feature.reduce: (Self) -> () -> Int : @wrong
    }
    sil_witness_table hidden Sharing: Other module Fixture {
      method #Other.value!getter: (Self) -> () -> Int : @other
    }
    sil_witness_table hidden Notes: Feature module Fixture {
      method #A.Feature.reduce: (Self) -> () -> Int : @first
    }
    sil_witness_table hidden Notes: Feature module Fixture {
      method #B.Feature.reduce: (Self) -> () -> Int : @second
    }
    """, module: "Fixture", sourceRoot: FileManager.default.temporaryDirectory)
    let sharing = SILGenericDispatch.directProtocolKey(module: "Fixture", receiver: "Sharing")
    let notes = SILGenericDispatch.directProtocolKey(module: "Fixture", receiver: "Notes")
    #expect(parsed.dispatchTargets[sharing] == ["Other"])
    #expect(parsed.dispatchTargets[notes] == nil)
    #expect(parsed.dispatchTargets["A.Feature.reduce"] == ["first"])
    #expect(parsed.dispatchTargets["B.Feature.reduce"] == ["wrong", "second"])
}

@Test func genericDispatchMatchesCompleteAssociatedTypes() {
    func forwarded(result: String) -> Bool {
        let input = "Dictionary<String, Array<Int>>"
        let witness = "@convention(witness_method: Feature) (@inout \(input), @in_guaranteed Sharing) -> @out \(result)"
        let method = "@convention(method) <Self where Self : Feature> (@inout Self.State, @in_guaranteed Self) -> @out Box<Self.State>"
        var builder = SILGenericDispatch.Builder(header: "sil private [thunk] @witness : $\(witness) {", module: "Fixture")
        builder.consume("bb0(%0 : $*\(result), %1 : $*\(input), %2 : $*Sharing):")
        builder.consume("%3 = function_ref @reduce : $\(method)")
        builder.consume("%4 = apply %3<Sharing>(%0, %1, %2) : $\(method)")
        return builder.finish()?.calls["reduce"]?.first?.origins[2] == "@witness-self"
    }
    #expect(forwarded(result: "Box<Dictionary<String, Array<Int>>>"))
    #expect(!forwarded(result: "Box<Dictionary<String, Array<Bool>>>"))
    #expect(!forwarded(result: "Box<Dictionary<Int, Array<Int>>>"))
    #expect(!forwarded(result: "Box<Dictionary<String, Array<Int>>, Int>"))
    #expect(!forwarded(result: "Other<Dictionary<String, Array<Int>>>"))
    #expect(!forwarded(result: "Box<Dictionary<String, Array<Int>>"))
}

@Test func genericDispatchValidatesOwnershipEvidence() {
    func forwarded(_ instructions: [String], receiver: String = "%7", annotation: String = "",
                   constraint: String = "Self : Feature") -> Bool {
        let header = "sil private [thunk] @witness : $@convention(witness_method: Feature) (Sharing, @guaranteed Sharing) -> Int {"
        let method = "@convention(method) <Self where \(constraint)> (Sharing, @owned Self) -> Int"
        var builder = SILGenericDispatch.Builder(header: header, module: "Fixture")
        builder.consume("bb0(%4 : $Sharing, %7 : \(annotation)$Sharing):")
        for line in instructions { builder.consume(line) }
        builder.consume("%8 = function_ref @reduce : $\(method)")
        builder.consume("%9 = apply %8<Sharing>(%4, \(receiver)) : $\(method)")
        return builder.finish()?.calls["reduce"]?.first?.origins[1] == "@witness-self"
    }
    let retain = ["strong_retain %7"]
    #expect(forwarded(retain))
    #expect(forwarded(["strong_retain %7 : $Sharing"]))
    #expect(!forwarded([]))
    #expect(!forwarded(["strong_retain %4"]))
    #expect(!forwarded(["strong_retain %7 : $Notes"]))
    #expect(!forwarded(["strong_retain %7", "strong_release %7"]))
    #expect(!forwarded(retain, receiver: "%4"))
    #expect(!forwarded(retain, annotation: "@unknown "))
    #expect(!forwarded(retain, constraint: "Self : ~Copyable"))
    #expect(!forwarded(retain, constraint: "Self : Base<Int>"))
    #expect(!forwarded(retain, constraint: "Self : Feature, Self : Base<>"))
}

@Test func genericDispatchAuthenticatesWitnessForwarding() throws {
    // Use non-positional SSA numbers. The state and result addresses are
    // interchangeable by type alone, but only one is the result buffer.
    let witness = "@convention(witness_method: Feature) (@inout Int, Int, @in_guaranteed Sharing) -> @out Int"
    let entry = "bb0(%5 : $*Int, %8 : $*Int, %4 : $Int, %7 : $*Sharing):"
    let method = "@convention(method) <τ_0_0 where τ_0_0 : Feature> (@inout Int, Int, @in_guaranteed τ_0_0) -> @out τ_0_0.Result"
    let operands = "%5, %8, %4, %7"
    func calls(header: String = witness, block: String = entry, reference: String = method,
               applied: String = method, arguments: String = operands, substitution: String = "Sharing",
               before: [String] = [], extra: String = "") -> Set<SILGenericDispatch.Call> {
        var builder = SILGenericDispatch.Builder(header: "sil private [thunk] @witness : $\(header) {", module: "Fixture")
        builder.consume(block)
        for line in before { builder.consume(line) }
        builder.consume("%9 = function_ref @reduce : $\(reference)")
        builder.consume("%10 = apply %9<\(substitution)>(\(arguments)) : $\(applied)")
        if !extra.isEmpty { builder.consume(extra) }
        return builder.finish()?.calls["reduce"] ?? []
    }
    let call = try #require(calls().first)
    #expect(call.origins == [3: "@witness-self"])
    #expect(call.forwardedMethod != nil)
    let wrongConvention = method.replacingOccurrences(of: "@inout", with: "@in_guaranteed")
    let otherBinder = method.replacingOccurrences(of: " : Feature>", with: " : Feature, T : Marker>")
    func constrained(_ type: String) -> String {
        method.replacingOccurrences(of: " : Feature>", with: " : Feature, τ_0_0.Kind == \(type)>")
    }
    let nested = constrained("Dictionary<String, Array<Int>>")
    let different = constrained("Dictionary<String, Array<Bool>>")
    #expect(calls(reference: nested, applied: nested).first?.origins == [3: "@witness-self"])
    for type in ["Array<Int", "Array<>", "Dictionary<String, >", "(Int, Int]", "Int, T : Other"] {
        let malformed = constrained(type)
        #expect(calls(reference: malformed, applied: malformed).allSatisfy { $0.forwardedMethod == nil })
    }
    let classMethod = method.replacingOccurrences(of: "@in_guaranteed", with: "@guaranteed")
        .replacingOccurrences(of: " : Feature>", with: " : AnyObject, τ_0_0 : Feature>")
    func loaded(_ instructions: [String], receiver: String = "%6") -> Set<SILGenericDispatch.Call> {
        calls(reference: classMethod, applied: classMethod, arguments: "%5, %8, %4, " + receiver, before: instructions)
    }
    #expect(loaded(["%6 = load %7 : $*Sharing"]).first?.origins == [3: "@witness-self"])
    #expect(loaded(["%6 = load %7     // user: %10"]).first?.origins == [3: "@witness-self"])
    for invalid in [
        calls(arguments: "%8, %5, %4, %7"), calls(arguments: "%5, %8, %4, %8"),
        calls(arguments: "%5, %8, %7"), calls(arguments: operands + ", %7"),
        calls(substitution: "Notes"), calls(block: entry.replacingOccurrences(of: "$*Sharing", with: "$Sharing")),
        calls(block: entry.replacingOccurrences(of: "%8", with: "%5")),
        calls(header: witness.replacingOccurrences(of: "@out Int", with: "(@out Int, @out Int)")),
        calls(header: witness.replacingOccurrences(of: "@in_guaranteed", with: "@inout")),
        calls(reference: wrongConvention), calls(applied: wrongConvention),
        calls(reference: nested, applied: different),
        loaded([]), loaded(["%6 = load %8"]), loaded(["%6 = load [take] %7"]),
        loaded(["%6 = load %7 : $*Notes"]), loaded(["%6 = load %7"], receiver: "%7"),
        loaded(["store %3 to %7", "%6 = load %7"]), loaded(["%6 = load %7"], receiver: "%3"),
        calls(reference: otherBinder, applied: otherBinder),
        calls(reference: wrongConvention, applied: wrongConvention)
    ] {
        #expect(invalid.allSatisfy { $0.origins.isEmpty && $0.forwardedMethod == nil })
    }
    #expect(calls(extra: "%11 = partial_apply %9<Sharing>(%7) : $\(method)").isEmpty)
}

private func verifyCompiledGenericDispatch(scenario: String, common: String? = nil, conformances: String = "Feature",
                                          kind: String = "struct", valueType: String = "Int", nested: Bool = false) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("generic-dispatch-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let qualifier = nested ? "Namespace." : ""
    let isolation = conformances.contains("@MainActor ") ? "@MainActor " : ""
    let sharing: String
    switch scenario {
    case "direct": sharing = "Sharing().value"
    case "notes": sharing = "send(\(qualifier)Notes())"
    case "both": sharing = "send(Sharing()) + send(Notes())"
    case "relay": sharing = "relay(Sharing())"
    case "recursive": sharing = "recursive(Sharing(), 2)"
    case "unknown", "directEdge", "contextEdge": sharing = "unknown(Sharing())"
    case "escaped": sharing = "escape(Sharing())()"
    case "mixedEscape": sharing = "let escaped = escape(Sharing()); return send(Sharing()) + escaped()"
    case "typedInput": sharing = "input(Sharing())"
    default: sharing = "send(\(qualifier)Sharing())"
    }
    let independentCall = ["directEdge", "contextEdge"].contains(scenario)
    let sendBody = scenario == "directEdge" ? "feature.reduce() + notesValue()" :
        scenario == "contextEdge" ? "feature.reduce() + read(Notes())" : "feature.reduce()"
    let expectedSharing = scenario == "notes" ? 2 : scenario == "both" || independentCall ? 9 : scenario == "mixedEscape" ? 14 : 7
    func declaration(_ name: String, value: String) -> String {
        let cases = kind == "indirect enum" ? "case instance; init() { self = .instance }; " : ""
        let type = "\(kind) \(name): \(conformances) { \(cases)var value: \(valueType) { \(value) } }"
        return nested ? "extension Namespace { \(type) }" : type
    }
    let files = ["Common.swift": common ?? """
    protocol Feature { var value: Int { get }; func reduce() -> Int }
    extension Feature { func reduce() -> Int { value } }
    func send<R: Feature>(_ feature: R) -> Int { \(sendBody) }
    func read<R: Feature>(_ feature: R) -> Int { feature.value }
    func relay<T: Feature>(_ feature: T) -> Int { send(feature) }
    func recursive<T: Feature>(_ feature: T, _ n: Int) -> Int {
        if n == 0 { return send(feature) }; return recursive(feature, n - 1)
    }
    func unknown(_ feature: any Feature) -> Int { send(feature) }
    func escape<R: Feature>(_ feature: R) -> () -> Int { { send(feature) } }
    func input(_ feature: Sharing) -> Int { send(feature) }
    """, "Notes.swift": """
    \(declaration("Notes", value: "notesValue()"))
    func notesValue() -> Int { 2 }
    \(isolation)func notesTitle() -> Int { send(\(qualifier)Notes()) }
    """, "Sharing.swift": """
    \(declaration("Sharing", value: "7"))
    \(isolation)func sharingTitle() -> Int { \(sharing) }
    """, "Tests.swift": """
    import Testing
    \(isolation)@Suite struct TitleTests {
        @Test func notes() { #expect(notesTitle() == \(independentCall ? 4 : 2)) }
        @Test func sharing() { #expect(sharingTitle() == \(expectedSharing)) }
    }
    """, "UI.swift": """
    import Testing
    @Suite struct NotesUI { @Test func launch() {} }
    @Suite struct SharingUI { @Test func launch() {} }
    """]
    for (file, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(file)) }
    func query(_ arguments: [String]) throws -> String {
        try CommandRunner.run("xcrun", arguments, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let platform = try query(["--sdk", "macosx", "--show-sdk-platform-path"])
    let sdk = try query(["--sdk", "macosx", "--show-sdk-path"])
    let compiler = try query(["--find", "swiftc"])
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let arguments = ["-module-name", "Fixture", "-Onone", "-g", "-sdk", sdk, "-plugin-path", plugins.path,
                     "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib"] + files.keys.sorted().map { root.appendingPathComponent($0).path }
    let tests = ["Unit/TitleTests/notes()", "Unit/TitleTests/sharing()", "UI/NotesUI/launch()", "UI/SharingUI/launch()"]
    let crosses = !["separate", "direct", "relay", "recursive"].contains(scenario)
    var reference: [String]?
    for capture in [false, true] {
        let sil = root.appendingPathComponent(capture ? "capture.sil" : "replay.sil")
        _ = try query((capture ? ["swiftc", "-frontend", "-c"] : ["swiftc", "-whole-module-optimization", "-emit-sil"]) + arguments +
            (capture ? ["-sil-output-path", sil.path, "-o", root.appendingPathComponent("fixture.o").path] : ["-o", sil.path]))
        // Exercise compiler-fragment persistence before contextual binding.
        let parsed = try GraphArchive.decodeValue(SILModule.self, from: GraphArchive.encodeValue(SILParser.parse(file: sil, module: "Fixture", sourceRoot: root)))
        var graph = DependencyGraph(functions: parsed.functions), tables = parsed.dispatchTargets
        let send = try #require(graph.functions.values.first { $0.name.hasPrefix("send<") })
        switch scenario {
        case "missing": graph.functions[send.id]?.genericDispatch = nil
        case "version": graph.functions[send.id]?.genericDispatch?.version = 1
        case "origins": graph.functions[send.id]?.captureModules = ["Fixture", "Other"]
        case "missingOrigin":
            for id in graph.functions.keys where graph.functions[id]?.name == "sharingTitle()" {
                graph.functions[id]?.genericDispatch = nil
            }
        case "witness": tables.removeValue(forKey: SILGenericDispatch.witnessPrefix + "Fixture:Feature.reduce@witness:Sharing")
        case "conflicting":
            var conflicting = send; conflicting.genericDispatch?.version = 0
            graph.functions[send.id]?.mergeEvidence(conflicting)
        case "ambiguous":
            tables[SILGenericDispatch.witnessPrefix + "Fixture:Feature.reduce@witness:Sharing"] = tables["Feature.reduce"]
        case "collision":
            tables["Feature.reduce@witness:Sharing"] = tables["Feature.reduce"]
        case "missingForwarder", "oldForwarder":
            let id = try #require(tables["Feature.reduce@witness:Sharing"]?.first)
            if scenario == "missingForwarder" { graph.functions[id]?.genericDispatch = nil }
            else { graph.functions[id]?.genericDispatch?.version = 2 }
        case "missingRefinement":
            let key = SILGenericDispatch.baseProtocolKey(module: "Fixture", receiver: "Sharing", derived: "Child")
            #expect(tables.removeValue(forKey: key) == ["Feature"])
        case "missingBase":
            let key = SILGenericDispatch.baseProtocolKey(module: "Fixture", receiver: "Sharing", derived: "Feature")
            #expect(tables.removeValue(forKey: key) == ["HasValue"])
            // A shared ancestor doesn't establish that either protocol refines the other.
            tables[key] = ["Common"]
            tables[SILGenericDispatch.baseProtocolKey(module: "Fixture", receiver: "Sharing", derived: "HasValue")] = ["Common"]
        case "missingProvider", "missingRequirement":
            let key = SILGenericDispatch.directProtocolKey(module: "Fixture", receiver: "Sharing")
            let missing = scenario == "missingProvider" ? "Other" : "Feature"
            #expect(tables[key]?.remove(missing) == missing)
        case "missingProviderLink", "missingRequirementLink":
            let provider = scenario == "missingProviderLink"
            let key = SILGenericDispatch.baseProtocolKey(module: "Fixture", receiver: "Sharing", derived: provider ? "Provider" : "Combined")
            let missing = provider ? "Other" : "Feature"
            #expect(tables[key]?.remove(missing) == missing)
        case "ambiguousProvider":
            tables[SILGenericDispatch.witnessPrefix + "Fixture:Other.value@witness:Sharing"] = tables["Other.value"]
        case "differentMethod", "oldMethod", "differentConstraint":
            let method = try #require(graph.functions.values.first { $0.genericDispatch?.witnesses["Feature.value"] != nil })
            let signature = try #require(method.genericDispatch?.defaultMethod)
            if scenario == "oldMethod" {
                graph.functions[method.id]?.genericDispatch?.version = 3
            } else if scenario == "differentConstraint" {
                #expect(signature.contains("Self : Marker"))
                graph.functions[method.id]?.genericDispatch?.defaultMethod = signature.replacingOccurrences(of: "Marker", with: "Other")
            } else {
                graph.functions[method.id]?.genericDispatch?.defaultMethod = "different convention"
            }
        case "ambiguousGetter":
            tables[SILGenericDispatch.witnessPrefix + "Fixture:Feature.value@witness:Sharing"] = tables["Feature.value"]
        default: break
        }
        XcodeCompilerGraph.resolveDispatch(&graph, tables: tables)
        let resolved = graph.functions
        XcodeCompilerGraph.resolveDispatch(&graph, tables: tables)
        #expect(graph.functions == resolved)
        var snapshot = XcodeTestGraph(targets: [
            .init(name: "App", productType: "com.apple.product-type.application", sourceFiles: ["Common.swift", "Notes.swift", "Sharing.swift"]),
            .init(name: "Unit", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: ["Tests.swift"]),
            .init(name: "UI", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["UI.swift"])
        ], tests: tests)
        snapshot.modules = ["App": "Fixture", "Unit": "Fixture", "UI": "Fixture"]
        snapshot.sources = Dictionary(uniqueKeysWithValues: files.map { ("Fixture:" + $0.key, SwiftSourceSnapshot.parse($0.value, path: $0.key, module: "Fixture")) })
        XcodeCompilerGraph.bind(tests: tests, modules: snapshot.modules, sources: snapshot.sources, graph: &graph)
        snapshot.dependencies = graph
        snapshot.mappings = UIFeatureMappings(features: [
            .init(name: "notes", sources: ["Notes.swift"], tests: ["UI/NotesUI"]),
            .init(name: "sharing", sources: ["Sharing.swift"], tests: ["UI/SharingUI"])
        ], runtimeDependencyPolicy: .declared)
        snapshot.mappings?.sourceLocationPolicy = .diagnosticLineColumn
        let leaves = Set(graph.functions.values.filter { $0.name == "notesValue()" }.map(\.id))
        try #require(!leaves.isEmpty)
        #expect(graph.dependencyPath(from: graph.tests[tests[0]] ?? [], to: leaves) != nil)
        #expect((graph.dependencyPath(from: graph.tests[tests[1]] ?? [], to: leaves) != nil) == crosses)
        #expect((DependencyIndex(graph).paths(to: leaves).path(from: graph.tests[tests[1]] ?? []) != nil) == crosses)
        // Generic roots with no call-site binding still reach every conformance.
        #expect(graph.dependencyPath(from: [send.id], to: leaves) != nil)
        for data in [try GraphArchive.encode(snapshot), try JSONEncoder().encode(snapshot)] {
            let restored = try GraphArchive.decode(data)
            var previous = restored
            previous.sources["Fixture:Notes.swift"] = .parse(files["Notes.swift"]!.replacingOccurrences(of: "{ 2 }", with: "{ 1 }"), path: "Notes.swift", module: "Fixture")
            let report = XcodeFineSelector.select(current: restored, previous: previous, changes: [.init(path: "Notes.swift")], baseRevision: "base")
            let headOnly = XcodeHeadOnlySelector.select(current: restored,
                source: .init(base: previous.sources, mappings: restored.mappings), changes: [.init(path: "Notes.swift")], baseRevision: "base")
            let possible = ["unknown", "escaped", "mixedEscape", "witness", "ambiguous", "collision",
                            "missingForwarder", "oldForwarder", "differentMethod", "oldMethod", "ambiguousGetter",
                            "missingRefinement", "missingBase", "differentConstraint",
                            "missingProvider", "missingRequirement", "ambiguousProvider",
                            "missingProviderLink", "missingRequirementLink"].contains(scenario)
            for selection in [report, headOnly] {
                let units = Set(selection.explanations.filter { $0.kind == "dependency" && $0.test.hasPrefix("Unit/") }.map(\.test))
                let mapped = Set(selection.explanations.filter { $0.kind == "explicitMapping" }.map(\.test))
                #expect(units == (crosses ? Set(tests.prefix(2)) : [tests[0]]), "\(selection.explanations)")
                #expect(mapped == (crosses ? Set(tests.suffix(2)) : [tests[2]]), "\(selection.explanations)")
                if !crosses || scenario == "notes" {
                    #expect(!selection.explanations.contains { $0.reason.contains("unresolved generic dispatch") })
                }
            }
            if possible || independentCall {
                for selection in [report, headOnly] {
                    #expect(selection.explanations.contains { $0.test == tests[1] && $0.kind == "dependency" && $0.reason.contains("unresolved generic dispatch") == possible })
                    #expect(selection.explanations.contains { $0.test == tests[3] && $0.kind == "explicitMapping" && $0.reason.contains("unresolved generic dispatch") == possible })
                }
                let restoredGraph = try #require(restored.dependencies)
                let regions = restoredGraph.functions.values.filter { $0.name == "notesValue()" }.flatMap(\.regions)
                let staticReport = StaticSelector.select(current: restoredGraph, previous: restoredGraph,
                    changes: [.init(path: "Notes.swift", oldRegions: regions, newRegions: regions)], baseRevision: "base")
                #expect(staticReport.explanations.contains { $0.test == tests[1] && $0.kind == "dependency" && $0.reason.contains("unresolved generic dispatch") == possible })
                if independentCall {
                    let path = try #require(restoredGraph.dependencyPath(from: restoredGraph.tests[tests[1]] ?? [], to: leaves))
                    let sendIndex = try #require(path.firstIndex(of: send.id))
                    #expect(!SILGenericDispatch.hasUnresolvedDispatch(on: Array(path[...sendIndex]), in: restoredGraph))
                    #expect(!SILGenericDispatch.hasUnresolvedDispatch(on: path, in: restoredGraph))
                    if scenario == "contextEdge" {
                        #expect(path[sendIndex + 1].contains("@generic:"))
                        #expect(restoredGraph.functions[send.id]?.compilerReferences?.contains(path[sendIndex + 1]) == false)
                    } else {
                        #expect(restoredGraph.functions[send.id]?.compilerReferences?.contains(path[sendIndex + 1]) == true)
                    }
                }
            }
            if scenario == "unknown" || independentCall {
                verifyGenericUIFeatureDependencies(current: restored, previous: previous, possibleSharing: !independentCall)
            }
            if let reference { #expect(report.selectedTests == reference) }
            else { reference = report.selectedTests }
            if common == nil && ["separate", "unknown"].contains(scenario) {
                var beforeHelperEdit = restored
                beforeHelperEdit.sources["Fixture:Common.swift"] = .parse(files["Common.swift"]!.replacingOccurrences(
                    of: "{ feature.reduce() }", with: "{ feature.reduce() + 1 }"), path: "Common.swift", module: "Fixture")
                let restoredGraph = try #require(restored.dependencies)
                let regions = try #require(restoredGraph.functions[send.id]).regions
                let helperEdits = [
                    XcodeFineSelector.select(current: restored, previous: beforeHelperEdit,
                        changes: [.init(path: "Common.swift")], baseRevision: "base"),
                    XcodeHeadOnlySelector.select(current: restored,
                        source: .init(base: beforeHelperEdit.sources, mappings: restored.mappings),
                        changes: [.init(path: "Common.swift")], baseRevision: "base")
                ]
                for helperEdit in helperEdits {
                    #expect(Set(helperEdit.explanations.filter { $0.kind == "dependency" && $0.test.hasPrefix("Unit/") }.map(\.test)) == Set(tests.prefix(2)))
                    #expect(Set(helperEdit.explanations.filter { $0.kind == "explicitMapping" }.map(\.test)) == Set(tests.suffix(2)))
                    #expect(!helperEdit.explanations.contains { $0.reason.contains("unresolved generic dispatch") })
                }
                let staticEdit = StaticSelector.select(current: restoredGraph, previous: restoredGraph,
                    changes: [.init(path: "Common.swift", oldRegions: regions, newRegions: regions)], baseRevision: "base")
                #expect(Set(staticEdit.explanations.filter { $0.kind == "dependency" && $0.test.hasPrefix("Unit/") }.map(\.test)) == Set(tests.prefix(2)))
                #expect(!staticEdit.explanations.contains { $0.reason.contains("unresolved generic dispatch") })
            }
        }
    }
}

private func verifyGenericUIFeatureDependencies(current: XcodeTestGraph, previous: XcodeTestGraph, possibleSharing: Bool) {
    let ui = ["UI/SharingUI"]
    let features = current.mappings!.features + [
        UIFeatureMappings.Feature(name: "transitive", tests: ui, dependsOn: ["dependent"]),
        .init(name: "dependent", tests: ui, dependsOn: ["sharing", "possibleCycle"]),
        .init(name: "possibleCycle", tests: ui, dependsOn: ["transitive"]),
        .init(name: "mixedChild", tests: ui, dependsOn: ["mixed"]),
        .init(name: "mixed", tests: ui, dependsOn: ["dependent", "confirmedRelay", "confirmedCycle"]),
        .init(name: "confirmedCycle", tests: ui, dependsOn: ["mixed"]),
        .init(name: "confirmedRelay", tests: ui, dependsOn: ["notes"]),
        .init(name: "direct", sources: ["Notes.swift"], tests: ui, dependsOn: ["dependent"]),
        .init(name: "owned", sources: ["Sharing.swift"], tests: ui, dependsOn: ["confirmedRelay"]),
        .init(name: "isolatedA", tests: ui, dependsOn: ["isolatedB"]),
        .init(name: "isolatedB", tests: ui, dependsOn: ["isolatedA"])
    ]
    for order in [features, Array(features.reversed())] {
        var head = current, base = previous
        head.mappings!.features = order; base.mappings = head.mappings
        let reports = [
            XcodeFineSelector.select(current: head, previous: base, changes: [.init(path: "Notes.swift")], baseRevision: "base"),
            XcodeHeadOnlySelector.select(current: head, source: .init(base: base.sources, mappings: head.mappings),
                changes: [.init(path: "Notes.swift")], baseRevision: "base")
        ]
        for report in reports {
            let matches = report.explanations.filter { $0.kind == "explicitMapping" }
            let sharing: Set<String> = ["sharing", "dependent", "transitive", "possibleCycle"]
            let possible: Set<String> = possibleSharing ? sharing : []
            let confirmed: Set<String> = Set(["notes", "confirmedRelay", "mixed", "mixedChild", "confirmedCycle", "direct", "owned"]).union(possibleSharing ? [] : sharing)
            #expect(Set(matches.compactMap { $0.path.first }) == possible.union(confirmed))
            for match in matches {
                #expect(match.reason.contains("unresolved generic dispatch") == possible.contains(match.path[0]), "\(match)")
                // Upgrading an existing possible match must also replace its
                // path with the independently confirmed dependency's evidence.
                if possibleSharing && ["mixed", "owned"].contains(match.path[0]) {
                    #expect(match.path.dropFirst().first == "confirmedRelay", "\(match)")
                }
            }
        }
    }
}

@Test(arguments: ["tables", "source"])
func genericDispatchUncertaintyTracksOnlyCandidateEdges(binding: String) throws {
    let region = SourceRegion(path: "Common.swift", startLine: 1, endLine: 1)
    var root = FunctionNode(id: "root", module: "Fixture", name: "send<A>(_:)", regions: [region],
        dependencies: ["direct", "directOverlap"],
        dynamicDeclarations: ["Feature.reduce", "Other.value@witness:Notes"])
    root.captureModules = ["Fixture"]
    root.compilerReferences = root.dependencies
    root.genericDispatch = .init(module: "Fixture", parameters: ["R"], parameterOperands: ["R": 0], calls: [:],
        witnesses: ["Feature.reduce": ["R"], "Other.value": ["Notes"]])
    let broad: Set<String> = ["broadOnly", "directOverlap", "concreteOverlap"]
    let concrete: Set<String> = ["concreteOnly", "concreteOverlap"]
    var functions = [root.id: root]
    for id in broad.union(concrete).union(["direct"]) {
        functions[id] = FunctionNode(id: id, module: "Fixture",
            name: broad.contains(id) ? "Feature.reduce()" : "Other.value.getter", regions: [region])
    }
    var graph = DependencyGraph(functions: functions)
    var tables = ["Other.value@witness:Notes": concrete]
    if binding == "tables" { tables["Feature.reduce"] = broad }
    XcodeCompilerGraph.resolveDispatch(&graph, tables: tables)
    let resolved = graph.functions
    XcodeCompilerGraph.resolveDispatch(&graph, tables: tables)
    #expect(graph.functions == resolved)
    XcodeCompilerGraph.bind(tests: [], modules: [:], sources: [:], graph: &graph)
    let bound = graph.functions
    XcodeCompilerGraph.bind(tests: [], modules: [:], sources: [:], graph: &graph)
    #expect(graph.functions == bound)
    #expect(graph.functions[root.id]?.dependencies == broad.union(concrete).union(["direct"]))
    var snapshot = XcodeTestGraph(targets: [], tests: [])
    snapshot.dependencies = graph
    for data in [try GraphArchive.encode(snapshot), try JSONEncoder().encode(snapshot)] {
        let restored = try #require(try GraphArchive.decode(data).dependencies)
        #expect(SILGenericDispatch.hasUnresolvedDispatch(on: ["root", "broadOnly"], in: restored))
        for target in ["direct", "directOverlap", "concreteOnly", "concreteOverlap"] {
            #expect(!SILGenericDispatch.hasUnresolvedDispatch(on: ["root", target], in: restored))
        }
        #expect(!SILGenericDispatch.hasUnresolvedDispatch(on: [], in: restored))
        #expect(!SILGenericDispatch.hasUnresolvedDispatch(on: ["root"], in: restored))
    }
}

@Test(arguments: ["value", "dictionary", "nestedDictionary"])
func sameNamedImportedGenericReceiverCannotUseLocalWitnessIdentity(layout: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("generic-identity-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let foreign = root.appendingPathComponent("Foreign.swift")
    try """
    public protocol Feature { func reduce() -> Int }
    public struct Sharing: Feature {
        public init() {}; public func reduce() -> Int { 17 }
    }
    """.write(to: foreign, atomically: true, encoding: .utf8)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "Foreign", foreign.path,
        "-emit-module-path", root.appendingPathComponent("Foreign.swiftmodule").path], at: root)
    let source = root.appendingPathComponent("App.swift"), sil = root.appendingPathComponent("App.sil")
    let dictionary = layout == "nestedDictionary" ? "Dictionary<Int, Dictionary<Int, Int>>" : "Dictionary<Int, Int>"
    let parameters = layout == "value" ? "_ value: R" : "_ dictionary: \(dictionary), _ value: R, _ decoy: Sharing"
    func arguments(_ value: String) -> String { layout == "value" ? value : "[:], \(value), Sharing()" }
    try """
    import Foreign
    struct Notes: Feature { func reduce() -> Int { notesValue() } }
    struct Sharing: Feature { func reduce() -> Int { 7 } }
    func notesValue() -> Int { 2 }
    func send<R: Feature>(\(parameters)) -> Int { value.reduce() }
    func local() -> Int { send(\(arguments("Sharing()"))) }
    func imported() -> Int { send(\(arguments("Foreign.Sharing()"))) }
    """.write(to: source, atomically: true, encoding: .utf8)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-sil", "-whole-module-optimization", "-Onone", "-g",
        "-I", root.path, "-module-name", "App", source.path, "-o", sil.path], at: root)
    let parsed = try SILParser.parse(file: sil, module: "App", sourceRoot: root)
    var graph = DependencyGraph(functions: parsed.functions)
    XcodeCompilerGraph.resolveDispatch(&graph, tables: parsed.dispatchTargets)
    let local = try #require(parsed.functions.values.first { $0.name == "local()" })
    let imported = try #require(parsed.functions.values.first { $0.name == "imported()" })
    let leaf = try #require(parsed.functions.values.first { $0.name == "notesValue()" })
    #expect(graph.dependencyPath(from: [local.id], to: [leaf.id]) == nil)
    // Imported conformance evidence is absent. Printed `Sharing` cannot become
    // proof that this is App.Sharing; its unresolved path remains conservative.
    #expect(graph.dependencyPath(from: [imported.id], to: [leaf.id]) != nil)
}
