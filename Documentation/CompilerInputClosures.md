# Availability runtime and Clang input closures

Issues #145–147 concern three inputs that ordinary Xcode builds introduce.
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

Clang can serialize a transitive PCM import as a relative basename even when the
PCM itself lives in another build directory. Inspection now runs in a temporary
directory containing links only to the exact PCM paths in that compiler job's
authenticated import map. Each dependency must match both module name and path;
Clang still validates its serialized dependency signature. Duplicate names or
basenames, missing dependencies, symlink escapes, mismatched maps, unverified
headers and nonempty overlays fail the audit. Cached inspection is bound to all
PCM bytes in the invocation. No neighboring directory or module cache is searched.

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

[Recorded validation](CompilerInputClosuresValidation.json) includes matched
Xcode availability controls and a pinned macro capture with tracked and generated
package maps. Fresh and saved selection agree, retained products verify, and the
package mutation controls reject changed inputs and membership.

Real compiler unit tests cover single and mixed PCM directories, stale dependency
signatures, duplicate identities, tracked and generated package maps, missing
build-time seals, changed headers, added umbrella members, substituted maps and
remapping. Real linked-image tests compare lower and higher availability guards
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
  --destination "platform=iOS Simulator,id=$UDID" --work "$WORK/package-clang"
```

The availability script pins the registration source in each control before the
two commits and changes only a UI assertion message. It requires the lower and
higher availability guards to select identical test IDs, while a real lookup
retains fallback. The package script uses a pinned macro and SwiftSyntax plus a
C shim with a generated umbrella map. It requires both package closures to pass,
then checks saved replay after header, membership and generated-map mutations.
Each script writes `results.json` in its work directory. These controls establish
fixture behavior; they do not claim selection savings for a consumer application.
