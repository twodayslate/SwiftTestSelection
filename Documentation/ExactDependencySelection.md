# Exact dependency selection

For compiler-bound per-test fixture dispatch, see
[verified launch inputs](LaunchEnvironmentSelection.md). This removes supported
unreachable indirect feature edges without waiving unrelated runtime evidence.

## Sealed loader inputs and compiler compatibility

The December 25 consumer runner audit at tool `750e8a1` completed all twenty
independent controls. Fifteen passed; the five code controls still overselected,
with no missing IDs in that finite corpus. Its public runtime audit identified
two concrete native-loader gaps: ConcurrencyExtras uses `dlopen(nil, 0)`, and
the UI bundle explicitly links the selected SDK's XCUIAutomation framework.

The process-handle proof now accepts a literal zero binding flag as Darwin's
default lazy mode. It still authenticates a nil image operand, every object
relocation, final caller and branch entry, sealed inputs and symbol bindings.
It does not authorize a named image, arbitrary flags, function-address escapes
or effects performed through the resulting pointer. Direct and combined-object
native zero-flag controls reproduce the earlier rejection.

The loader also recognizes the exact selected platform's sealed XCUIAutomation
link input. An rpath load must resolve to the installed, Apple-signed framework
with matching platform and install name. Product search-directory shadowing,
missing seals and mixed project loader calls remain rejected. The native matrix
checks both link drivers and back-deployment. These changes require native
inventory 20 and Testing-record cache 62; module-fragment 92 is unchanged.

The branch interpreter supports the legacy `unchecked_take_enum_data_addr`
spelling only for Optional's single payload case. This follows
[Swift's nondestructive-projection contract](https://github.com/swiftlang/swift/blob/main/docs/SIL/Instructions.md#unchecked_inplace_enum_data_addr).
Unknown inputs, another enum nominal and a shadowed String comparison retain
both branches. The older SDK's absent CustomTestReflectable protocol is not
replaced with a project lookalike; its native control remains enabled on the SDK
that supplies the protocol. CI runs the compiler compatibility controls before
the full suite and retains their SIL on failure so a toolchain difference is
reviewable without another complete run.

The preceding `518e281` candidate passed all 997 test functions in 1,456.757
seconds. That full-suite result is distinct from validation of these newer
loader and compatibility changes. None of these finite controls demonstrates
whole-app exactness or CI savings. The current native matrix passes seven test
functions and 42 cases in 74.397 seconds, including the sealed zero-flag and
XCUIAutomation controls and the conservative negative cases. All twelve
Python/CLI checks pass against an immutable matching executable. The consumer
must capture a fresh matching
head, rerun its unchanged exact sets, verify retained products and execute the
selected native cases before adoption.

## SDK loader and selector-registration precision

The same consumer audit also exposed a separate launch-input refusal for the
captured native package-resource accessor. Launch review now shares the exact
producer/settings/byte/template proof already used by reference review. It
preserves the resource-override reads and bundle dependencies and grants no
general runtime exemption. A fresh resource-bearing Xcode fixture checks this
boundary independently of the consumer's still-required exact-set gates; see
[the generated input contract](LaunchEnvironmentSelection.md).

The captured SDK `SwiftMacros` library has a separate loader-identity proof.
It requires the selected Xcode compiler and SDK, the exact supported platform's
`libSwiftMacros.dylib#swift-plugin-server#SwiftMacros` binding, and both sealed
binary hashes in every captured job for the module. Missing, duplicate, shadowed,
changed or mismatched inputs retain unknown-plugin fallback. This only permits
independent authentication of SDK Testing macro origins: `TaskLocal`,
`DebugDescription` and all other Swift macro names remain unmodeled and retain
their full-input comparison. It grants no macro effect exemption.

Swift Testing class methods named `test…` also emit the SDK's
`__xcTestCompatibleSelector(String)` metadata conversion. The selected SDK's
inlinable implementation only constructs an Objective-C selector; it does not
construct the suite or invoke the method. That exact ABI joins the existing SDK
metadata operations. Native macOS and iOS Simulator controls cover structs,
classes and inherited classes, and retain fallback for eager custom traits.
The four class controls fail before this addition and pass afterward. The
combined six-function native/macro/registration matrix passes in 7.479 seconds;
this does not establish real-app exactness or execution savings. Graph caches
are invalidated, and consumer adoption requires a fresh matching capture.

## Passive AVFoundation registration

A linked Swift subclass of the SDK's AVPlayer can register without constructing
a player. Native registration inspection now accepts that passive class shape,
subject to the same superclass, metaclass, category, image-initializer and loader
checks as the supported UIKit classes. The native reproduction previously
reported an unsupported AVPlayer superclass.

The control executes independent and constructing Swift Testing entries in
separate processes. Registration does not create the construction marker; the
constructing entry creates it and observes both counter increments. Through the
complete source-binding pipeline, the constructing entry reaches the actual
initializer and its folded stored-counter instruction location. The independent
entry does not. Both constructor bodies retain their effect uncertainty.
Class hooks and a project superclass using the AVPlayer Objective-C name are
rejected. The combined Foundation/UIKit/player/diagnostic matrix passes four
test functions and fifteen cases in 4.098 seconds.

This closes native class registration only. It does not authorize application
startup, app-hosted test isolation, shared storage or live callbacks. Fresh
AVPlayer controls introduced native inventory 19 and Testing-record cache 61;
the subsequent loader changes above require 20 and 62 respectively. The
module-fragment format remains 92.

## Compiler-generated conformance receiver names

Native `#Preview` expansion can emit a conformance whose nominal receiver is
itself a compiler-generated `$s…` identifier. Those are literal type identities
in SIL, not mangled aliases for `Swift.Bool` or `Swift.String`. The witness-table
parser retains that exact receiver, protocol, defining module and witness body
for definitions, external tables and associated/base conformances. It grants
no purity, startup or callback exemption to the preview or its witnesses.

Previously the unrecognized header made the module's argument-conformance
inventory incomplete. The complete captured graph then conservatively rejected
even ordinary Bool and String test argument providers. Five such preview
headers occur in the consumer's completed capture. The native reproduction
fails before the parser correction; afterward scalar providers remain supported
while a retroactive effectful String encoder retains its consumer. Malformed,
unsupported and trailing header syntax still invalidates inventory. Incomplete
argument diagnostics now name the affected captured modules. Consumer impact
must be checked with a fresh matching graph; this package proof alone does not
establish exact app selections.

Unknown witness headers cannot use an angle bracket anywhere in the line as a
generic-receiver exemption. Only a complete generic binder (including nested
binders), protocol/module suffix and syntactically generic nominal receiver can
be excluded from the native scalar/nongeneric-enum conformance inventory. An
unsupported attribute, protocol, trailer or binder on a monomorphic receiver
retains the incomplete-inventory diagnostic. Definitions reject trailing syntax
too. The new negative controls fail before this correction; native generic
receivers and both archive formats retain their independent argument proof.
This is fail-closed parser validation, not a runtime effect exemption. It requires
new module-fragment 92 and Testing-record cache 60 captures for adoption.
The combined native/parser/argument/cache regression matrix passes ten test
functions and 69 cases in 38.163 seconds. A separate header-only compatibility
check accepts all 660 distinct generic headers from the consumer attempt,
including nested binders. That attempt did not complete; the header check is
not an accepted app graph or an exact-set result.

The consumer's requirement is the exact set of tests with genuine dependencies
on a change. A dependent test remains required even when that particular edit
does not make its assertions fail. Compare raw impact selection separately from
Base/Regression execution policy, which can deliberately execute extra coverage.

A complete dependency specification can be the source of truth for dependencies
that the compiler cannot see. Its declarations still need independent review.
Schema validity, complete suite ownership, or agreement with one test run does
not establish that no dependency is missing or unnecessarily broad.

## Exact-set acceptance check

Repository-backed `mapping-review` accepts `--expectations FILE`. It compares
the proposed policy's raw primary result and every independent selection scope
against independently reviewed, exact execution IDs. It reports `falsePositives`
and `falseNegatives` separately. Both lists must be empty. Fallback diagnostics,
full-run reasons, invalid mappings, missing scope reports and changed input
identities prevent a passing accuracy check, including when the IDs happen to
match. An explicitly empty expected set is supported.

Mapping audits preserve their strict `valid` result and every raw
`graphDiagnostics` warning. Their separate `configurationValid` field checks
mapping, inventory, bound-root, source and compiler-extraction integrity. Known
per-test Swift Testing runtime warnings are evaluated by the actual comparison
and every independent scope. A warning unrelated to an empty or documentation
comparison does not by itself fail that comparison; any applicable fallback or
warning still fails its exact-set check. Unknown lifecycle warnings, incomplete
entries, extraction failures and invalid configuration cannot use this separation.
Legacy audits without the new field retain the strict `valid` requirement.
The focused mapping/boundary matrix passed 31 test functions, including malformed
inventories, missing roots, unknown lifecycle diagnostics, legacy audits and
primary/scope warning counterexamples. This is gate validation, not consumer
exactness or a performance measurement.

Expectations are a test oracle, never selection input. They cannot remove a
candidate, clear an uncertainty, supply missing runtime evidence or authorize
execution. Existing mapping checks and retained-product verification remain
necessary. Do not generate the expected IDs by copying the selector's output.

```sh
swift-test-impact mapping-review --graph retained/head-graph.json \
  --repository /path/to/consumer --base "$comparison_base" \
  --mappings proposed.json --selection-scopes scopes.json \
  --expectations independently-reviewed.json --output accuracy.json
```

A valid check writes the normal review plus `selectionAccuracy`. Exit status 0
means the check passed for this comparison; status 2 means disagreement or
unresolved evidence. Invalid expectation input fails normally. Output may not
overwrite the expectations, mappings, graph or retained inputs.

The required JSON fields are:

```json
{
  "version": 1,
  "baseRevision": "<resolved Git object ID>",
  "headRevision": "<resolved Git object ID>",
  "buildArtifactID": "<captured build identity>",
  "graphDigest": "<SHA-256 of the graph file bytes>",
  "mappingsDigest": "<SHA-256 of the proposed mapping file bytes>",
  "changedFiles": ["UnitTests/ProductionTests.swift"],
  "tests": ["UnitTests/Other/two()"],
  "scopes": [
    {
      "scope": {"name": "support", "paths": [], "excludedTestEntries": []},
      "tests": []
    }
  ],
  "rationale": "Independent review of the changed entry and its consumers."
}
```

Use lowercase hexadecimal object IDs and digests. All test IDs must match the
captured inventory exactly, including parameter labels and parentheses. Declare
every requested scope, even an empty one, with its paths and exclusions. The
digests bind the reviewed inputs; they do not generate or approve their rationale.
A new capture or mapping edit requires a new review of the matching inputs.

## Remaining mapping work for ChainOfCustody

The current consumer's version-3 feature mappings are not yet a complete exact
dependency specification. Their file and suite boundaries can be broader than
individual methods. A parent feature's compiled path can also select its tests
when an explicit leaf feature matches. Additional ownership entries alone cannot
establish that either set is exact.

Its actual `IsolatedCloudPersistence` trait uses a custom scope provider, a
UUID directory, TaskLocal storage, a preferences factory, file-backed writers and
deferred cleanup. The compiler now verifies its case-only identity scope provider.
Optional TaskLocal initialization also retains a nested nominal owner such as
`CloudUploadOutbox.StorageScope` and authenticates that complete type against the
compiler's mangled declaration. Separate whole-body contracts cover address-only
and loadable `Optional.none` initialization. A leaf-name match, changed constructor,
mutable key, additional effect or missing type authentication cannot reuse that
proof. Six native controls cover nested structs, actors and enums with loadable
and opaque payloads, plus archive round trips and rejection mutations. This proves
nil initialization only; it does not construct, isolate or grant an effect contract
to a live payload or its later callback.
The separate
reviewed-storage contract still covers a narrower storage implementation. UI session cleanup also includes asynchronous predicates and
application launches. Their dependencies must be modeled explicitly without
asserting that process termination erases persistent data. Linked startup and
package loader effects need their own input and callback contracts.

Borrowed continuation analysis now supports native noescape conversions between
otherwise identical Sendable and non-Sendable async throwing callbacks. Swift
Testing emits this conversion when a trait implementation omits Sendable, as
SnapshotTesting does. Compiler types and every alias use must retain the same
borrowed signature and one invocation on every normal/error path. Escape,
storage, copying, actor/result/error changes and repeated invocation are refused.
The native non-Sendable trait control and all 23 callback scenarios pass; both
archive formats retain rejection of incomplete evidence. This adds continuation
ownership support only. It does not close SnapshotTesting's configuration,
counter, value-destruction or shared-state effect contracts.

Continuation-flow versions 3 and 4 recognize compiler `unreachable` successors emitted
by a throwing generic `#require(functionCall())` helper. These successors cannot
return normally; every returning path must still invoke once, and an always-
throwing/trapping scope without a verified invocation remains unsupported.
Aborting paths grant no ordinary effect exemption. Native controls cover required
setup with deferred shared writes, propagated/swallowed errors and repeated or
skipped execution; shared writes retain their independent fallback.

Version 4 also follows a single borrowed callback through the compiler's stack-
allocated TaskLocal adapter. The capture, dependence marker, noescape conversion,
SDK operation slot and all returning/error paths must match. The captured SDK
wrapper, implementation and key bodies are independently authenticated; absent,
shadowed or changed evidence refuses the proof. Nested scopes retain the same
one-invocation and error-propagation obligations. Filesystem setup and custom
payloads may have this ownership proof while their effect contracts remain open.
Escaping tasks, skipped/repeated calls and swallowed early failures stay refused.

The native runtime proof separately authenticates executor-only `MainActor`
singleton lifetimes. The exact SDK getter and metatype must acquire one owned
value in the entry block. Every reachable normal/error exit must release it
exactly once; uses are limited to executor hops and those releases. Aliases,
captures, stores, other calls using the actor, loops and incomplete cleanup are
refused. The ordinary instruction, callback-flow, dependency and shared-state
checks still inspect the remaining body. Raw compiler dependencies and the
`mayDestroyValue` flag remain unchanged. Missing or unknown evidence versions,
shadowed SDK getters and old cache fragments cannot reuse this proof.

The expanded native callback matrix passes 27 scenarios, including a pure
MainActor callback and shared-write, opaque-call and reference-lifetime
counterexamples. Combined scalar/UUID and captured-ABI controls pass four test
functions / 46 cases. Both archive formats retain malformed cleanup and stale
evidence rejection. This supplies SDK actor ownership, not application cleanup,
fixture isolation, hosted startup or whole-app exactness.

Linked Swift Testing SDK overlay frameworks are authenticated against the
selected SDK's installed platform image. The load name, native platform command,
Apple signature and stable file digest must agree. The platform framework
inventory follows `xcrun`'s selected SDK, including `DEVELOPER_DIR`, rather than
mixing it with the global `xcode-select` setting. Product framework overrides,
bare-library overrides, rpath shadowing, unknown overlay names and mismatched
platforms remain refused. This classifies those specific SDK loads; it does not
authorize app-hosted or UI-runner startup, other linked images or trait effects.

The iOS Simulator UI registration agent has a separate native contract. The
selected SDK's Apple-signed `XCTRunner` must match every retained architecture.
Only the signature size and its enclosing, checked `__LINKEDIT` file/VM sizes
are normalized. All code, other load commands, constants, symbols and record
sections must agree. Bundle metadata must match the SDK template except Xcode's
three bundle identity substitutions. The retained bundle signature, ordinary
product layout and single declared test plug-in must verify; symlinked inputs,
additional plug-ins and conflicting process roles remain refused.

This evidence is versioned and preserved in both graph formats. Registration
review uses the authenticated agent's compiler import closure, while publishing
the application-under-test closure separately. Existing eager-factory, package
loader, trait, continuation, state and lifetime checks remain mandatory. No
application execution edge is removed, and neither application startup effects
nor test-case isolation follow from the SDK agent contract. Old or missing
agent evidence retains the UI startup fallback. This supports native registration
classification, not whole-app exactness or a performance claim.

A complete runtime specification needs exact code owners, transitive callees,
test consumers, fixture/resource and source-file readers, shared-state readers
and writers, resets, lifecycle stages, callback escape and lifetime boundaries,
loaded processes and package/SDK inputs. These contracts must bind both source
revisions and captured compiler/runtime evidence. Contradictory observed edges
must be reported rather than removed. Missing declarations must prevent claiming
exact selection. A shared lifecycle change with genuine paths to every UI entry
correctly requires every one of those entries.

Linked class failures now identify each unsupported class and its superclass or
metaclass implementation hooks, rather than stopping at a generic first failure.
The diagnostic includes at most 32 class failures with an explicit omitted count.
All existing acceptance checks remain in place: reporting a Foundation subclass
does not authorize its registration, construction, callbacks or state effects.
Keep a fresh `runtime-audit` with the consumer capture before deleting its sealed
inputs so the actual remaining contracts can be reviewed from that evidence.

Linked inventory version 11 recognizes direct UserDefaults, FileManager and
NSExtensionContext subclasses with no metaclass methods as passive during hostless
discovery. Foundation does not enumerate and construct these subclasses as test
cases. Extension/principal-class hosts, image constructors,
categories, `+load`, class hooks and unsupported parents still refuse the
inventory. Ordinary initializer, override, callback and state-effect edges remain;
this is no storage-isolation exemption. A native fixture inspects an MH_BUNDLE
and executes the same object through the Testing entry point: an independent
test leaves an effectful initializer untouched, its actual consumer constructs
it, and adding a metaclass hook or extension entry point rejects the linked proof.
Six native family/hook cases and two aggregated diagnostic cases exercise the
contract. Old graphs require recapture.

Linked inventory version 18 also recognizes passive Swift subclasses of UIKit's
`UIView` and `UIButton` in hostless discovery. Metaclass hooks, categories, image
constructors and application hosts retain their independent refusals. Four native
family/hook cases preserve constructor call edges and effectful-initializer
uncertainty; registration alone does not construct or isolate a view.

The capture helper seals linker `-sectcreate` inputs, including Xcode's generated
XML and DER entitlements. Native inventory accepts only the two known entitlement
sections with unique, hashed, regular-file inputs and bounded data envelopes.
Their linker-map entries are metadata rather than object code. Unknown sections,
duplicate declarations, missing seals, changed bytes and renamed Mach-O/archive
inputs retain fallback. This closes input provenance; it does not validate
entitlement grants or authorize application startup effects. Native driver
controls cover Clang, Swift and the Swift back-deployment forwarding form, with
separate data-format and capture-helper counterexamples.

The acceptance corpus must include isolated test-body and helper edits, shared
lifecycle edits, cross-feature production changes, fixture/resource changes,
source readers, stale bases, mixed documentation changes, empty comparisons and
incomplete or stale contracts. Independently review expected test sets, then
compare actual selections and fault-injected missing/extra dependencies. A green
finite corpus establishes those cases, not a universal correctness guarantee.

Scope, discovery and runtime-helper reviews can compose with captured Markdown
exclusions. The policy must be identical at both revisions, the capture must
identify each document as outside build inputs, and no target may own it as a
source. Uncaptured documents, changed policies, compiled Markdown, resources,
other source edits and stale exports still reject the single-body review. This
composition does not remove explicit file-reader dependencies or prove any
additional runtime callback. In particular, accepting the surrounding Git
comparison does not make the consumer's stateful scope implementation supported.

This change supplies the exact-set gate. It does not yet add the missing consumer
runtime contracts or declare the consumer's map complete. No timing or universal
accuracy claim follows from a passing gate.

The December 22 consumer control used a fresh 3,195-entry app capture. A direct
synthetic comparison changed only one native test's assertion-message literal;
the independently reviewed expectation was that one edited method. Primary and
independent test-body results each selected 2,919 entries: 2,918 extra, none
missing. An empty scope selected none. The gate rejected the comparison with
status 2. Both policies covered every native UI method with no selector errors;
unproven discovery and scope callbacks still prevented an exact result. This is
a failing app accuracy control, not historical timing evidence.

That capture also exposed a separate linked-input limitation: the availability
runtime proof treated a sealed, loader-resolved dynamic package framework as an
unsupported static input. The image closure now supplies only its exact resolved
dynamic children, recursively inspects them and rechecks their sealed bytes.
Native controls reject missing seals, substituted images, mismatched install
names, project dynamic loaders and interposed runtime symbols. This addresses
that input shape; it does not establish the app's complete startup or callback
contracts. Fresh consumer capture remains required before a pin update.

A direct diagnostic recheck of that retained Core bundle with the dynamic-input
fix got past the package framework and stopped at `S_INIT_FUNC_OFFSETS`. Its sole
offset resolves in the original link map to
`__GLOBAL__sub_I_InstrProfilingRuntime.cpp` from LLVM's profiling runtime. The
capture enabled `-profile-generate` / `-fprofile-instr-generate`. This is a real
unmodeled startup effect, not grounds to allow arbitrary initializer sections.
Selection builds can explicitly use `-enableCodeCoverage NO` when collecting
coverage is not their purpose. Coverage-enabled builds must retain this fallback
until their initializer effects have a separate supported proof. Hosted/UI
startup and the consumer's stateful scopes remain independent open boundaries.
This diagnostic recheck neither updates the saved graph nor replaces a fresh
capture with the updated tool.


## Direct input readers in head-only comparisons

A source-file reader is not necessarily a compiler caller of the source it reads.
For example, ChainOfCustody's terminology test recursively reads `.swift` and
`.plist` files in its app and Messages source folders. A Core callee change outside
those folders does not change that reader's input. Comment bytes inside those
folders do. Treating every file as a transitive compiler boundary or using only
semantic `sourceChanged` conditions would misrepresent this dependency.

Version-2 conditions now accept `fileChanged` with a repository-relative glob.
Declare the exact reader ID with independent additive input rules:

```json
{"name":"source-reader","tests":["Core/SourceAudit/read()"],
 "when":{"any":[{"fileChanged":"App/**.swift"},
                 {"fileChanged":"App/**.plist"}]}}
```

Retained head-only repository comparisons bind the captured build and export to
both immutable Git trees, then compare regular blob identities within each query's
scope. Additions, deletions and moves are direct input changes. A complete inventory
can prove an empty glob unchanged. Non-regular paths, export transformations,
missing capture evidence and unsupported modes remain unresolved and retain the
declared non-UI reader as well as conservative UI candidates. This rule supplies
positive input ownership, never a runtime isolation exemption or production
boundary. Existing source/resource fallbacks are preserved.

The separate `sourceChanged` operator remains semantic. It now supports bounded
head-only Swift comparisons; `symbolChanged` still requires historical compiler
evidence. None of these predicates establish a complete consumer runtime contract.
Keep raw dependency selection distinct from any repository execution policy that
intentionally defers comment-only checks or other coverage.


## Resource-omitting independent scopes

Raw `fileChanged` conditions compare scoped Git blobs and membership, using the
captured export receipt and matching build/revision identities. They do not
require historical Swift caller proofs. An independent scope intentionally
omitting a resource or build-input change cannot reuse historical compiler
bindings, but that restriction does not prevent its own raw Git comparison.
The compiler/runtime boundary checks retain their stricter requirements.

A fresh consumer audit found this distinction was missing: an empty independent
scope in a PNG-only comparison selected 296 entries (all 295 UI entries plus the
raw source reader), with `Missing captured Git file-input comparison` conditions.
The new Git-backed control reproduces that failure before the fix. It requires
zero entries and negative file conditions in the empty scope, a positive resource
condition only in the resource scope, and rejection of missing/stale evidence.
The primary resource query retains its separate conservative build-input
fallback; this fix grants no resource-runtime or application-startup exemption.

A separate version-3 [`testFileInputs` contract](TestFileInputs.md) now supports
complete, reviewed case-only reference ownership. It can narrow existing regular
reference edits after verifying unchanged code, exact compiled consumers and
build-input exclusion across the complete comparison. This is an additional
dependency declaration, not a stronger interpretation of an additive condition.
Unregistered references, changed readers and incomplete build evidence keep their
fallbacks. Native producer tests exercise two shared readers, an independent
case, real Git membership changes and independent scopes. Consumer adoption still
requires a fresh captured graph and independently reviewed exact-set controls.

The latest clean consumer capture at app `61e8f5c`, tool `52e5dd4`, contains
3,210 test entries and 647 clean source snapshots. One head build consumed
build-time SIL in 51 modules, with no base compilation or compiler replay.
The nine constructed controls contain five primary over-selections: an isolated
UI diagnostic selects 2,934 entries instead of one; a fixture literal selects
3,210 instead of two; shared native cleanup selects 3,210 instead of 295; a PNG
edit selects 3,210 instead of one. The mixed UI/Markdown control matches the UI
result. Four primary sets are exact, but all full gates reject the globally
incomplete runtime evidence. No missing IDs in this finite corpus establishes
neither a complete mapping nor a whole-app no-false-negative guarantee.

The native provider controls independently verify provider identity on both
Swift 6.3 and 6.4 compiler families. Only the latter currently satisfies the
separate complete storage contract's caller-isolated TaskLocal ABI. Older
callbacks must keep fallback even when their provider is proved. Unsupported
SDK shapes cannot be accepted merely to make a fixture or CI check green.

## Borrowed scope setup failures

Borrowed scope-flow version 2 distinguishes setup failure from a skipped normal
return. A normal return still requires exactly one invocation; a setup error
may precede it. Forwarded early failures must escape every enclosing scope:
catching one and returning normally remains unsupported, including through
nested wrappers. A scope that only fails without invoking the body is also
unsupported. This is continuation ownership only. Storage, lifetime, callback
effects and native startup retain their independent checks. Missing version-2
error bounds or propagation inventories are rejected; legacy version-1 proofs
retain their stronger error-path guarantee. Fresh captures use module fragment
86 and Testing-record cache 54.

## Stored initializers and SDK assertion helpers

An explicitly typed instance stored property now keeps its name, type, modifiers
and enclosing declaration in the comparison key while comparing its initializer
as executable code. Inferred types, wrappers, static/lazy storage, accessors,
opaque annotations and unreviewed macros retain the declaration fallback.
This is not an effect-isolation contract: historical initialization effects and
ordinary runtime uncertainty still require their existing evidence.

AI source-context preparation retains these executable property units too.
Implicit and explicit getters and typed stored initializers keep their committed
source and call-site hints when they are related callers. Classifying a getter
body separately must not silently remove that caller from the evidence prompt;
these syntax hints do not become authenticated compiler edges.

The optional AI supplement also includes changed executable property bodies
when constructing production/test pairs. Implicit and explicit getter edits
must not silently skip inference after source classification changes. Controls
exercise both getter forms and typed stored initializers, preserve baseline
selection and retained-build binding, and skip comment-only edits for each form.

Swift can fold a field initializer into a constructor without leaving a call to
the standalone initializer function. Captures therefore retain exact SIL
instruction lines separately from min/max declaration regions. Initializer
selection uses those exact locations, including folded constructor instructions.
Missing or partial module evidence requires recapture. Compact and JSON graph
archives preserve the metadata; older captures cannot supply it retroactively.
Native controls distinguish two constructor consumers from an unrelated entry
and reject a wide region whose actual instructions do not touch the initializer.

An unchanged, declared hostless runtime boundary may also compose with a
supported typed instance initializer edit outside its closed modules. The
boundary previously accepted only function bodies and unnecessarily rejected
that initializer despite its unchanged declaration identity. Both revisions
must retain the complete declaration inventory and supported executable bodies;
the closed modules, imports, hosts, compiler inputs and source identities retain
their existing checks. The native boundary control exercises both edit kinds
and rejects changed policies, closed-module bodies, macros, missing inputs and
cross-boundary edges. This does not clear discovery or scope uncertainty, accept
inferred/static/wrapped storage, or waive historical shared effects.

Surviving helper bodies may also use compiler-authenticated Swift Testing
`#expect` and `#require` expression macros. The same source comparison must leave
the other declarations unchanged. Missing inventories, shadowed macros, foreign
plugins and mixed declaration changes retain fallback. This removes a macro-body
classification limitation; it does not prove the helper's runtime effects or
clear discovery/scoping diagnostics. Throwing, exit-test and trailing-closure
overloads remain outside this helper contract.

Nested registration comparisons exposed a stack-guard crash when a library
client invokes synchronous selection from a small cooperative worker stack.
The comparison now runs on a dedicated bounded analysis stack in that case;
the main-thread CLI path stays synchronous. This changes neither test execution
nor dependency policy. The existing compiled discovery controls reproduce the
affected call path, with their assertions unchanged.

The ChainOfCustody acceptance corpus now includes the private hosted player
counter initializer with its two independently reviewed method IDs. The app
declares the counter's `Mutex<Int>` type explicitly so the initializer edit does
not change an inferred field type. Its expected set is unchanged from the earlier
external control. These package controls do not establish a passing app corpus:
fresh consumer capture and all existing exact-set gates remain required.

## SDK source locations and deferred callback construction

The authenticated `TestingMacros.SourceLocationMacro` reports source file,
line and column. An earlier edit in the same file can move its UTF-8 offset
without changing any of those inputs. A separate snapshot inventory now compares
its physical and presumed coordinates, retaining file identity. Only a sealed,
unshadowed SDK declaration may use that inventory. Other macros retain their
full syntax, lexical-context and byte-offset inputs. Missing coordinates or
origin, foreign plugins, unsupported invocations and changed coordinates retain
fallback. The declaration inventory version is 4 and source parser version is
86; a fresh consumer capture is required to adopt this proof.

Actor-isolated parameterized tests can lower to a `convert_function` around a
reabstraction closure capturing the actual test-body closure. Factory discovery
now follows that pure closure-construction chain to classify the body reference
as deferred. It stops at calls, loads, unsupported conversions, escaping values
and additional eager uses. An initializer computed as an eager trait operand
still reaches every discovery consumer. Release/effect uncertainty and the linked
process audit remain separate gates.

A native three-method control reproduced the incorrect dependency path from an
unrelated test through discovery into the parameterized test's private field
initializer. Its expected compiler consumers remain the two constructing methods.
Both actor and non-actor variants now retain those consumers, while independent
eager-trait variants require all three. Archive replay preserves both results.
These phase checks must not be presented as eliminating unrelated runtime
fallbacks or making the consumer's complete accuracy gate pass.


SDK `Swift.MainActor` declaration issues can compose with an unchanged closed
module proof only when the fresh primary-file compiler index resolves every bare
attribute to the SDK actor and the captured macro-origin inventory excludes a
namesake. Other attributes and qualified/unknown actors retain fallback. SDK
Testing registration may hop to the authenticated SDK singleton; its exact
getter, metatype, executor hop and release are checked, and project definitions
of that getter are rejected. This does not waive custom actor or case effects.

## Literal string argument arrays

Deferred argument providers can now return native `Array<Swift.String>` as well
as the previously authenticated numeric and Boolean arrays. The compiler
demangler must identify Swift's element type. Every provider instruction,
reference, state access, dispatch and lifetime remains checked; an SDK return
type alone does not authorize an effectful provider. Only the existing closed
SDK metadata/literal constructors are permitted. Shadow types, shared arrays,
interpolation and effectful helper calls retain fallback. Native user enums and
custom collections require their own witness/effect evidence and are not
authorized by this addition. The later enum contract below is separate.

The native callback matrix now passes 34 cases, including ASCII, Unicode and
empty strings and four new negative providers. Both archive formats preserve
exact selection for an unrelated method and an edited argument literal. Missing
provider evidence, extra edges, shared state, destruction, dynamic dispatch and
a project replacement of Swift's literal constructor are rejected. Four
compiled/captured functions covering 53 cases pass in 17.768 seconds. These are
bounded tool controls, not consumer exactness or timing savings. The module and
analysis cache fingerprints require regenerated evidence.

## Native enum argument arrays and metadata callbacks

Argument proofs now require a complete, captured conformance inventory and an
authenticated element type for every provider. This includes each provider in
a Cartesian-product test. Version-1 argument proofs cannot authorize precision;
the module and analysis cache fingerprints require fresh capture.

The compiler's payload-free, nongeneric enum declarations may supply native
Array elements. Nested enums, separate declaration files, literal arrays and
`CaseIterable.allCases` are supported. The all-cases getter must have the exact
compiler-demangled owner and array return type, and its complete body must pass
the same instruction, reference, state, dispatch and lifetime checks as the
provider. Associated values, raw values, generic owners, unsupported attributes,
unknown conformances and unparsed witness inventories retain uncertainty.

Only the closed `CaseIterable`, `Equatable`, `Hashable` and `Sendable` enum
conformances are admitted. Formatting, reflection, encoding and identity can
invoke user code while Testing describes or identifies arguments, so those
conformances require separate effect evidence. A direct selected-SDK test also
checks that metadata construction does not call an enum's unrelated `Hashable`
or `Equatable` witness; no fictitious dependency edge is added for either.

The conformance inventory closes a missed-dependency counterexample in the
earlier scalar/string proof: a project can give `Swift.String` or `Swift.Bool` a
retroactive `CustomTestArgumentEncodable` implementation. Editing that witness
previously selected no tests even though Testing dynamically invokes it for the
parameterized consumer. Both native counterexamples now retain that consumer.
Unsupported project scalar conformances retain conservative uncertainty; this is
not a claim that arbitrary encoders have exact, case-local effects. The separate
consumer-defined protocol contract below distinguishes unrelated conformances.

Native controls exercise independent method edits, enum edits, custom metadata
callbacks, mixed enum/Boolean providers and both archive formats. Missing type
maps, incomplete inventories, unknown versions, mismatched getters and altered
effects cannot reuse the proof. These bounded package controls do not establish
whole-app exactness; the consumer's independently reviewed gates and fresh
captured products remain required.

The focused native/parser matrix passes 11 functions / 73 cases in 54.990
seconds. A separate enum/scalar/UUID/captured-actor run passes seven functions /
48 cases in 40.662 seconds, including the selected-SDK equality/hash check.
These overlapping runs are correctness controls, not CI speed benchmarks.

## Consumer-defined argument protocols and computed getters

A blanket rejection of project scalar conformances over-selected string argument
tests in the presence of SnapshotTesting's `String: AnySnapshotStringConvertible`.
Testing cannot call a protocol owned solely by the consumer merely because its
argument adopts it. Precision now requires the native compiler's complete
conformance inventory, the local get-only protocol declaration, exact witness
slots, full demangled protocol/conformance ownership and captured witness nodes.
The bounded declaration has only `String` getter requirements, with no inherited
protocols, associated types, setters, methods or attributes. An SDK protocol with
the same name cannot substitute for this evidence. Protocols and conformances
may live in an imported, retained helper framework; their origin remains qualified.

This contract does not require or claim that the getter is pure. Its ordinary
dependency edges, state effects and explicit readers remain. Native controls use
an effectful getter and independently require exactly its explicit reader for a
getter-body edit, and exactly the edited method for an unrelated test-body edit.
These expectations survive both archive formats and a colliding protocol in a
second module. Encoders, reflection, inherited or ambiguous protocol requirements
remain conservative. The audit reports authentication failures per provider,
including providers after an earlier failure in a Cartesian-product test.

The source comparison also separates an explicitly typed get-only property's
executable body from its written name, type, modifiers, accessor signature and
enclosing declaration. Those header changes remain structural. Setters, wrappers,
opaque or inferred types, macro invocations and unreviewed enclosing attributes
retain the complete declaration boundary. This classification grants no purity
or historical-effects waiver: both current and removed shared-state effects must
retain their observers.

Argument proof versions 1 and 2 cannot authorize this contract. Version 3 requires
one authenticated scalar or enum element record for every provider, with no
overlap, missing entries or contradictory authentication failure. Source parser
version 87, module fragment version 85 and Testing-record cache version 53 require
regenerated evidence. Fresh consumer capture, independent exact-set controls and
retained test execution remain necessary before claiming application accuracy.

## Current-process handles in linked package objects

`dlopen(nil, RTLD_LAZY)` and `dlopen(nil, RTLD_NOW)` obtain a process handle
without adding an image. The linked-image inventory can authenticate this narrow
case using the sealed driver, invocation, object lists, complete input bytes,
native object relocations, link-map ownership and final arm64 instructions.
Every loader relocation must be a direct call. Nil and supported flag operands
must immediately precede each call in both the object and final image; a branch
from any inspected function into those operands or the call rejects the proof.
Final imports must bind to libSystem, and product definitions cannot interpose
the protected lookup symbols. Swift address-taking thunks, variable or named
loads, indirect transfers and unaccounted references retain conservative fallback.
An Xcode-style relocatable package object uses the same complete native proof.
Availability and Swift back-deployment lookup proofs compose independently.

This closes only image enumeration. It does not declare `dlsym`'s result or an
eventual invocation pure, supply missing compiler dependencies, or exempt eager
callbacks, application startup, traits, shared state or persistence. Linked
inventory version 17 requires recapture; prior saved process inventories cannot
authorize the new case. Native positive and negative controls establish only the
bounded loader shapes, not exact dependency selection for an entire app.

Each process audit also exposes `linkedFailure` from the native inventory. This
preserves the failing product, injection or loader diagnostic when an earlier
process-role or startup check supplies the summary failure. Native UI, hosted
and hostless roles retain this evidence through both graph archive formats.
