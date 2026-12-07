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

The review remains a proposal: the current selector retains all eight methods
because their shared portrait-restoring lifecycle reaches the unverified
`XCUIApplication.State` equality witness. No complete-policy execution reduction
is established by this review.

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

The runner's static content-size-category raw-value reads and snapshot/image
cleanup are included in the SDK effect review. `TouchEventSynthesis` queries
method existence only on the literal SDK classes `XCPointerEventPath`,
`XCSynthesizedEventRecord` and `XCTRunnerDaemonSession`. Its fixed event-path
selectors do not name the reviewed helpers or XCTest entries. The queries do
not replace methods or mutate runtime metadata. Project destructors, observers,
metadata mutation and compiled selector calls keep their independent guards.
