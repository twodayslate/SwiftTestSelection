// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import CoreFoundation
import Foundation

/// Inventory the final images, after the linker has selected archive members.
/// Unknown dylibs, image layouts and stripped registration symbols leave
/// discovery open. A source import list cannot establish these facts.
enum LinkedTestingRecords {
    // Version 20 authenticates nil/default-flag process lookups and the selected
    // SDK automation library without granting callback or hosted isolation.
    static let inventoryVersion = 20

    struct Assertion: Hashable {
        let thunk: String
        let sdk: String

        func verified(in graph: DependencyGraph) -> Bool {
            // The source is a single call with a boolean literal. Confirm the SDK
            // overload and the literal autoclosure, including when a project shadows the name.
            guard let callees = graph.functions[thunk]?.compilerReferences, callees.count == 1,
                  let method = callees.first, var references = graph.functions[method]?.compilerReferences,
                  references.remove(sdk) != nil, references.remove(sdk + "fA0_") != nil, references.count == 1,
                  let literal = references.first, let closure = graph.functions[literal] else { return false }
            return closure.compilerReferences == [] && closure.hasModeledDiscoveryInstructions == true && closure.mayDestroyValue == false
        }
    }

    struct Inventory: Equatable {
        var sdkUIRunner = false
        var records: Set<String> = []
        var assertions: Set<Assertion> = []
        var cases: Set<XCTestDiscoveryCase> = []

        mutating func formUnion(_ other: Self) {
            records.formUnion(other.records)
            assertions.formUnion(other.assertions)
            cases.formUnion(other.cases)
        }
    }

    static func capture(testRun: URL?, products: URL, plainCases: [String: [XCTestDiscoveryCase]] = [:],
                        frameworkCopies: [String: String] = [:], availabilityInputs: [String: LinkedAvailabilityInputs] = [:], diagnostic: @escaping (String, String) -> Void = { _, _ in }) -> [String: Inventory]? {
        let run: URL
        if let testRun { run = testRun }
        else {
            let runs = try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "xctestrun" }
            guard runs?.count == 1, let first = runs?.first else { return nil }
            run = first
        }
        guard let data = try? Data(contentsOf: run),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let configurations = plist["TestConfigurations"] as? [[String: Any]], !configurations.isEmpty else { return nil }
        let root = run.deletingLastPathComponent()
        let productsPath = products.standardizedFileURL.resolvingSymlinksInPath().path
        let objectIndex = LinkedObjectIndex()
        func product(_ path: String) -> URL? {
            let parts = path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "__TESTROOT__", !parts[1].isEmpty,
                  !parts[1].split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == ".." }) else { return nil }
            let bundle = root.appendingPathComponent(String(parts[1])).standardizedFileURL.resolvingSymlinksInPath()
            return bundle.path.hasPrefix(productsPath + "/") ? bundle : nil
        }
        // A test target runs its bundle in its own host process. Repeated plan
        // configurations may load different images for the same target.
        lazy var runtimeCheckers = installedMainThreadCheckers(at: products)
        var checkedLibraries: [URL: Bool] = [:]
        func platformInjection(_ path: Substring) -> Bool {
            guard !path.split(separator: "/").contains("..") else { return false }
            if path.hasPrefix("/usr/lib/") || path.hasPrefix("__SIMRUNTIMEROOT__/usr/lib/") { return true }
            // Xcode can expand the runtime placeholder into a mounted absolute
            // path. Validate that specific diagnostic library in the installed SDK.
            guard path.hasPrefix("/"), path.hasSuffix("/usr/lib/libMainThreadChecker.dylib") else { return false }
            let library = URL(fileURLWithPath: String(path)).resolvingSymlinksInPath()
            guard runtimeCheckers.contains(library.path) else { return false }
            if let known = checkedLibraries[library] { return known }
            let requirement = "anchor apple and identifier \"com.apple.libMainThreadChecker\""
            let verified = (try? CommandRunner.run("/usr/bin/codesign",
                ["--verify", "-R=" + requirement, library.path], at: products)) != nil
            checkedLibraries[library] = verified
            return verified
        }
        func processRecords(_ target: [String: Any], name: String) -> Inventory? {
            var complete = false, reported = false
            func report(_ reason: String) { reported = true; diagnostic(name, reason) }
            defer { if !complete && !reported { diagnostic(name, "Unverified hostless process configuration, injection or image metadata") } }
            var directories: [URL] = [], frameworkDirectories: [URL] = []
            for key in ["TestingEnvironmentVariables", "EnvironmentVariables"] {
                guard let raw = target[key] else { continue }
                guard let environment = raw as? [String: String] else { return nil }
                for variable in environment.keys.sorted() where variable.hasPrefix("DYLD_") {
                    let value = environment[variable]!
                    switch variable {
                    case "DYLD_INSERT_LIBRARIES":
                        guard value.split(separator: ":").allSatisfy(platformInjection) else { return nil }
                    case "DYLD_FRAMEWORK_PATH", "DYLD_LIBRARY_PATH", "DYLD_FALLBACK_FRAMEWORK_PATH", "DYLD_FALLBACK_LIBRARY_PATH",
                         "DYLD_VERSIONED_FRAMEWORK_PATH", "DYLD_VERSIONED_LIBRARY_PATH":
                        for component in value.components(separatedBy: ":") {
                            if platformSearchDirectories.contains(component) { continue }
                            guard let directory = product(component) else {
                                report("Unverified loader search directory: " + component)
                                return nil
                            }
                            if variable.contains("VERSIONED") {
                                guard unshadowedDirectory(directory, productsPath: productsPath) else {
                                    report("Unsupported versioned loader search directory: " + component)
                                    return nil
                                }
                            }
                            if !directories.contains(directory) { directories.append(directory) }
                            if variable == "DYLD_FRAMEWORK_PATH", !frameworkDirectories.contains(directory) { frameworkDirectories.append(directory) }
                        }
                    default: return nil
                    }
                }
            }
            // Application startup can load plug-ins before discovery. The host's
            // static load commands cannot establish which registrations will run.
            guard target["IsAppHostedTestBundle"] as? Bool != true, target["UseDestinationArtifacts"] as? Bool != true,
                  let path = target["TestBundlePath"] as? String else { return nil }
            let uiRunner = target["IsUITestBundle"] as? Bool == true
            let bundle: URL
            if uiRunner {
                guard target["IsXCTRunnerHostedTestBundle"] as? Bool == true,
                      let hostPath = target["TestHostPath"] as? String, let host = product(hostPath),
                      path.hasPrefix("__TESTHOST__/PlugIns/"),
                      path.dropFirst("__TESTHOST__/PlugIns/".count).split(separator: "/", omittingEmptySubsequences: false).count == 1,
                      !path.hasSuffix("/.."), !path.hasSuffix("/."),
                      let resolved = product(hostPath + "/" + path.dropFirst("__TESTHOST__/".count)),
                      LinkedTestingSDKRunner.verified(host, testBundle: resolved, at: products) else {
                    report("Unverified SDK UI runner or bundle layout")
                    return nil
                }
                bundle = resolved
            } else {
                guard target["IsXCTRunnerHostedTestBundle"] as? Bool != true,
                      (target["TestHostPath"] as? String).map({ platformTestAgents.contains($0) }) != false,
                      let resolved = product(path) else { return nil }
                bundle = resolved
            }
            guard let image = executableWithoutPrincipalClass(in: bundle) else { return nil }
            var result = LinkedTestingImageClosure(productsPath: productsPath, searchDirectories: directories,
                frameworkDirectories: frameworkDirectories, plainCases: plainCases[name] ?? [], frameworkCopies: frameworkCopies, availabilityInputs: availabilityInputs, objectIndex: objectIndex, diagnostic: report).records(image)
            result?.sdkUIRunner = uiRunner
            complete = result != nil
            return result
        }
        var recordsByTarget: [String: Inventory] = [:], incomplete = Set<String>()
        for configuration in configurations {
            if let enabled = configuration["IsEnabled"] as? NSNumber,
               CFGetTypeID(enabled) == CFBooleanGetTypeID(), !enabled.boolValue { continue }
            guard let targets = configuration["TestTargets"] as? [[String: Any]], !targets.isEmpty else { return nil }
            for target in targets {
                guard let name = target["BlueprintName"] as? String, !name.isEmpty else { return nil }
                guard !incomplete.contains(name) else { continue }
                if let records = processRecords(target, name: name) {
                    if let previous = recordsByTarget[name], previous.sdkUIRunner != records.sdkUIRunner {
                        diagnostic(name, "Conflicting test process roles across configurations")
                        incomplete.insert(name)
                        recordsByTarget.removeValue(forKey: name)
                    } else {
                        recordsByTarget[name, default: records].formUnion(records)
                    }
                }
                else {
                    incomplete.insert(name)
                    recordsByTarget.removeValue(forKey: name)
                }
            }
        }
        return recordsByTarget
    }

    private static func installedMainThreadCheckers(at directory: URL) -> Set<String> {
        struct RuntimeList: Decodable {
            struct Runtime: Decodable {
                let isAvailable: Bool
                let runtimeRoot: String?
            }
            let runtimes: [Runtime]
        }
        guard let output = try? CommandRunner.run("xcrun", ["simctl", "list", "runtimes", "-j"], at: directory),
              let list = try? JSONDecoder().decode(RuntimeList.self, from: output.stdout) else { return [] }
        return Set(list.runtimes.compactMap { runtime in
            guard runtime.isAvailable, let root = runtime.runtimeRoot, root.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: root).resolvingSymlinksInPath()
                .appendingPathComponent("usr/lib/libMainThreadChecker.dylib").path
        })
    }

    private static func executableWithoutPrincipalClass(in bundle: URL) -> URL? {
        // Foundation may return /tmp for a bundle opened through /private/tmp.
        guard let image = Bundle(url: bundle)?.executableURL?.standardizedFileURL.resolvingSymlinksInPath() else { return nil }
        let directory = image.deletingLastPathComponent()
        let metadataDirectory: URL
        if directory.path == bundle.path {
            metadataDirectory = bundle
        } else if directory.path == bundle.appendingPathComponent("Contents/MacOS").path {
            metadataDirectory = bundle.appendingPathComponent("Contents")
        } else { return nil }
        // xctest instantiates the principal class before discovery. Check the raw
        // destination variants as well as the metadata visible on the capture host.
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: metadataDirectory.path),
              files.contains("Info.plist") else { return nil }
        for file in files where file == "Info.plist" || (file.hasPrefix("Info-") && file.hasSuffix(".plist")) {
            guard let data = try? Data(contentsOf: metadataDirectory.appendingPathComponent(file)),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  info["CFBundleExecutable"] as? String == image.lastPathComponent,
                  !info.keys.contains(where: { $0 == "NSExtension" || $0.hasPrefix("NSExtension-") || $0.hasPrefix("NSExtension~") ||
                      $0 == "NSPrincipalClass" || $0.hasPrefix("NSPrincipalClass-") || $0.hasPrefix("NSPrincipalClass~") })
            else { return nil }
        }
        return image
    }

    private static let platformTestAgents = Set(["MacOSX", "iPhoneSimulator", "AppleTVSimulator",
        "WatchSimulator", "XRSimulator"].map { "__PLATFORMS__/\($0).platform/Developer/Library/Xcode/Agents/xctest" })

    private static let platformSearchDirectories = Set(platformTestAgents.flatMap { host in
        let platform = String(host.dropLast("/Library/Xcode/Agents/xctest".count))
        return [platform + "/Library/Frameworks", platform + "/usr/lib"]
    })

    // dyld can replace a transitive system dependency as well as a direct load.
    // Only empty search paths and products that cannot be loaded by those names
    // establish that install names still designate platform libraries.
    private static func unshadowedDirectory(_ directory: URL, productsPath: String) -> Bool {
        do {
            // A dangling directory symlink can acquire an external target after
            // capture without changing the link stored in the retained manifest.
            var ancestor = directory
            while ancestor.path != productsPath {
                guard ancestor.path.hasPrefix(productsPath + "/") else { return false }
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: ancestor.path)) != nil { return false }
                ancestor.deleteLastPathComponent()
            }
            let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            return entries.allSatisfy {
                ["app", "xctest", "swiftmodule", "dSYM", "a", "xctestrun"].contains(($0 as NSString).pathExtension) ||
                    $0 == "PackageFrameworks"
            }
        } catch let error as NSError {
            return error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
        }
    }

    static let testingLibraries = Set(["Testing", "XCTest"].flatMap {
        ["@rpath/\($0).framework/\($0)", "@rpath/\($0).framework/Versions/A/\($0)"]
    } + ["@rpath/libXCTestSwiftSupport.dylib"])

    static func recordsInImage(_ image: URL, plainCases: [XCTestDiscoveryCase] = [], productsPath: String? = nil) -> Inventory? {
        LinkedTestingImageClosure(productsPath: productsPath, searchDirectories: [], plainCases: plainCases).records(image)
    }

    static func inspectImage(_ image: URL, layout: String, plainCases: [XCTestDiscoveryCase], diagnostic: (String) -> Void) -> Inventory? {
        let directory = image.deletingLastPathComponent()
        var completed = false
        var problem = "Unverified image metadata"
        defer { if !completed { diagnostic(image.path + ": " + problem) } }
        let linesOfLayout = layout.split(separator: "\n")
        let fields = linesOfLayout.map { $0.split(whereSeparator: \.isWhitespace) }
        // A bundle initializer or Objective-C +load method can load another
        // image before the platform agent begins Swift Testing discovery.
        var classCount: UInt64 = 0
        for (index, field) in fields.enumerated() {
            problem = "Unsupported startup section or load command: " + field.joined(separator: " ")
            if field == ["cmd", "LC_ROUTINES_64"] || field == ["sectname", "__objc_nlclslist"] ||
                field == ["sectname", "__objc_nlcatlist"] || field == ["sectname", "__interpose"] { return nil }
            // A category can replace a framework discovery hook on an existing class.
            if field.first == "sectname", field.last?.hasPrefix("__objc_catlist") == true { return nil }
            if field.first == "sectname", field.last?.hasPrefix("__objc_classlist") == true {
                guard field.last == "__objc_classlist" else { return nil }
                guard classCount == 0, index + 3 < fields.count, let size = hexField(fields[index + 3], name: "size"),
                      size % 8 == 0 else { return nil }
                classCount = size / 8
            }
            // Mach-O section types (low byte): module/thread initializers,
            // dyld interposition, or initializer offsets can alter discovery.
            if let flags = hexField(field, name: "flags"), [0x09, 0x0d, 0x15, 0x16].contains(flags & 0xff) { return nil }
        }
        var inventory = Inventory()
        if classCount > 0 {
            problem = "Unverified Objective-C discovery classes or hooks"
            guard let metadata = try? CommandRunner.run("xcrun", ["otool", "-ov", image.path], at: directory).text else { return nil }
            lazy var selectors = LinkedObjectiveCSelectors(image: image, layout: layout)
            let review = verifiedClasses(in: metadata, count: classCount, plainCases: plainCases,
                selectors: { selectors }, inventory: &inventory)
            guard review.valid else {
                problem += ": " + review.failures.prefix(32).joined(separator: "; ")
                if review.failures.count > 32 { problem += "; \(review.failures.count - 32) further class failures omitted" }
                return nil
            }
        }
        let sections = fields.indices.filter { fields[$0] == ["sectname", "__swift5_tests"] }
        if sections.isEmpty { completed = true; return inventory }
        problem = "Missing or malformed Swift Testing registration symbols"
        guard sections.count == 1, let index = sections.first, index + 3 < fields.count,
              fields[index + 1].count == 2, fields[index + 1][0] == "segname",
              let start = hexField(fields[index + 2], name: "addr"),
              let size = hexField(fields[index + 3], name: "size"), size % 32 == 0,
              let symbols = try? CommandRunner.run("xcrun", ["nm", "-n", "-s", String(fields[index + 1][1]),
                "__swift5_tests", image.path], at: directory).text else { return nil }
        for line in symbols.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 3, parts[2].hasPrefix("_$s"), let address = UInt64(parts[0], radix: 16),
                  address >= start, address - start == UInt64(inventory.records.count) * 32,
                  inventory.records.insert(String(parts[2].dropFirst())).inserted else { return nil }
        }
        // Each SDK record has two UInt32 fields and three pointer-sized fields.
        // Checking the section extent detects missing symbols even if nm succeeds.
        completed = UInt64(inventory.records.count) == size / 32
        return completed ? inventory : nil
    }

    // XCTest calls class hooks and constructs case instances while discovering suites.
    // Inspect every linked class, including archive members without project sources.
    private static func verifiedClasses(in metadata: String, count: UInt64, plainCases: [XCTestDiscoveryCase],
                                        selectors: () -> LinkedObjectiveCSelectors?, inventory: inout Inventory)
        -> (valid: Bool, failures: [String]) {
        let sections = metadata.components(separatedBy: "\nContents of ").filter {
            $0.prefix(while: { $0 != "\n" }).hasSuffix(",__objc_classlist) section")
        }
        guard sections.count == 1 else { return (false, ["Missing or ambiguous class-list metadata"]) }
        let lines = sections[0].split(separator: "\n").dropFirst()
        let classes = lines.split(whereSeparator: { $0.first?.isHexDigit == true })
        guard classes.count == count else { return (false, ["Class-list extent does not match its linked records"]) }
        let evidence = Dictionary(grouping: plainCases, by: \.qualifiedName)
        let symbols = lines.compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let symbol = fields.last,
                  (fields.first == "name" && symbol.hasPrefix("_Tt")) ||
                  (fields.first == "imp" && symbol.hasPrefix("_$s")) else { return nil }
            return String(symbol)
        }
        let names = SILOwnership.demangledNames(Set(symbols).sorted())
        var failures: [String] = []
        // Visit every record before aggregating. A short-circuiting allSatisfy
        // hid the next unsupported class until another expensive app capture.
        let accepted = classes.enumerated().map { offset, record -> Bool in
            let fields = record.map { $0.split(whereSeparator: \.isWhitespace) }
            let symbol = fields.first(where: { $0.first == "name" && $0.count == 3 })?.last.map(String.init)
            let identity = symbol.map { names[$0] ?? $0 } ?? "class record \(offset + 1)"
            var valid = false, reason = "Malformed class or metaclass metadata"
            defer { if !valid { failures.append(identity + ": " + reason) } }
            let sides = record.split(separator: "Meta Class")
            guard sides.count == 2 else { return false }
            let instance = sides[0].map { $0.split(whereSeparator: \.isWhitespace) }
            reason = "Missing or unresolved superclass identity"
            guard let parent = instance.first(where: { $0.first == "superclass" }),
                  parent.count == 3, parent[1] == "0x0" else { return false }
            let metaclass = sides[1].map { $0.split(whereSeparator: \.isWhitespace) }
            reason = "Unverified metaclass methods"
            if let methods = metaclass.firstIndex(where: { $0.first == "baseMethods" }) {
                // Relative method names may remain selector-reference addresses
                // in otool output. The linked implementation symbol still
                // identifies the hook without interpreting that address as text.
                let hooks = metaclass[methods...].filter { $0.first == "imp" && $0.count > 2 }.compactMap {
                    $0.last.map { names[String($0)] ?? String($0) }
                }
                if !hooks.isEmpty { reason += " (" + hooks.joined(separator: ", ") + ")" }
            }
            let noClassMethods = metaclass.filter({ $0.first == "baseMethods" }) == [["baseMethods", "0x0"]]
            if !noClassMethods {
                guard parent[2] == "_OBJC_CLASS_$_NSURLProtocol",
                      selectors()?.urlProtocolMethods(metaclass, identity: identity, names: names) == true else { return false }
            }
            switch parent[2] {
            case "_OBJC_CLASS_$_NSObject", "_OBJC_CLASS_$__TtCs12_SwiftObject":
                valid = true
                return true
            case "_OBJC_CLASS_$_NSUserDefaults", "_OBJC_CLASS_$_NSFileManager", "_OBJC_CLASS_$_NSExtensionContext":
                // Hostless Foundation discovery does not instantiate these
                // subclasses by enumerating their instance methods. These
                // implementations run only after an actual construction or
                // receiver call, whose ordinary compiler/effect edges remain.
                // This is a linked registration contract, not a storage or
                // purity contract. Class methods (+initialize, standard, etc.)
                // have already been refused above; categories, +load and image
                // constructors are refused before reviewing any class record.
                // Test bundles with extension/principal-class entry points are
                // excluded by executableWithoutPrincipalClass as well.
                valid = true
                return true
            case "_OBJC_CLASS_$_UIView", "_OBJC_CLASS_$_UIButton", "_OBJC_CLASS_$_AVPlayer":
                // A hostless test agent does not construct UIKit views or
                // AVFoundation players by registering their non-XCTest classes.
                // These are Swift
                // subclasses with no class methods, categories or +load hooks;
                // the checks above still reject every such startup hook.
                // Constructors and instance methods keep their ordinary edges
                // and dynamic/effect uncertainty. App-hosted startup remains
                // unsupported, including nib/storyboard-driven construction.
                valid = true
                return true
            case "_OBJC_CLASS_$_NSURLProtocol":
                // Foundation invokes canInit/canonicalRequest for a request,
                // not by enumerating test classes. Their linked selectors and
                // implementations were checked above. This closes registration
                // only: global registration, live session callbacks, startup
                // networking and their dependencies still need effect evidence.
                valid = true
                return true
            case "_OBJC_CLASS_$_XCTestCase":
                // Even a synthesized init can run arbitrary stored-property initializers.
                // Only accept a linked Swift case whose source proves default construction.
                reason = "Missing verified XCTest construction or assertion evidence"
                let header = instance.prefix { $0.first != "baseMethods" }
                guard let name = header.first(where: { $0.first == "name" }), name.count == 3,
                      instance.contains(["ivars", "0x0"]) else { return false }
                guard header.contains(where: { $0.first == "data" && $0.suffix(2) == ["Swift", "class"] }),
                      let identity = names[String(name[2])], let candidates = evidence[identity], candidates.count == 1, let source = candidates.first,
                      let methods = instance.firstIndex(where: { $0.first == "baseMethods" }),
                      let end = instance[methods...].firstIndex(where: { $0.first == "baseProtocols" }),
                      let assertions = source.linkedAssertions(in: instance[methods..<end], names: names) else { return false }
                inventory.cases.insert(source)
                inventory.assertions.formUnion(assertions)
                valid = true
                return true
            default:
                reason = "Unsupported superclass " + parent[2]
                return false
            }
        }
        return (accepted.allSatisfy { $0 }, failures)
    }

    private static func hexField(_ fields: [Substring], name: Substring) -> UInt64? {
        guard fields.count == 2, fields[0] == name, fields[1].hasPrefix("0x") else { return nil }
        return UInt64(fields[1].dropFirst(2), radix: 16)
    }
}
