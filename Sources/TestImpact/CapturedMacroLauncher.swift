// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// A bootstrap is not an alternative plugin. Seal both its exact closed source
/// and executable, and the original executable still authenticated by the macro
/// package contract. The compiler sandbox remains responsible for execution.
struct CapturedMacroLauncher: Decodable {
    private static func canonical(_ path: String) throws -> String {
        guard let resolved = realpath(path, nil) else { throw ImpactError("Missing macro launcher input: " + path) }
        defer { free(resolved) }
        return String(cString: resolved)
    }
    var version: Int
    var binary: String
    var binarySHA256: String
    var launcher: String
    var launcherSHA256: String
    var source: String
    var sourceSHA256: String
    var textEncoding: String
    var activityMode: String? = nil
    var logBootstrap: String? = nil

    static func source(binary: String, encoding: String, activity: String? = nil, logBootstrap: String? = nil) -> String {
        let literal = "\"" + binary.utf8.map { String(format: "\\x%02x", $0) }.joined() + "\""
        return (logBootstrap == "swift" ? "#include <os/log.h>\n" : "") +
            "#include <stdlib.h>\n#include <unistd.h>\nint main(int argc, char **argv) {\n" +
            "  if (setenv(\"__CF_USER_TEXT_ENCODING\", \"" + encoding + "\", 1)) return 126;\n" +
            (activity == "disable" ? "  if (setenv(\"OS_ACTIVITY_MODE\", \"disable\", 1)) return 126;\n" : "") +
            (logBootstrap == "swift" ? "  (void)os_log_create(\"com.apple.swift\", \"SectionScan\");\n" : "") +
            "  argv[0] = " + literal + ";\n  execv(argv[0], argv);\n  return 127;\n}\n"
    }

    func verifiedFiles(receipt: URL, session: URL, encoding: String?, activity: String? = nil, logBootstrap: String? = nil, products: URL,
                       productManifest: [String: String]) throws -> [String: String] {
        let root = try Self.canonical(session.path) + "/wrapper/macro-launchers"
        let folder = receipt.deletingLastPathComponent()
        let productRoot = try Self.canonical(products.path)
        guard ((version == 1 && activity == nil && logBootstrap == nil) ||
               (version == 2 && activity == "disable" && logBootstrap == nil) ||
               (version == 3 && activity == "disable" && logBootstrap == "swift")),
              logBootstrap == self.logBootstrap,
              activity == activityMode, encoding == textEncoding,
              textEncoding.range(of: #"^0x[0-9a-fA-F]+:0x[0-9a-fA-F]+:0x[0-9a-fA-F]+$"#, options: .regularExpression) != nil else {
            throw ImpactError("Mismatched captured macro launcher version, encoding or activity policy")
        }
        guard receipt.path == (try Self.canonical(receipt.path)),
              receipt.lastPathComponent == "receipt.json", folder.deletingLastPathComponent().path == root,
              source == folder.appendingPathComponent("launcher.c").path,
              launcher == folder.appendingPathComponent("launcher").path else {
            throw ImpactError("Unbounded captured macro launcher receipt or source paths")
        }
        guard binary.hasPrefix(productRoot + "/") else {
            throw ImpactError("Captured macro launcher plugin is outside sealed products: " + binary + " (" + productRoot + ")")
        }
        guard productManifest[String(binary.dropFirst(productRoot.count + 1))] == binarySHA256 else {
            throw ImpactError("Captured macro launcher plugin bytes differ from sealed products: " + binary)
        }
        let files = [binary: binarySHA256, launcher: launcherSHA256, source: sourceSHA256]
        for (path, digest) in files {
            let url = URL(fileURLWithPath: path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  url.path == (try Self.canonical(url.path)), try ArtifactFiles.digest(url) == digest else {
                throw ImpactError("Changed captured macro launcher input: " + path)
            }
        }
        guard try String(contentsOfFile: source, encoding: .utf8) == Self.source(binary: binary, encoding: textEncoding, activity: activityMode, logBootstrap: logBootstrap) else {
            throw ImpactError("Captured macro launcher source does not match the closed encoding bootstrap")
        }
        return files
    }
}
