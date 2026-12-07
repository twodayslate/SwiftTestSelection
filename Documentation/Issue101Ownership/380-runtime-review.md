# #380 runtime effect review

This review covers the original #380 app and test sources, using the identical
CI overlays at `f97f9544d9bc798ac353d17ad204673794135e81` and
`4d05d6f281b34d7b692ca9db6a57efe783ca82d4`. It proposes only the eight calendar
snapshot exclusions in `380-grouped.json`. It does not authorize a broader
calendar exclusion, a #383 exclusion, or a hostless Core boundary.

Runner files that import SnapshotTesting have an unresolved `@MainActor`
inventory because that package is outside the built-in import set. The captured
package's declarations and exports introduce no `MainActor` type, alias, macro or
re-export that changes this attribute. Its exact resolved dependency is identical
at both compared revisions. The actor review covers this namespace ambiguity;
it supplies no evidence for another attribute or a project destructor.

The version 4 review also authenticates imported witness bindings and the
compiled bindings inside the exact pinned dependency bodies. The previous
diagnostic named the portrait-restoring lifecycle, whose direct SDK enum witness
is `Equatable."=="@witness:XCUIApplication.State`. Inspecting that complete node
shows that the guard actually checks its generic `XCTAssertEqual<XCTWaiter.Result>`
call. The type already has a closed equality contract; the complete runner's
unsupported imports made the formatting-conformance inventory unknown.

The exact SnapshotTesting sources at `05b6f05b55ff9e2dcdcc21ac78c6ba81ea624791`
introduce no namesake `XCTWaiter`, `Result`, `XCUIApplication`, or `State`, and no
replacement of the closed contracts' equality, ordering, iteration or standard
formatting witnesses. Its `AnySnapshotStringConvertible` conformances for
Character/String/Substring and its Array `sequence` method are distinct from
those contracts. The module imports SDK modules, exports no alternate binding
for these identities, and defines no macro. The other unsupported runner imports
are the pinned SDK's Network and ObjectiveC modules. Their sealed headers and
overlays do not introduce replacements for these bindings or standard formatting
conformances. This is an independent import review of both revisions, not a
global trust entry for SnapshotTesting. Source aliases and formatting extensions
in either revision and unknown or missing generic operands retain their guards.

The imported `XCUIApplication.State` and `XCTWaiter.Result` equality witnesses
each forward only to the SDK's RawRepresentable equality implementation, with
the exact concrete enum operand. Their pinned SDK headers declare NSUInteger
and NSInteger raw values respectively. The implementation verifies this exact
forwarding shape; it does not expand that generic body into equality witnesses
for every type captured in unrelated processes. Application launch arguments,
environment and accessibility labels also use Foundation collection and String
bridges. Both complete runner revisions exclude project Foundation storage
subclasses and shadowed bindings before those bridge inputs qualify.
The source review also excludes forged Foundation instances: the only
`unsafeBitCast` calls convert the three literal SDK class objects used by
`TouchEventSynthesis` to their matching event-synthesis metatypes. They do not
cast project instances to NSString or collection storage. A class inventory
alone would not authenticate an arbitrary unsafe cast.

The geometry helper reads `send.exists` and `send.frame`, then compares finite
rectangle coordinates. Its predicate does not write app or runner state. It
passes that predicate to the original `TestSupport/ConditionWaiter.swift`.
That helper evaluates immediately or waits synchronously on a local
`XCTNSPredicateExpectation`, with no stored predicate or custom waiter delegate.

For the Xcode 27.2 simulator XCTestCore image, the arm64 implementation schedules
predicate evaluation through the wait's timer. The synchronous wait's completion
path cleans up its expectations before returning; predicate-expectation cleanup
cancels and invalidates the timer under the waiter's lock. This covers completion,
timeout and interruption. An evaluation already running finishes on that wait's
run loop. The previous positive control with an intentionally retained callback
is a separate lifetime shape and does not qualify. The SDK image hash and reviewed
source hashes belong with the capture evidence; these observations do not extend
to an unreviewed SDK or a different waiting helper.

The removed `replyDestination(_:in:)` constructs a button query using an
identifier predicate and first-match selection. The source audit must still
retain all three historical uses in the two converted-block tests, including the
assertion autoclosure. Its SDK query and the geometry query can invoke application
accessibility getters. The review therefore includes the app, rather than treating
an `XCUIElement` receiver as evidence of purity.

The note accessibility values derive from the current note selection, unread
state, detent trace, or playback state. The detent getter can call its UIKit
superclass getter; SDK accessibility bookkeeping belongs to the current app
process. These queries do not introduce a cross-process caller of a runner-private
Swift helper or an XCTest entry. Potential note-state observers remain in
`possibleNoteObservers`.

Each proposed calendar snapshot method launches its own app with an activity
snapshot fixture, a newly created pairing, calendar filters, navigation reset,
and assignment-display reset. It disables both calendar and note tab badges.
UI-testing initialization supplies separate fixture storage and initializes the
fixture before presentation. The snapshots do not open note destinations,
comments, or the composer, or observe their geometry and conversation state.
Calendar teardown restores orientation. Existing note read-history preferences
are reset at launch, and the newly seeded calendar fixture does not reuse the
note identifiers from the note scenarios.

The reviewed app and Core file reads address bundle resources, logs, media,
documents, cloud assets, and persistence locations. The test launch arguments and
accessibility requests do not supply the changed runner source files to those
readers. Those files are not bundled app resources. This is an explicit assertion
about these launch modes and SDK operations; simulator process separation alone
would not establish it. Runner source-file readers and compiled selector/KVC
operations must still pass the selector's independent checks.

The runtime context must bind the actual capture, expanded ownership scope,
source bytes, compiler inputs, lifecycle roots and compiled closures. Copying this
prose or a previously generated context into another capture is insufficient.

The predicate block adapter receives its optional bindings from Foundation and
XCTest. Apple's [block initializer contract](https://developer.apple.com/documentation/foundation/nspredicate/init(block:))
identifies that argument as the substitution-variable dictionary. The pinned
XCTestCore predicate evaluator calls `evaluateWithObject:` (arm64 offset
`0x60734`), rather than the substitution-variable overload. Neither revision's
runner sources nor the pinned SnapshotTesting sources provide a substitution
dictionary, subclass Foundation dictionary/string storage, or override the SDK
predicate's evaluation. The excluded paths therefore provide no project
accessor or bridge witness through these bindings. This is a producer review
for the exact compiler predicate-block adapter, not a contract for arbitrary
`[String: Any]` conversions. The adapter's project predicate callback remains in
the audited compiled closure.

The runner's static content-size-category raw-value reads and snapshot/image
cleanup are included in the SDK effect review. `TouchEventSynthesis` queries
method existence only on the literal SDK classes `XCPointerEventPath`,
`XCSynthesizedEventRecord` and `XCTRunnerDaemonSession`. Its fixed event-path
selectors do not name the reviewed helpers or XCTest entries. The queries do
not replace methods or mutate runtime metadata. Project destructors, observers,
metadata mutation and compiled selector calls keep their independent guards.


## Pinned image and attachment operand reviews

Version 4 attaches a separate caller-body digest and exact SDK symbol list to
each of the following producer reviews. The complete runtime context also binds
both source revisions, the package/compiler inputs, and every excluded test's
compiled closure. These are reviews of the eight named calendar image paths;
they do not make arbitrary `Any` values or SnapshotTesting strategies safe.

| Captured dependency body | Reviewed operands |
| --- | --- |
| `compare(_:_:precision:perceptualPrecision:)`, `normalizedComponentDiff` and the image encoder closure | The NSData bridge is the result of UIKit `UIImage.pngData()`. The images come from screenshot PNG bytes or the reference PNG decoder; neither runner revision supplies a project UIImage subclass. |
| `perceptuallyCompare` and `CIContext.init(options:)` | The two literal `CIContextOption` keys are working and output color space; both erased values are fresh SDK `NSNull` instances. |
| `CIImage.applyingAreaAverage` and `applyingAreaMaximum` | The literal key is SDK `kCIInputExtentKey`; its erased value is the SDK image's `CGRect` extent. |
| `CIImage.applyingLabDeltaE` | The literal `inputImage2` value is the other SDK `CIImage`, constructed from the compared CGImage. |
| `CIImage.applyingThreshold` | The inputs array contains the SDK image; the argument dictionary contains a fixed key and a Float threshold. The explicit image-processor kernel callback remains traversed. |
| `verifySnapshot` closure | Environment storage comes from SDK `ProcessInfo.environment` as String/String. The expectation array contains the locally constructed SDK expectation. The native attachment array contains the image strategy's concrete `DiffAttachment` enum values; both explicit iteration callbacks remain traversed. |
| `XCTAttachment.init(uniformTypeIdentifier:name:payload:userInfo:)` | Every incoming edge from these roots omits `userInfo`, using the SDK default nil. This supplies no approval for a non-nil erased dictionary. |
| `File.Counter.next(for:)` | Private native String/Int storage starts empty, uses a zero Int default and increments under NSLock. The explicit default callback and reset effects remain traversed. |

These functions are in SnapshotTesting at
`05b6f05b55ff9e2dcdcc21ac78c6ba81ea624791`, specifically
`Sources/SnapshotTesting/Snapshotting/UIImage.swift` and `AssertSnapshot.swift`.
The SDK image producers do not admit a runner-supplied image subclass, erased
payload or replacement Foundation storage. The prior source and pinned import
review excludes namesakes and retroactive formatting conformances on the SDK
geometry structs. Snapshot file reads, writes, callback lifetimes, selector
operations, state observers and explicit operand/callback dependencies still
undergo their independent checks.

The old retained SIL capture missed generic substitutions for the multi-result
`begin_apply` in the String/Int dictionary's default subscript. Its exact SDK
reference and caller body are captured. This producer review uses the pinned
source and that body; it does not infer missing substitutions. New captures now
record generic calls assigned to `(yield, token)` as well as a single SSA value.
A missing instruction/reference inventory or changed body invalidates the
review.


SnapshotTesting's `CleanCounterBetweenTestCases` observer only resets its private
snapshot-name counter after a test. The counter is keyed by snapshot directory
and test name, uses native String/Int values under NSLock, and the observer does
not dispatch a test selector or access a reviewed note helper. These package
lifecycle effects are part of this pinned source review; an unrelated project
observer or replacement implementation is not approved.


The same caller-body mechanism covers callback-capable SDK value references:

- The comparison's `CGContext.data` and `context(for:data:)` construction/draw
  use a fresh bitmap context with plain UInt8 storage, a fixed SDK color space,
  decoded screenshot/reference CGImages, and the literal false tiling default.
  No project pattern, cached graphics context or provider callback is installed.
- The one-time RGB color-space initializer and normalized diff's gray color space
  use SDK name constants. The normalized diff's providers and CFData bytes come
  from those decoded PNG images, with no project provider or CFData subclass.
- The Core Image area operations bridge the SDK extent-key string. The type
  identifier helper receives the image strategy's PNG extension and returns an
  SDK lookup string. Neither accepts project NSString storage.
- The snapshot verifier, its recording closure and record-mode initializer read
  SDK ProcessInfo environment dictionaries with native String keys/values.
  Their SDK string and NSError conversions do not receive project storage.
  The verifier's value expression is the nonthrowing XCUIScreen screenshot; its
  remaining errors come from SDK snapshot filesystem operations. The threshold
  operation's NSError comes from the SDK image processor; the pinned custom
  kernel encodes a numeric threshold and never throws a project error.

The selector accepts only each exact reviewed reference in its bound caller.
Explicit producer and kernel/iteration callback references remain dependencies.
CFRunLoop, CFNotificationCenter, timers, arbitrary C functions and unrelated
Foundation operations retain their guards. These reviews do not supply a
scheduling or callback-lifetime waiver.

## Separate snapshot file-input review

The operand reviews above do not approve file reads. Four separate `files`
entries bind the verifier closure, nested `recordSnapshot`, its activity closure
and the `XCTAttachment(contentsOfFile:)` forwarding body to their exact captured
digests. The complete comparison context binds every upstream caller.

At all eight excluded roots, `assertScreenSnapshot` forwards its caller-default
CalendarSnapshotUITests file path and the explicit test name to `assertSnapshot`,
with `record: .never`, a fixed image strategy and no `snapshotDirectory` override.
The pinned verifier uses the source path only to derive
`__Snapshots__/CalendarSnapshotUITests`. The sanitized test name and named image
produce a PNG reference, not a runner Swift path. Both normalized revisions of
each original comparison contain the same eight reference blobs with mode
`100644`; no reference is a symlink or a changed runner file. The review requires
a normal clean checkout with these regular directories/files and no externally
injected filesystem aliases to runner sources.

The consumer CI workflows/scripts set neither `SNAPSHOT_ARTIFACTS` nor a reference
directory override. Failure images use the SDK temporary directory and the same
calendar basename/PNG suffix. The nested recorder and file attachment receive
only that derived snapshot URL; no caller URL, request, source-content reader or
directory enumeration is accepted. The original `.never` mode does not record
references, but the review also bounds the captured recording branch to that
same PNG path. Every callback and explicit producer remains independently
checked. A different environment/checkout, directory override, path producer,
compiled body or consumer revision requires a fresh independent review.
