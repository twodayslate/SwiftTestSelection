// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// A closed compiler pattern for an immutable static String? environment read.
/// This identifies the input; it never supplies a value or assumes an absent key.
enum SILProcessEnvironment {
    struct Evidence: Codable, Equatable, Sendable {
        var version = 1
        var kind: String
        var global: String
        var initializer: String?
        var key: String?
    }

    private static let bridge = "$sSD10FoundationE36_unconditionallyBridgeFromObjectiveCySDyxq_GSo12NSDictionaryCSgFZ"
    private static let subscriptGetter = "$sSDyq_Sgxcig"
    private static let process = "objc_method ProcessInfo.processInfo!getter.foreign : (ProcessInfo.Type) -> () -> ProcessInfo"
    private static let environment = "objc_method ProcessInfo.environment!getter.foreign : (ProcessInfo) -> () -> [String : String]"

    /// All instructions are matched, including the once token and the returned
    /// global. Merely finding an environment call or a similarly named getter
    /// cannot establish that its result is the immutable value consumed later.
    static func analyze(_ lines: [String]) -> Evidence? {
        guard let header = lines.first, header.containsASCII("[global_init") else { return nil }
        let body = lines.dropFirst().filter {
            !$0.hasPrefix("//") && !$0.hasPrefix("debug_value ") && !$0.hasPrefix("debug_value_addr ") && $0 != "}"
        }.joined(separator: "\n")
        if header.contains("[global_init]"),
           let fields = Pattern.groups(#"^bb0:\n%0 = global_addr @([^ ]+) : \$\*Builtin.Word\n%1 = address_to_pointer %0 to \$Builtin.RawPointer\n%2 = function_ref @([^ ]+) : \$@convention\(c\) \(Builtin.RawPointer\) -> \(\)\n%3 = builtin "once"\(%1, %2\) : \$Builtin.SILToken\n%4 = global_addr @([^ ]+) : \$\*Optional<String> depends_on %3\n%5 = address_to_pointer %4 to \$Builtin.RawPointer\nreturn %5$"#, in: normalized(body)),
           fields[0].hasSuffix("_Wz"), fields[1] == String(fields[0].dropLast()) + "Z" {
            return Evidence(kind: "addressor", global: fields[2], initializer: fields[1])
        }
        guard header.contains("[global_init_once_fn]"),
              let global = Pattern.groups(#"\nalloc_global @([^\n]+)\n"#, in: "\n" + body)?.first,
              let literal = Pattern.groups(#"string_literal utf8 (".*")"#, in: body)?.first,
              let data = literal.data(using: .utf8), let key = try? JSONDecoder().decode(String.self, from: data),
              key.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let pattern = """
        bb0(%0 : $Builtin.RawPointer):
        alloc_global @\(global)
        %1 = global_addr @\(global) : $*Optional<String>
        %2 = metatype $@objc_metatype ProcessInfo.Type
        %3 = objc_method %2, #ProcessInfo.processInfo!getter.foreign : (ProcessInfo.Type) -> () -> ProcessInfo, $@convention(objc_method) (@objc_metatype ProcessInfo.Type) -> @autoreleased ProcessInfo
        %4 = apply %3(%2) : $@convention(objc_method) (@objc_metatype ProcessInfo.Type) -> @autoreleased ProcessInfo
        %5 = objc_method %4, #ProcessInfo.environment!getter.foreign : (ProcessInfo) -> () -> [String : String], $@convention(objc_method) (ProcessInfo) -> @autoreleased Optional<NSDictionary>
        %6 = apply %5(%4) : $@convention(objc_method) (ProcessInfo) -> @autoreleased Optional<NSDictionary>
        strong_release %4
        %7 = function_ref @\(bridge) : $@convention(method) <τ_0_0, τ_0_1 where τ_0_0 : Hashable> (@guaranteed Optional<NSDictionary>, @thin Dictionary<τ_0_0, τ_0_1>.Type) -> @owned Dictionary<τ_0_0, τ_0_1>
        %8 = metatype $@thin Dictionary<String, String>.Type
        %9 = apply %7<String, String>(%6, %8) : $@convention(method) <τ_0_0, τ_0_1 where τ_0_0 : Hashable> (@guaranteed Optional<NSDictionary>, @thin Dictionary<τ_0_0, τ_0_1>.Type) -> @owned Dictionary<τ_0_0, τ_0_1>
        release_value %6
        %10 = string_literal utf8 \(literal)
        %11 = integer_literal $Builtin.Word, \(key.utf8.count)
        %12 = integer_literal $Builtin.Int1, -1
        %13 = metatype $@thin String.Type
        %14 = function_ref @\(SILBranchReferences.stringLiteral) : $@convention(method) (Builtin.RawPointer, Builtin.Word, Builtin.Int1, @thin String.Type) -> @owned String
        %15 = apply %14(%10, %11, %12, %13) : $@convention(method) (Builtin.RawPointer, Builtin.Word, Builtin.Int1, @thin String.Type) -> @owned String
        %16 = alloc_stack $String
        store %15 to %16
        %17 = function_ref @\(subscriptGetter) : $@convention(method) <τ_0_0, τ_0_1 where τ_0_0 : Hashable> (@in_guaranteed τ_0_0, @guaranteed Dictionary<τ_0_0, τ_0_1>) -> @out Optional<τ_0_1>
        %18 = apply %17<String, String>(%1, %16, %9) : $@convention(method) <τ_0_0, τ_0_1 where τ_0_0 : Hashable> (@in_guaranteed τ_0_0, @guaranteed Dictionary<τ_0_0, τ_0_1>) -> @out Optional<τ_0_1>
        release_value %9
        destroy_addr %16
        dealloc_stack %16
        %19 = tuple ()
        return %19
        """
        guard normalized(body) == pattern else { return nil }
        return Evidence(kind: "initializer", global: global, key: key)
    }

    private static func normalized(_ body: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"%[0-9]+"#) else { return "" }
        var output = body, names: [String: String] = [:]
        let text = body as NSString
        let matches = regex.matches(in: body, range: NSRange(location: 0, length: text.length))
        for match in matches {
            let original = text.substring(with: match.range)
            if names[original] == nil { names[original] = "%" + String(names.count) }
        }
        for match in matches.reversed() {
            let original = text.substring(with: match.range)
            guard let range = Range(match.range, in: output), let replacement = names[original] else { return "" }
            output.replaceSubrange(range, with: replacement)
        }
        return output
    }

    /// Called only after source and SDK identity checks. Even then, both bodies,
    /// exact globals and full dependency inventories must agree.
    static func addressors(key: String, module: String, source: String, graph: DependencyGraph) -> Set<String> {
        Set(graph.functions.values.compactMap { addressor in
            guard addressor.module == module, addressor.regions.contains(where: { $0.path == source }),
                  let proof = addressor.processEnvironment, proof.version == 1, proof.kind == "addressor",
                  let initializerID = proof.initializer, addressor.compilerReferences == [initializerID],
                  addressor.dependencies == [initializerID], addressor.independentDependencies == [],
                  let initializer = graph.functions[initializerID], initializer.module == module,
                  let origin = initializer.processEnvironment, origin.version == 1, origin.kind == "initializer",
                  origin.global == proof.global, origin.key == key,
                  initializer.compilerReferences == [bridge, subscriptGetter, SILBranchReferences.stringLiteral],
                  initializer.dependencies == initializer.compilerReferences, initializer.independentDependencies == [],
                  initializer.dynamicCallSignatures == [process, environment],
                  [bridge, subscriptGetter, SILBranchReferences.stringLiteral].allSatisfy({ graph.functions[$0]?.hasProjectRuntimeContext != true }) else { return nil }
            return addressor.id
        })
    }
}
