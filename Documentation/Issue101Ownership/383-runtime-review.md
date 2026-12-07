# #383 runtime effect investigation

This review covers the original #383 application and test sources at normalized
revisions `fad070dd9e3d1a2e859b1bb4afdc38f16f392706` and
`3854a12328651d5b3ae8e6adba9453e029f50a8e`. The identical CI/policy overlays
preserve those sources. The policy proposes only the eight calendar snapshot
methods in `383-grouped.json`; all other UI suites remain potential observers.
It supplies no hostless Core isolation contract. The editing declaration's
callback lifetime remains unproven; this document does not authorize attaching
a runtime review to that declaration.

The converted-row helper changes its launch mode to the original `noteURL`
fixture with completed conversion and unread-state flags. The fixture change
seeds activity for the result as well as its source and converter. Its existing
view-history writes use persistent preferences. Renaming the two XCTest entries
does not prove equivalence of their bodies: the policy explicitly retains their
surviving suite, including both newly named entries, historical helper consumers
and unchanged conversion tests. The fixture's independent positive consumers
must remain selected too.

The editing entry changes its throwing selector and enables note-tab
minimization. Its new event record delivers a scroll and compact-button tap to
the Notes application. The policy retains its entire owning suite and every
other possible note observer. It does not infer that the event-synthesis
completion is synchronous from the subsequent ten-second XCTest wait, or use
that wait as an isolation proof. The event-path runtime bridge checks fixed
selectors on three literal SDK classes; it does not look up a helper or XCTest
entry or mutate method tables. No proposed calendar exclusion calls that bridge
or either changed note scenario.

Each excluded calendar method starts a new application with its own calendar
fixture, calendar tab, filter state, navigation reset and display-mode reset.
The launch arguments disable calendar and note tab badges. None opens a note,
comment, conversion inspector, or note editor. None sets `noteURL`, `largeNotes`,
the unread-conversion flag, or the note-tab-minimization flag. The changed
`NoteURLUITestFixture.install` has an explicit mode guard; the calendar launch
modes cannot enter it. Fresh fixture storage and note-history reset occur before
presentation. Persisted note receipts are therefore relevant to the retained
note observers, and are not assumed process-local or covered by the hostless
Swift Testing trait.

The excluded methods' compiled closures include their real setup/teardown,
portrait-restoring waiter, calendar predicates and image snapshot strategy.
The predicate waiters use local expectations and synchronous `XCTWaiter.wait`.
The Xcode 27.2 arm64 XCTestCore cleanup review described in
[the #380 review](380-runtime-review.md) covers completion, timeout and
interruption on this same SDK image. The chosen image strategy receives an
already captured UIImage and completes its snapshot callback immediately; it
does not execute an arbitrary user-supplied asynchronous snapshot strategy.
SDK image/query cleanup and application accessibility getters are included in
the review. The app's calendar accessibility state derives from this launch's
calendar fixture, rather than the changed note fixture or editor state.

SnapshotTesting resolves to `05b6f05b55ff9e2dcdcc21ac78c6ba81ea624791` at both
revisions. Its actual module sources, imports and extensions introduce no
alternate MainActor, closed-contract type identity, equality/iteration witness,
or standard formatting conformance. Its own AnySnapshotStringConvertible
protocol is separate. Network and ObjectiveC are imports from the pinned SDK;
their sealed overlays introduce no replacement for those closed bindings.
Both revisions' local type aliases and formatting extensions still undergo the
selector's independent inventory checks.

The predicate adapter's substitution dictionary has the same reviewed producer
boundary as [#380](380-runtime-review.md): the pinned XCTestCore calls
`evaluateWithObject:`, and neither runner revision nor SnapshotTesting supplies
project substitution bindings or Foundation storage subclasses. This review
applies only to that exact adapter. Other erased bridge operands, initializer
selectors and class hierarchies still require the independent compiler/source
proofs; the private event bridge supplies no general exemption for them.

Snapshot file inputs are the calendar reference images addressed from the
unchanged calendar source, not either changed runner file. The app's bundle,
document, persistence and media inputs do not receive those runner source paths
through launch arguments or accessibility. Neither the reviewed app behavior nor
these SDK operations introduces a runtime caller of a reviewed declaration or
test selector. Source-file readers, unknown file arguments, Foundation callbacks,
KVC, nested test execution, project destructors and metadata mutation retain
their independent selector guards.

Each conversion declaration requires its own exact runtime context and all eight
guarantees. The evidence archive binds the source, SDK, package, compiler-input,
compiled-closure and retained-product identities. A generated context or a
passing focused run alone does not establish this review.

The editing completion executes `XCTAssertNil` and fulfills an expectation. The
private SDK entry returns after submitting asynchronous work to the daemon.
Its interaction duration bound is not evidence that the completion has finished
when the test's ten-second wait times out. A late assertion can affect runner
execution beyond note state. Keeping the edited test and note observers selected
does not prove isolation from the calendar tests. A full #383 narrowing still
needs a verified cancellation/drain or equivalent SDK lifetime proof for this
completion; the complete consumer policy must retain its fallback meanwhile.

## Required execution isolation for the original editing test

Runner isolation means that the affected test executes in an XCTest runner
process that cannot later execute another test. The original test is
`ChainOfCustodyUITests/PairingNotesEditingUITests/testAddBlockButtonShrinksAndExpandsWithScrollAndTap()`.
Its asynchronous completion can record an assertion after its ten-second wait
returns. Scheduling Base and Regression tiers together, serializing the suite,
or using two workers does not contain that completion.

The private API also submits input to the simulator daemon. On the reviewed
arm64 XCUIAutomation image, `synthesizeEvent:completion:` at `0x6d32c` returns an
`XCTRunnerDaemonSessionEventRequest` after submission. That object's `invalidate`
at `0x6f90c` only logs; its destructor at `0x6f934` releases the event. Neither
operation cancels or drains the completion. A duration bound is not a lifetime
guarantee.

A consumer execution boundary would therefore need a dedicated runner on a
fresh, disposable simulator for this test, with parallel test cloning disabled
for that invocation. No other test should use that simulator or its app data.
The consumer must terminate the invocation and shut down and delete the owned
simulator on success, failure, timeout and cancellation. Only then can it treat
the callback and pending daemon input as contained. A source change that makes
the operation provably cancel or drain on every return path could establish a
different boundary.

This requires temporary local simulator storage, not GitHub artifact storage.
The existing build products can be reused in the same CI job with
`test-without-building`; there is no requirement to upload another build, retain an xcresult, or keep the simulator
after the run. The consumer should still verify that the exact requested method
executed and preserve failures in its job result.

This repository does not install that consumer execution boundary. The original
editing rule has no runtime review, and the selector keeps its fallback. The
current `callbacks-complete-before-return` guarantee cannot be asserted merely
because isolation is planned. Enforcing isolation and authenticating its scope
in a future consumer review remain prerequisites to narrowing the complete
original #383 policy. No callback suppression or lifetime waiver is introduced.

An enforced execution boundary would contain a late callback, rather than make
it finish before the SDK call returns. A future selector contract must therefore
authenticate the isolated invocation and cleanup and represent containment
separately from callback completion. The current review schema supplies no such
execution contract; documenting or planning isolation does not enable an
exclusion.


The conversion rules additionally use the version 4 image/attachment producer
reviews documented in [the #380 review](380-runtime-review.md). Their separate
contexts bind the #383 capture and source revisions. This reuse of reviewed
package behavior supplies no callback-lifetime approval for the edited event
synthesis test.

The conversion rules also attach the four separate snapshot file-input reviews
from that investigation. The unchanged calendar helper supplies the same fixed
PNG strategy, caller file/test name, `.never` record mode and nil directory
override. Both #383 revisions contain the same eight regular reference PNG
blobs; its consumer CI supplies no snapshot-directory environment override.
The #383 caller bodies and complete runtime context receive their own digests.
No file-input approval is attached to the editing rule.
