// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax

/// Exact known native scaffolding, authenticated separately from its effects.
/// A complete case-reference contract can exclude raw reference readers. An
/// unchanged closed hostless runtime contract can preserve source identity.
/// Bundle/environment effects remain subject to those independent contracts;
/// this syntax check alone grants no runtime isolation for production edits.
enum GeneratedReferenceInputs {
    static func validate(_ boundary: GeneratedSourceBoundary, artifact: XcodeBuildArtifact) throws {
        if boundary.generatorInputs?["generator"]?.hasPrefix("xcode-actool-symbols-v1\n") == true {
            try GeneratedLaunchInputs.validate(boundary, artifact: artifact)
            return
        }
        try validatePackageAccessor(boundary, artifact: artifact)
    }

    /// The accessor's exact producer and bytes establish a read-only bundle
    /// lookup shape, not purity or isolation. Launch-input and reference-input
    /// reviews share this proof without discarding any compiler dependencies.
    static func validatePackageAccessor(_ boundary: GeneratedSourceBoundary, artifact: XcodeBuildArtifact) throws {
        let text = try GeneratedLaunchInputs.verifiedText(boundary, artifact: artifact) { $0 == "xcode-auxiliary-file-v1" }
        guard boundary.logicalPath.hasSuffix("/DerivedSources/resource_bundle_accessor.swift"),
              let inputs = boundary.generatorInputs,
              let type = inputs["type"],
              ["org.swift.product-type.library.static", "org.swift.product-type.library.dynamic"].contains(type),
              let data = inputs["settings"]?.data(using: .utf8),
              let configs = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], !configs.isEmpty else {
            throw ImpactError("Unrecognized generated reference scaffolding: " + boundary.logicalPath)
        }
        var names = Set<String>()
        for config in configs {
            guard let settings = config["buildSettings"] as? [String: Any],
                  settings["GENERATE_RESOURCE_ACCESSORS"] as? String == "YES",
                  let name = settings["PACKAGE_RESOURCE_BUNDLE_NAME"] as? String, !name.isEmpty,
                  name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else {
                throw ImpactError("Unverified package resource accessor settings")
            }
            names.insert(name)
        }
        guard names.count == 1, let name = names.first, supports(text, bundleName: name) else {
            throw ImpactError("Generated package accessor contains unmodeled declarations")
        }
    }

    static func supports(_ text: String, bundleName: String) -> Bool {
        let tree = Parser.parse(source: text)
        return !tree.hasError && GeneratedLaunchInputs.same(Syntax(tree), Syntax(Parser.parse(source: resourceBundleSource(bundleName: bundleName))))
    }

    // Native Xcode 27 package accessor. Match syntax, not comments or spacing.
    // Keep its environment overrides and bundle lookup intact; none establishes
    // general callback, startup or process-environment isolation.
    static func resourceBundleSource(bundleName: String) -> String {
        """
        import class Foundation.Bundle
        import class Foundation.ProcessInfo
        import struct Foundation.URL

        private class BundleFinder {}

        extension Foundation.Bundle {
            /// Returns the resource bundle associated with the current Swift module.
            static nonisolated let module: Bundle = {
                let bundleName = "\(bundleName)"

                let overrides: [URL]
                #if DEBUG
                // The 'PACKAGE_RESOURCE_BUNDLE_PATH' name is preferred since the expected value is a path. The
                // check for 'PACKAGE_RESOURCE_BUNDLE_URL' will be removed when all clients have switched over.
                // This removal is tracked by rdar://107766372.
                if let override = ProcessInfo.processInfo.environment["PACKAGE_RESOURCE_BUNDLE_PATH"]
                               ?? ProcessInfo.processInfo.environment["PACKAGE_RESOURCE_BUNDLE_URL"] {
                    overrides = [URL(fileURLWithPath: override)]
                } else {
                    overrides = []
                }
                #else
                overrides = []
                #endif

                let candidates = overrides + [
                    // Bundle should be present here when the package is linked into an App.
                    Bundle.main.resourceURL,

                    // Bundle should be present here when the package is linked into a framework.
                    Bundle(for: BundleFinder.self).resourceURL,

                    // For command-line tools.
                    Bundle.main.bundleURL,
                ]

                for candidate in candidates {
                    let bundlePath = candidate?.appendingPathComponent(bundleName + ".bundle")
                    if let bundle = bundlePath.flatMap(Bundle.init(url:)) {
                        return bundle
                    }
                }
                fatalError("unable to find bundle named \(bundleName)")
            }()
        }
        """
    }
}
