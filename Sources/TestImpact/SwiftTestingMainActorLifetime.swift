// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Authenticate only the compiler's owned MainActor singleton and its executor
/// hops. The remaining body still needs the ordinary instruction, continuation,
/// reference and state proofs. A source attribute is not lifetime evidence.
enum SwiftTestingMainActorLifetime {
    static let getter = "$sScM6sharedScMvgZ"

    static func removingVerifiedOperations(_ raw: [String]) -> [String]? {
        let lines = raw.map {
            $0.components(separatedBy: ", loc ")[0].components(separatedBy: ", scope ")[0]
                .components(separatedBy: " // ")[0].trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && !$0.hasPrefix("//") && !$0.hasPrefix("debug_value") }
        let reference = #"^(%\d+) = function_ref @"# + NSRegularExpression.escapedPattern(for: getter) +
            #" : \$@convention\(method\) \(@thick MainActor.Type\) -> @owned MainActor$"#
        let matches = lines.compactMap { Pattern.groups(reference, in: $0)?.first }
        guard matches.count == 1, let function = matches.first else { return nil }
        let application = #"^(%\d+) = apply "# + NSRegularExpression.escapedPattern(for: function) +
            #"\((%\d+)\) : \$@convention\(method\) \(@thick MainActor.Type\) -> @owned MainActor$"#
        let calls = lines.compactMap { Pattern.groups(application, in: $0) }
        guard calls.count == 1, let call = calls.first else { return nil }
        let actor = call[0], metatype = call[1]
        guard lines.contains(metatype + " = metatype $@thick MainActor.Type") else { return nil }
        var erased = Set<String>()
        var blocks: [String: (acquires: Int, releases: Int, hopsAfterRelease: Bool, next: [String], exit: Bool)] = [:]
        var block: String?
        let labels = try! NSRegularExpression(pattern: #"\bbb\d+\b"#)
        func uses(_ id: String, in line: String) -> Bool {
            line.range(of: NSRegularExpression.escapedPattern(for: id) + #"(?!\d)"#, options: .regularExpression) != nil
        }
        for line in lines.dropFirst() {
            if line.hasPrefix("bb") {
                let name = String(line.prefix { $0 != "(" && $0 != ":" })
                guard blocks[name] == nil else { return nil }
                blocks[name] = (0, 0, false, [], false); block = name
                continue
            }
            guard let block, blocks[block]?.exit == false, blocks[block]?.next.isEmpty == true else { return nil }
            let rhs = line.range(of: " = ").map { String(line[$0.upperBound...]) } ?? line
            if Pattern.groups(reference, in: line) != nil || line == metatype + " = metatype $@thick MainActor.Type" {
                guard block == "bb0" else { return nil }; erased.insert(line); continue
            }
            if Pattern.groups(application, in: line) != nil {
                guard block == "bb0" else { return nil }
                blocks[block]!.acquires += 1; erased.insert(line); continue
            }
            if line == "hop_to_executor " + actor {
                guard block != "bb0" || blocks[block]!.acquires == 1 else { return nil }
                if blocks[block]!.releases > 0 { blocks[block]!.hopsAfterRelease = true }
                erased.insert(line); continue
            }
            if line == "strong_release " + actor {
                guard block != "bb0" || blocks[block]!.acquires == 1 else { return nil }
                blocks[block]!.releases += 1; erased.insert(line); continue
            }
            // A copied, captured, returned, aliased or passed singleton is not
            // the closed executor-only lifetime modeled here.
            guard ![actor, metatype, function].contains(where: { uses($0, in: line) }) else { return nil }
            switch rhs.prefix(while: { $0 != " " }) {
            case "try_apply", "br", "cond_br", "switch_enum", "switch_enum_addr":
                let next = labels.matches(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)).map {
                    (rhs as NSString).substring(with: $0.range)
                }
                guard !next.isEmpty else { return nil }; blocks[block]!.next = next
            case "return", "throw": blocks[block]!.exit = true
            default: break
            }
        }
        guard blocks.count <= 64, blocks["bb0"]?.acquires == 1 else { return nil }
        var active = Set<String>(), complete = Set<String>(), reached = Set<String>()
        func visit(_ id: String, acquired: Int, released: Int) -> Bool {
            let key = id + ":" + String(acquired) + ":" + String(released)
            if complete.contains(key) { return true }
            guard active.insert(id).inserted, let value = blocks[id], !value.hopsAfterRelease else { return false }
            reached.insert(id)
            let a = acquired + value.acquires, r = released + value.releases
            guard a == 1, r <= 1, !(released > 0 && value.releases > 0) else { return false }
            // A release must be in an exit block. Native cleanup has a
            // release on each success/error exit, never before a merge.
            let valid = value.exit ? r == 1 :
                (r == 0 && !value.next.isEmpty && value.next.allSatisfy { visit($0, acquired: a, released: r) })
            active.remove(id)
            if valid { complete.insert(key) }
            return valid
        }
        guard visit("bb0", acquired: 0, released: 0), reached == Set(blocks.keys) else { return nil }
        return raw.filter { original in
            let line = original.components(separatedBy: ", loc ")[0].components(separatedBy: ", scope ")[0]
                .components(separatedBy: " // ")[0].trimmingCharacters(in: .whitespaces)
            return !erased.contains(line)
        }
    }
}
