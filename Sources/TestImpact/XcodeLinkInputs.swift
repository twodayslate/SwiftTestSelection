// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

enum XcodeLinkInputs {
    /// Apple dependency-info consists of an opcode followed by a NUL-terminated UTF-8 string.
    /// Only input records identify files opened by the linker. Output and unsuccessful
    /// search records do not establish that a file was read.
    static func dependencies(_ data: Data, primaryOutput: String, declaredOutputs: Set<String>) -> [String]? {
        var index = data.startIndex
        var inputs: [String] = []
        var hasVersion = false, hasPrimaryOutput = false
        while index < data.endIndex {
            let opcode = data[index]
            let start = data.index(after: index)
            guard let end = data[start...].firstIndex(of: 0), start != end,
                  let value = String(data: data[start..<end], encoding: .utf8) else { return nil }
            if !hasVersion {
                guard opcode == 0 else { return nil }
                hasVersion = true
            } else {
                switch opcode {
                case 0x10: inputs.append(value)
                case 0x11: break
                case 0x40:
                    guard declaredOutputs.contains(value) else { return nil }
                    if value == primaryOutput { hasPrimaryOutput = true }
                default: return nil
                }
            }
            index = data.index(after: end)
        }
        return hasPrimaryOutput && !inputs.isEmpty ? inputs : nil
    }

    static func output(_ args: [String]) -> String? {
        guard let flag = args.firstIndex(of: "-o"), flag == args.lastIndex(of: "-o"), flag + 1 < args.count else { return nil }
        return args[flag + 1]
    }

    /// Built-in XCBuild linker tasks put the invocation in the build log. Bind it
    /// by its unique output, and use the working directory printed with that invocation.
    static func commands(_ commands: [String: XcodeBuildEvidence.Command], log: String) -> [String: XcodeBuildEvidence.Command] {
        guard commands.values.contains(where: { $0.tool == "linker" }) else { return commands }
        var links: [String: [(args: [String], directory: String)]] = [:]
        let lines = log.components(separatedBy: "\n")
        for index in lines.indices where lines[index].hasPrefix("Ld ") && index + 2 < lines.count {
            guard let cd = try? XcodeSourceFileList.parse(lines[index + 1]), cd.count == 2, cd[0] == "cd", cd[1].hasPrefix("/"),
                  let args = try? XcodeSourceFileList.parse(lines[index + 2]), let output = output(args) else { continue }
            links[output, default: []].append((args, cd[1]))
        }
        return commands.mapValues { command in
            guard command.tool == "linker", command.args?.isEmpty != false else { return command }
            let matches = (command.outputs ?? []).filter { $0.hasPrefix("/") }.flatMap { links[$0] ?? [] }
            guard matches.count == 1 else { return command }
            var bound = command
            bound.args = matches[0].args
            bound.workingDirectory = matches[0].directory
            // XCBuild's built-in linker omits LD_GENERATE_MAP_FILE from its
            // output list. Bind this output-only operand from the same unique
            // logged invocation; manifestOperands still requires a build path.
            var words: [String] = [], raw = matches[0].args.dropFirst()
            while let word = raw.popFirst() {
                if word == "-Xlinker" || word == "-Xclang-linker" {
                    guard let value = raw.popFirst() else { return command }
                    words.append(value)
                } else if word.hasPrefix("-Wl,") { words += word.dropFirst(4).components(separatedBy: ",") }
                else { words.append(word) }
            }
            if words.filter({ $0 == "-map" }).count == 1, let index = words.firstIndex(of: "-map"), index + 1 < words.count {
                bound.outputs = (bound.outputs ?? []) + [words[index + 1]]
            }
            return bound
        }
    }

    /// Older captures sealed the command and its XCBuild producers, but did not
    /// seal ld's dependency-info file. Interpret only ordinary Xcode link recipes.
    /// Unknown options and response files require a new capture.
    static func manifestOperands(_ command: XcodeBuildEvidence.Command, fileLists: Set<String>,
                                   build: String, sdkRoots: Set<String>, sdkStubs: Set<String> = [],
                                   hasDependencyRecords: Bool = false, diagnostic: (String) -> Void = { _ in }) -> [String]? {
        guard let args = command.args, let executable = args.first,
              ["clang", "clang++", "swiftc"].contains((executable as NSString).lastPathComponent) else { return nil }
        var completed = false
        var current = executable
        defer { if !completed { diagnostic("Unsupported linker argument or operand: " + current) } }
        let driver = (executable as NSString).lastPathComponent
        var words = ArraySlice<String>()
        var raw = args.dropFirst()
        while let argument = raw.popFirst() {
            current = argument
            // These are driver switches, not ld options. None accepts an operand.
            if ["-emit-executable", "-suppress-warnings", "-no-stdlib-rpath"].contains(argument) {
                guard driver == "swiftc", argument != "-emit-executable" || hasDependencyRecords else { return nil }
                continue
            }
            if argument == "-fobjc-arc" {
                guard hasDependencyRecords, driver == "clang" || driver == "clang++" else { return nil }
                // Older deployment targets can add libarclite implicitly. Require
                // sealed positive ld records, not merely the explicit operands.
                continue
            }
            if argument == "-Xlinker" || argument == "-Xclang-linker" {
                guard let forwarded = raw.popFirst() else { return nil }
                words.append(forwarded)
            } else if argument.hasPrefix("-Wl,") {
                words.append(contentsOf: argument.dropFirst(4).components(separatedBy: ","))
            } else { words.append(argument) }
        }
        func inBuild(_ value: String) -> Bool {
            XcodeResourceInputs.path(value, relativeTo: "")?.hasPrefix(build + "/") == true
        }
        func searchDirectory(_ value: String) -> Bool {
            guard value.hasPrefix("/"), let path = XcodeResourceInputs.path(value, relativeTo: "") else { return false }
            return path == "/usr/lib/swift" || inBuild(value) || sdkRoots.contains(where: (path + "/").hasPrefix)
        }
        func literal(_ value: String?) -> Bool {
            guard let value, !value.isEmpty else { return false }
            return !value.hasPrefix("-") && !value.hasPrefix("@") && !value.contains("/")
        }
        var inputs: [String] = [], requiredSDKStubs: [String] = []
        var sdkPaths = Set<String>()
        while let word = words.popFirst() {
            current = word
            switch word {
            case "-reproducible", "-bundle", "-dynamiclib", "-emit-library", "-no_warn_duplicate_libraries",
                 "-fobjc-link-runtime", "-fprofile-instr-generate", "-no_deduplicate", "-rdynamic", "-dead_strip",
                 "-debug_variant", "-no_adhoc_codesign", "-link-objc-runtime", "-profile-generate", "-fapplication-extension",
                 "-nostdlib", "-r", "-w", "-Os", "-O0", "-ObjC", "-needed-lXCTestSwiftSupport", "-lXCTestSwiftSupport": continue
            case "-e", "-target", "-framework", "-needed_framework", "-objc_abi_version":
                guard literal(words.popFirst()) else { return nil }
            case "-weak_framework":
                guard let name = words.popFirst(), literal(name) else { return nil }
                requiredSDKStubs.append("/System/Library/Frameworks/" + name + ".framework/" + name + ".tbd")
            case "-alias":
                guard literal(words.popFirst()), literal(words.popFirst()) else { return nil }
            case "-rpath", "-install_name":
                guard let value = words.popFirst(), value == "@executable_path" || value == "@loader_path" || value.hasPrefix("/") || value.hasPrefix("@rpath/") ||
                    value.hasPrefix("@loader_path/") || value.hasPrefix("@executable_path/") else { return nil }
            case "-isysroot", "-sdk":
                guard let directory = words.popFirst(), searchDirectory(directory),
                      let sdk = XcodeResourceInputs.path(directory, relativeTo: "") else { return nil }
                sdkPaths.insert(sdk)
            case "-L", "-F", "-Fsystem", "-iframework":
                guard let directory = words.popFirst(), searchDirectory(directory) else { return nil }
            case "-object_path_lto", "-dependency_info", "-o":
                guard let output = words.popFirst(), output.hasPrefix("/"), inBuild(output) else { return nil }
            case "-map":
                guard let output = words.popFirst(), output.hasPrefix("/"), inBuild(output),
                      command.outputs?.contains(output) == true else { return nil }
            case "-add_ast_path", "-bundle_loader", "-sectcreate":
                if word == "-sectcreate", !(literal(words.popFirst()) && literal(words.popFirst())) { return nil }
                guard let input = words.popFirst(), !input.hasPrefix("@"), !input.hasPrefix("-") else { return nil }
                inputs.append(input)
            case "-filelist":
                guard let list = words.popFirst(), fileLists.contains(list), command.inputs?.contains(list) == true else { return nil }
            case "-l":
                guard let name = words.popFirst(), literal(name) else { return nil }
                requiredSDKStubs.append("/usr/lib/lib" + name + ".tbd")
            default:
                if word.hasPrefix("-l") || word.hasPrefix("-weak-l") {
                    let name = String(word.dropFirst(word.hasPrefix("-weak-l") ? 7 : 2))
                    guard literal(name) else { return nil }
                    requiredSDKStubs.append("/usr/lib/lib" + name + ".tbd")
                    continue
                }
                if word.hasPrefix("-L") || word.hasPrefix("-F") {
                    guard searchDirectory(String(word.dropFirst(2))) else { return nil }
                } else if word.hasPrefix("@") {
                    let list = String(word.dropFirst())
                    guard executable.hasSuffix("/swiftc"), fileLists.contains(list), command.inputs?.contains(list) == true else { return nil }
                } else {
                    // A linked package binary can be declared through its framework directory.
                    // Pass the positional input through the same repository/producer checks.
                    guard !word.isEmpty, !word.hasPrefix("-") else { return nil }
                    inputs.append(word)
                }
            }
        }
        if !requiredSDKStubs.isEmpty {
            guard sdkPaths.count == 1, let activeSDK = sdkPaths.first,
                  requiredSDKStubs.allSatisfy({ sdkStubs.contains(activeSDK + $0) }) else { return nil }
        }
        completed = true
        return inputs
    }
}
