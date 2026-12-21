// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Additional argv tokens, never shell text. The analyzer owns the action,
/// capture locations, compiler wrapper and exact test inventory.
package enum XcodebuildArguments {
    static let reserved: Set<String> = [
        "build", "build-for-testing", "test", "test-without-building", "clean", "archive", "analyze", "install", "installsrc", "installhdrs", "docbuild",
        "-project", "-workspace", "-scheme", "-target", "-alltargets", "-configuration", "-destination", "-derivedDataPath", "-testPlan", "-xctestrun",
        "-resultBundlePath", "-resultStreamPath", "-only-testing", "-skip-testing", "-only-test-configuration", "-skip-test-configuration",
        "-enumerate-tests", "-test-enumeration-style", "-test-enumeration-format", "-test-enumeration-output-path",
        "-showBuildSettings", "-showdestinations", "-showTestPlans", "-list", "-help", "-usage", "-version", "-showsdks", "-find-executable", "-find-library",
        "-resolvePackageDependencies", "-exportArchive", "-exportNotarizedApp", "-create-xcframework", "-downloadAllPlatforms", "-downloadPlatform", "-importPlatform",
        "-toolchain", "-sdk", "-onlyUsePackageVersionsFromResolvedFile", "--"
    ]
    static let reservedSettings: Set<String> = [
        "OTHER_SWIFT_FLAGS", "MTL_COMPILER_FLAGS", "LD_GENERATE_MAP_FILE", "SWIFT_EXEC", "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
        "DEVELOPER_DIR", "TOOLCHAINS", "SDKROOT", "SYMROOT", "OBJROOT", "BUILD_DIR", "BUILD_ROOT", "CONFIGURATION_BUILD_DIR", "CONFIGURATION_TEMP_DIR"
    ]

    package static func validate(_ arguments: [String]) throws {
        for argument in arguments {
            let option = String(argument.prefix { $0 != "=" && $0 != ":" })
            let setting = String(argument.prefix { $0 != "=" && $0 != "[" }).trimmingCharacters(in: .whitespaces)
            guard !argument.isEmpty, !argument.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }),
                  !argument.hasPrefix("@"), !reserved.contains(option), !reservedSettings.contains(setting) else {
                throw ImpactError("Invalid or analyzer-owned xcodebuild argument: " + argument)
            }
        }
    }

    static func identity(_ arguments: [String]) throws -> String {
        try validate(arguments)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: try encoder.encode(arguments), as: UTF8.self)
    }
}
