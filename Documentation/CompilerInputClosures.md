# Availability runtime and Clang input closures

Issues #145–147 and #149–150 concern compiler and linker inputs that ordinary
Xcode builds introduce.
Each exemption requires retained compiler or linker evidence. Missing evidence
keeps the existing conservative selection.

An availability guard can link compiler-rt's `os_version_check.c.o`, which imports
`dlsym`. The capture helper now requests a link map and seals the final image,
invocation, selected objects, archives and auxiliary inputs. For supported arm64
images, the analyzer checks the exact Xcode runtime archive member, every static
input's symbol inventory, final pointer binding and actual final call addresses.
Every lookup caller must belong to the runtime's availability initializer.
The runtime's imported symbols and potential lookup names must also have no
definitions in static product inputs or other reachable product images.
Application or package lookups, mixed callers, interposition, unsupported linker
transformations and changed or missing inputs retain dynamic-loading fallback.
The audit includes the rejected object or caller when available. This does not
relax hosted application startup checks.

Xcode may list a dynamically linked SwiftPM framework in the same link map
as static objects. A sealed entry can be handled by the loader audit only if
its path matches a direct framework load resolved for that image. A matching
basename, a transitive dependency or another copy is insufficient. The child
must pass its own image, startup, loader and export checks. A coverage
initializer or unverified package lookup can still keep discovery open.

Xcode can spell XCTestCore through
`XCTest.framework/../../PrivateFrameworks//XCTestCore.framework/XCTestCore`.
The capture accepts this exact layout only under the link invocation's selected
platform and Xcode toolchain. It checks every component before removing `..`,
seals the canonical binary bytes and records the original-to-canonical resolution.
Replay checks the removed XCTest.framework component, canonical target and bytes
again. Other traversal paths, redirected components and platform lookalikes retain
fallback. A failed link-input capture now retains its reason with the image;
the runtime audit includes that reason when rejecting a lookup exception.

Clang can serialize a transitive PCM import as a relative basename even when the
PCM itself lives in another build directory. Inspection now runs in a temporary
directory containing links only to the exact PCM paths in that compiler job's
authenticated import map. Each dependency must match both module name and path;
Clang still validates its serialized dependency signature. Duplicate names or
basenames, missing dependencies, symlink escapes, mismatched maps, unverified
headers and nonempty overlays fail the audit. Cached inspection is bound to all
PCM bytes in the invocation. No neighboring directory or module cache is searched.

With builtin Xcode compilation caching, `-module-file-info` can omit the module
map and part of the input inventory. The analyzer instead authenticates the PCM
bytes against the sealed CAS import map's action result, reads the producer
command from that exact key, and checks its module, map and dependency keys.
While collecting compiler inputs, repeated imports of the same PCM reuse a
successfully read include-tree identity within that inventory. Every import
still checks the file bytes against the authenticated result. A fresh inventory
reads the producer again, as does retained CAS verification.
The `verify-build` command checks the retained graph seal and authenticates
the CAS at the product handoff. It consumes the saved selection, so it skips
the separate CAS walk used to reconstruct runtime imports for selection.
Graph loads for selection and runtime audits still reconstruct those imports.
Standalone input paths in the cached command preserve spaces and quote characters.
Words such as `overlay` and `remap` remain valid in paths, include/map operands,
module names and literal macro definitions. VFS overlay, remapping, cross-import
and CAS-plugin options retain fallback in direct, forwarded and joined forms.
The producer's include tree supplies the full header and dependency inventory;
every file blob is hash-validated and must match the retained filesystem bytes. Selected SDK/platform
and toolchain module-map and API-notes bytes are snapshotted before and after
the actual build and must match at analysis time. Builds with multiple SDKs scope
each invocation's system seals and API notes to its selected platform and shared
toolchain. The capture also selects the macOS host SDK from the compiler's Xcode
installation before and after the build: iOS scheme settings omit the host SDK
used by macro and plugin dependencies. Package maps keep their separate pinned
checkout and generated-map requirements. Include-tree roots and compiler input digests are
retained for saved-graph verification. Loading or selecting a saved graph rechecks
these filesystem bytes and rejects missing, changed or redirected inputs. Removing
PCM outputs from intermediate directories does not prevent replay: their bytes are
authenticated through the retained CAS results. They remain part of the capture-time
byte seal, while headers, module maps and API notes retain live filesystem checks. Missing
or stale CAS evidence, unsupported
schemas and ambiguous identities retain fallback. Diagnostics distinguish missing
module-map identity or bytes from incomplete input coverage.

Explicit package module maps qualify only for unchanged source-control pins from
`Package.resolved`. The helper checks every checkout file against its Git blob,
seals the complete inventory before and after the build, and rejects added files,
symlinks and submodules. Malformed or unreadable resolution files cannot abort
the optional capture snapshot, and partially parsed files contribute no pins.
The analyzer authenticates each map and included header,
its PCM closure and compiler search roots. Supported maps have explicit `header`
entries or a package `umbrella`, with optional `export *`. Generated maps also
require a unique retained XCBuild auxiliary-file/copy producer and matching PIF
`MODULEMAP_FILE_CONTENTS`. This covers SwiftSyntax 600.0.1's tracked
`_SwiftSyntaxCShims` map and SwiftPM's generated umbrella maps. Remapping,
external module directives and unsupported transitive header reads retain fallback.
Token pasting, computed pragmas and header aliases also remain unsupported.
Forwarded compiler macro definitions must be simple object-like integer or empty
definitions, including ordinary `DEBUG` and `SWIFT_PACKAGE` flags. Xcode's
`_LIBCPP_HARDENING_MODE` aliases to SDK constants are also supported. Other
replacement expressions and function-like macros retain fallback, even in
headers without literal probes. Saved graphs from earlier audits must be
rechecked before their Clang input proof can be used.
UIKitNavigationShim's [literal header probes](https://github.com/pointfreeco/swift-navigation/blob/2.11.2/Sources/UIKitNavigationShim/include/shim.h) for `TargetConditionals.h` and `UIKit/UIKit.h`
require the selected SDK header in the authenticated PCM closure, with no
system search override. Missing headers and computed or unrelated probes remain
unaccounted.
Arbitrary project Objective-C changes do not qualify.

Saved graphs retain the input digests, package membership and specific Clang
failure. `runtime-audit --graph FILE` exposes `clangInputs.verified`, `failure`
and `packageCheckouts`. Replaying a graph checks package bytes and membership
again. Older graphs cannot acquire package or availability proof without the
required original evidence; capture a fresh build to obtain it.

## Verification

[Cache and platform validation](CompilerInputCacheValidation.json) records all eight
cache-setting/fixture combinations for #149 and #150, including the same six IDs
in every positive control and eight IDs for real lookup fallback. The artifacts
cover fresh selection, saved review, runtime audit and retained product verification;
they do not execute the selected test bodies.

The cleanup follow-up captures the cached XCTContext case again, removes
`Build/Intermediates.noindex` and retains the builtin CAS. Saved selection stays
at 6/10, and Clang/runtime audits and retained products verify before and after cleanup.

The cached host-macro follow-up captures the pinned macro and SwiftSyntax fixture
with 21/21 cached Swift drivers. Xcode's settings list only the iOS SDK; the seal
also contains 508 macOS platform maps and API notes. Fresh and saved selection
agree, Clang inputs and retained products verify, and resource coverage is complete.
Changed headers, added umbrella members and substituted generated maps are rejected.

[Earlier validation](CompilerInputClosuresValidation.json) includes matched
Xcode availability controls and a pinned macro capture with tracked and generated
package maps. Fresh and saved selection agree, retained products verify, and the
package mutation controls reject changed inputs and membership.

Real compiler unit tests cover single and mixed PCM directories, stale dependency
signatures, duplicate identities, tracked and generated package maps, missing
build-time seals, changed headers, added umbrella members, substituted maps and
remapping. Cached-command paths include spaces, quote characters and option-related
words; native pinned-package cases cover `plain`, `overlay`, `remap` and
`-vfsoverlay` directories. Parser controls reject 51 unsupported option/forwarding
combinations. Multi-SDK captures check per-invocation seals and reject changed
selected SDK bytes.
Saved JSON and compact graphs remain usable after cached PCM intermediates are
removed, while missing CAS data and changed live header inputs are rejected.
Real linked-image tests compare lower and higher availability guards
and reject application lookups and substituted inputs. Python tests check the
capture helper's package and linker seals.

The following scripts exercise fresh captures, saved selection, runtime audit
and retained product verification using Xcode and an installed iPhone Simulator:

```sh
swift build
python3 Scripts/xcode_compiler_inputs_test.py \
  --tool .build/debug/swift-test-impact \
  --destination "platform=iOS Simulator,id=$UDID" --work "$WORK/availability"
python3 Scripts/xcode_package_clang_inputs_test.py \
  --tool .build/debug/swift-test-impact \
  --destination "platform=iOS Simulator,id=$UDID" --work "$WORK/package-clang" \
  --cache-setting YES
```

The availability script runs both compilation-cache settings by default
(`--cache-setting NO` or `YES` restricts a run), including the XCTContext type
reference and a real-lookup negative control. It accepts additional
`--xcodebuild-arg` values and disables coverage in every capture and verification.
The availability script pins the registration source in each control before the
two commits and changes only a UI assertion message. It requires the lower and
higher availability guards and the XCTContext variant to select the same six
test IDs on fresh and saved graphs, while a real lookup
retains fallback. The package script uses a pinned macro and SwiftSyntax plus a
C shim with a generated umbrella map. It requires both package closures to pass,
then checks saved replay after header, membership and generated-map mutations.
`--cache-setting YES` covers cached host macro and iOS target jobs together;
`NO` retains the uncached control. Both require host SDK maps in the build seal.
Each script writes `results.json` in its work directory. These controls establish
fixture behavior; they do not claim selection savings for a consumer application.
