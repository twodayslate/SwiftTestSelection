// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Testing
@testable import TestImpact

@Test(arguments: ["unchecked_inplace_enum_data_addr", "unchecked_take_enum_data_addr"])
func optionalSinglePayloadProjectionPreservesBranchPrecision(operation: String) throws {
    let body = SILBranchReferences.Body(lines: """
    bb0:
      %0 = function_ref @getMode : $@convention(thin) () -> Optional<String>
      %1 = apply %0() : $@convention(thin) () -> Optional<String>
      %2 = alloc_stack $Optional<String>
      store %1 to %2
      switch_enum_addr %2, case #Optional.some!enumelt: bb1, case #Optional.none!enumelt: bb2
    bb1:
      %3 = \(operation) %2, #Optional.some!enumelt
      %4 = load %3
      %5 = string_literal utf8 "settings"
      %6 = metatype $@thin String.Type
      %7 = function_ref @\(SILBranchReferences.stringEqual) : $@convention(method) (String, String, @thin String.Type) -> Bool
      %8 = apply %7(%4, %5, %6) : $@convention(method) (String, String, @thin String.Type) -> Bool
      %9 = struct_extract %8, #Bool._value
      cond_br %9, bb3, bb2
    bb2:
      %10 = function_ref @other : $@convention(thin) () -> ()
      br bb4
    bb3:
      %11 = function_ref @settings : $@convention(thin) () -> ()
      br bb4
    bb4:
      %12 = tuple ()
      return %12
    """.components(separatedBy: "\n").map(SILBranchReferences.clean))
    for (value, retained, excluded) in [(SILBranchReferences.Value.some(.text("settings")), "settings", "other"),
                                       (.some(.text("notes")), "other", "settings"), (.none, "other", "settings")] {
        let paths = try #require(body.reachable(constants: ["getMode": value], graph: .init()))
        #expect(paths.contains(retained))
        #expect(!paths.contains(excluded))
    }
    let unknown = try #require(body.reachable(constants: [:], graph: .init()))
    #expect(unknown.isSuperset(of: ["settings", "other"]))
    var shadowed = DependencyGraph()
    shadowed.functions[SILBranchReferences.stringEqual] = .init(id: SILBranchReferences.stringEqual,
        module: "Project", name: "shadow", regions: [.init(path: "Project.swift", startLine: 1, endLine: 1)])
    let untrusted = try #require(body.reachable(constants: ["getMode": .some(.text("settings"))], graph: shadowed))
    #expect(untrusted.isSuperset(of: ["settings", "other"]))
    var unrelated = body
    unrelated.lines = unrelated.lines.map { $0.replacingOccurrences(of: operation + " %2, #Optional.some!enumelt",
        with: operation + " %2, #ProjectChoice.some!enumelt") }
    let unmodeled = try #require(unrelated.reachable(constants: ["getMode": .some(.text("settings"))], graph: .init()))
    #expect(unmodeled.isSuperset(of: ["settings", "other"]))
}
