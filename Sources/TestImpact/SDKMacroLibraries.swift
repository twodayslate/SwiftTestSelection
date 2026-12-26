// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Authenticate the SDK loader's identity, not the effects of its macros.
/// Swift's macro names remain in CompilerMacroDeclarations.unmodeledNames.
enum SDKMacroLibraries {
    static func authenticated(arguments: [String], compiler: String?, files: [String: String]) -> Set<String> {
        guard let compiler, compiler.hasPrefix("/") else { return [] }
        let executable = URL(fileURLWithPath: compiler).resolvingSymlinksInPath()
        let usr = executable.deletingLastPathComponent().deletingLastPathComponent()
        let toolchain = usr.deletingLastPathComponent()
        let toolchains = toolchain.deletingLastPathComponent()
        let developer = toolchains.deletingLastPathComponent()
        guard ["swiftc", "swift-frontend"].contains(executable.lastPathComponent),
              executable.deletingLastPathComponent().lastPathComponent == "bin", usr.lastPathComponent == "usr",
              toolchain.pathExtension == "xctoolchain", toolchains.lastPathComponent == "Toolchains",
              developer.lastPathComponent == "Developer" else { return [] }
        let args = arguments.filter { $0 != "-Xfrontend" }
        func operands(_ flag: String) -> [String] {
            args.indices.compactMap { i in
                if args[i].hasPrefix(flag + "=") { return String(args[i].dropFirst(flag.count + 1)) }
                return args[i] == flag && i + 1 < args.count ? args[i + 1] : nil
            }
        }
        let sdks = operands("-sdk")
        guard sdks.count == 1, let sdkPath = sdks.first, sdkPath.hasPrefix("/") else { return [] }
        let sdk = URL(fileURLWithPath: sdkPath).resolvingSymlinksInPath()
        let sdkDirectory = sdk.deletingLastPathComponent()
        let platformDeveloper = sdkDirectory.deletingLastPathComponent()
        let platform = platformDeveloper.deletingLastPathComponent()
        guard sdk.pathExtension == "sdk", sdkDirectory.lastPathComponent == "SDKs",
              platformDeveloper.lastPathComponent == "Developer",
              platform.deletingLastPathComponent() == developer.appendingPathComponent("Platforms") else { return [] }
        let hostPlatform: String
        switch platform.lastPathComponent {
        case "MacOSX.platform": hostPlatform = "MacOSX.platform"
        case "iPhoneOS.platform", "iPhoneSimulator.platform": hostPlatform = "iPhoneOS.platform"
        default: return []
        }
        let host = developer.appendingPathComponent("Platforms/" + hostPlatform + "/Developer/usr")
        let library = host.appendingPathComponent("lib/swift/host/plugins/libSwiftMacros.dylib")
        let server = host.appendingPathComponent("bin/swift-plugin-server")
        let bindings = operands("-load-resolved-plugin").filter { $0.split(separator: "#", omittingEmptySubsequences: false).last == "SwiftMacros" }
        guard bindings == [library.path + "#" + server.path + "#SwiftMacros"],
              !operands("-load-plugin-executable").contains(where: { $0.hasSuffix("#SwiftMacros") }) else { return [] }
        for file in [library, server] {
            guard file.resolvingSymlinksInPath() == file,
                  let expected = files[file.path], (try? ArtifactFiles.digest(file)) == expected,
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return [] }
        }
        return [library.path]
    }
}
