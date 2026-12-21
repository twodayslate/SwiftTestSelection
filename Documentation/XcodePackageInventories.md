# Xcode package resource and discovery inventories

[Availability runtime and pinned package Clang inputs (#145–147)](CompilerInputClosures.md)
describes the additional sealed linker and module-map proofs.

Fixes #142 and #143. An iOS build can also compile and link macOS macro tools.
A hostless test process can load package frameworks and their transitive dependencies.
Neither the exported test target settings nor the test bundle's own registration
section describes all of these inputs.

Resource collection authenticates an additional host SDK against the command's
Xcode compiler, macOS target and installed SDK. It trusts that SDK and the
platform's developer libraries for that command only. An unrelated SDK, traversal
outside a trusted root, a missing or changed dependency record, or an indirect
input remains unsupported. The four added switches have exact driver forms:
`-emit-executable`, `-suppress-warnings` and `-no-stdlib-rpath` for Swift;
`-fobjc-arc` for Clang. Executable mode and ARC also require sealed linker
dependency records because a driver can introduce runtime inputs implicitly. A forwarded or joined
spelling of these switches does not gain support.

The hostless image inventory resolves package frameworks from the retained loader
search environment and Mach-O rpaths. Each reachable image undergoes registration,
Objective-C discovery and eager startup checks. SDK framework names, including
subframeworks, stub reexports and case variants, cannot be replaced through retained search paths.
Framework overrides use framework search paths; a library search path cannot
substitute a framework directory. Conflicting overrides, unsupported loads,
external or symlinked products, initializer/interposition sections, categories and dynamic
loading imports retain fallback. Ordinary `.o`, resource bundles and app
extensions in the products directory do not themselves load into the test agent.
App-hosted and UI processes retain their existing startup fallback.
Each framework in a loader search directory must belong to the audited image
closure or an authenticated copy; an unaccounted framework may replace a private
platform load and retains fallback.

XCBuild normally copies package frameworks into the test bundle before signing
them. An authenticated copy command explains an otherwise duplicate framework
location when the environment resolves to the original package product. An
unrelated copy does not receive this exemption. Copy provenance uses framework
roots for both flat binaries and `Versions/A` binaries. Repeated test-plan configurations
are checked independently; an unresolved configuration keeps the target open.

Reports preserve the first rejected resource task and input or option. The
runtime audit preserves the rejected directory, image, startup section or missing
registration. These details survive compact graph and report replay. The graph
cache identity and linked-process inventory version changed, so an older proof
cannot silently acquire the new behavior.

## Reproduce

Use Xcode 27.3, an installed iPhone Simulator and an empty work directory:

```sh
swift build
python3 Scripts/xcode_package_inventory_test.py \
  --tool .build/debug/swift-test-impact \
  --destination "platform=iOS Simulator,id=$UDID" \
  --work "$WORK/package-inventory" --output "$WORK/package-inventory.json"
```

The script creates two local dynamic packages and a Git-pinned macro package
with SwiftSyntax 600.0.1. It captures one retained head, checks resource coverage
and hostless discovery, compares ordinary selection with saved-graph selection,
verifies the products, rejects a changed framework and executes the selected
Swift Testing function. It requires the expected single selected ID, derives the
execution filter from that selection and checks the xcresult count. Empty or
unexpected selections fail before any tool execution.

Validated on Xcode 27.3 (27C47), iOS Simulator 26.2: the fixture has complete
resource coverage and a verified process containing UnitTests, Middle, Leaf and
MacroSupport. Fresh and saved selection agree, product verification succeeds,
changing a framework fails verification, and xcresult reports exactly one passed
test and no failures. `--validate-existing --work PATH` repeats these checks on
the unchanged retained capture without another build.

`hostlessDiscoveryFollowsTransitiveRetainedFrameworks` additionally links a test
registration in a transitive framework. It checks extra registrations, absent and
malformed images, incorrect install names, external symlinks, ambiguous overrides,
SDK shadowing, unsupported injection, versioned search paths, constructors, interposition and
`dlopen`. `iOSResourceInventoryAuthenticatesMacOSMacroSDKAndDriverOptions` checks
host authentication, exact option forms, unknown SDKs and dependency tampering.

`retainedXcodeInventoryReplay` is an optional read-only diagnostic for an existing
consumer capture. Set `IMPACT_INVENTORY_REPLAY` to a JSON file containing `retained`
and `output` paths. It uses the unchanged build log, manifest, dependency files
and products and validates the build metadata again. It does not replace a
normal capture or grant a saved graph new selection evidence.
