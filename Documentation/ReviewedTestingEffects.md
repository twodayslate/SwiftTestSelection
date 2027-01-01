# Reviewed Swift Testing effects

Head-only Xcode selection can use four separate reviews. A passing review removes
only the corresponding fallback for the IDs in `excludedFromFallback`. A compiler
path still selects the test. The head graph, including all original lifecycle
edges, remains available for subsequent comparisons.

[Example mapping](../Fixtures/ReviewedEffects/mappings.json) ·
[Fixture results](ReviewedTestingEffectsIntegration.json) ·
[Conflicting compiler evidence](ReviewedTestingEffectsConflicts.json) ·
[Consumer comparison](ReviewedTestingEffectsConsumer.json.gz)

## Reviewing a change

Use mapping version 3. Capture the complete plan with `--head-only`,
`--build-time-sil`, `--strict-mappings` and `--retain-build`. Check the products
with `verify-build` using the same Xcode options, report and retained head graph.
Run `swift-test-impact runtime-audit --graph <head-graph.json>` for the process
inventory, witness paths and remaining uncertainty.

Review the implementation and external assumptions before adding rules. Use
`git rev-parse HEAD:<path>` for a file pin. Verify exact method IDs against the
enumerated plan, including any parentheses. A rule must agree across both Git
trees, including expanded fixture groups. The selector checks the complete Git
comparison even when a selection scope lists fewer files. Support is limited to
one surviving test-target function body in an unchanged source inventory.
A different direct base requires a fresh comparison of the Git exports against
the original untransformed head. This step does not compile the base.

```sh
swift-test-impact mapping-review --repository "$repo" --graph "$graph" \
  --base "$base" --mappings proposal.json --selection-scopes scopes.json \
  --output review.json
```

The preview overlays the proposal at both revisions. Actual selection uses the
policies in Git. Compare `preview.before` and `preview.after`, including
`selectionScopes[].report`. Read `swiftTestingReviewDecisions` for each process
or trait and `helperOwnershipDecisions` for a matching helper. An applied
contract can leave zero exclusions if another callback remains unresolved.
An unproven decision includes the failing evidence. A missing contract grants
no exclusion.

### Before filtering

Each `swiftTestingDiscoveryRules` entry names a target, exact hosts, loaded
modules, linked factory symbols, eager dependencies, reviewed input paths and
blobs, and a rationale. Start with `runtime-audit`'s `processes` entry. Review
the full transitive closure, including initializer and lifetime effects.
Only a complete hostless process independent of the edited module is eligible.
An SDK metadata operation must resolve without a project override. A pinned
single-`Int` suite trait can take a value from a bounded scalar producer.
Unresolved observers, missing registrations, unknown destruction and source or
environment reads retain `swift_testing_discovery_effects`. Pinning a file
cannot prove what an opaque observer reads. Hosted and UI startup remain
unproven. An eager edit keeps the positive registration edges.

### After filtering

Each `swiftTestingScopeRules` entry binds a trait to a target, source blob,
concrete provider, recursive suite or method consumers and a named
`fixtureStates` entry. The supported implementations are deliberately narrow.
The selector matches complete Swift syntax subtrees and checks compiler
bindings. It reruns the normal trait and argument checks with only the verified
scope callbacks accounted for. Both traits on a suite must pass before their
combined callback uncertainty can clear.

The compiler must bind each trait's `scopeProvider(for:testCase:)` witness
to Swift Testing's `SuiteTrait` default or to a verified case-only identity
provider. The latter must return this same trait instance for every non-nil
`testCase`, and nil for discovery. A bounded SIL value-flow check evaluates both
phases and verifies that the witness forwards the original Test, testCase and
trait unchanged. Extra effects, a replacement instance, inverted cases, always-nil
providers, unknown instructions and missing or conflicting archive evidence keep
the callback fallback. Source validation accepts only the complete ternary or
guard-and-return identity method; it checks every remaining trait member against
the existing scope contract. Native compiler tests cover the complete storage
trait with each provider, in addition to the source and archive negative controls.
This supports the consumer's custom provider shape; it
does not prove its separate storage implementation or consumers.

With that authenticated provider, the closed callback may omit its redundant
discovery guard. The bound provider evidence must belong to the same module and
trait as the callback. Without that evidence the compiler checker still requires
the original discovery continuation. Native tests check the full storage callback,
not just the provider: both callback shapes run across sixteen freshly compiled
scenarios and current/compact/JSON graphs, with ninety-six corrupted-provider
controls and additional missing/wrong-owner evidence checks.

The retained Xcode workflow also exercises guardless storage, application-session
and portrait callbacks:

```sh
python3 -B Scripts/xcode_reviewed_effects_test.py \
  --tool .build/debug/swift-test-impact \
  --destination 'platform=iOS Simulator,id=YOUR_OWNED_DEVICE' \
  --case-provider --work /tmp/reviewed-case-provider \
  --output /tmp/reviewed-case-provider.json
```

The December 22 run used one head build and three captured modules with no base
build or compiler replay. Both recovery methods and all three native journeys
executed successfully. The UI and helper comparisons retained the reviewed
6/8 and 9/10 sets; historical-effect, initializer, storage, cleanup and runner
changes retained all ten candidates. These fixture results do not establish
consumer-app isolation or whole-app exactness.

* [Case storage](../Fixtures/ReviewedEffects/Storage.swift) requires a hostless
  target, a per-case UUID directory, a captured suite factory, the same
  TaskLocal key and checked deferred teardown. The [consumers](../Fixtures/ReviewedEffects/StorageTests.swift)
  borrow the concrete handle synchronously, opening fresh preferences objects
  in the same domain. The reviewed subset allows literal integer writes and
  reads through that factory. Each operation must bind to the expected
  Foundation method signature. The selector also checks the compiled UUID
  constructor, string getter, directory construction and deferred cleanup.
  The lazy TaskLocal initializer must use the standard Swift constructor with
  a nil optional value. Its captured body and addressor must match the checked
  compiler templates. Missing initialization evidence retains fallback.
  An extension in a different file can change these operations without
  changing the pinned trait source.
  Child-task inheritance is tested at runtime.
  Detached work, SDK callbacks, escaping handles, arbitrary file paths, a
  shared store fallback or a different cleanup implementation retain fallback.
  A second target compiling the trait needs its own evidence.
* [UI session and portrait](../Fixtures/ReviewedEffects/Session.swift) require
  a bundle ID and a pinned [runner declaration](../Fixtures/ReviewedEffects/runner.json).
  The operator must establish exclusive device use per worker, checks before
  reuse including quarantine on failed cleanup, and no shared persistent data.
  The selector verifies the declaration against Git. It cannot observe the
  worker scheduler or guarantee the app has no persistent effects. Terminating
  an app leaves its files and preferences intact. A test plan or a fresh
  Simulator alone cannot establish these facts.
* Declare actual owners and observers as readers. A non-reader must have a
  closed body. The selector checks compiled references in the method and
  generated assertion closures. A project-defined operator in a literal
  expression keeps the callback fallback. A reset-before-read claim needs a pinned
  source, a checked reset at entry, and only supported subsequent observations.
  The selector also checks owners and observers that stay selected. Their
  supported observations are synchronous checks of app existence and device
  orientation. If one can enqueue work that outlives cleanup, a later reader's
  reset cannot establish isolation. Unverified calls keep the affected fallback.
  Unknown termination, asynchronous predicates, later callbacks and changed
  runner inputs retain fallback. The session review checks launch, foreground
  wait, deferred termination and stop verification. Portrait checks the device
  orientation directly. The reset and cleanup checks follow generated assertion
  closures to the imported equality witness for `UIDeviceOrientation`. Unknown
  overloads and arbitrary geometry predicates retain fallback.

### UI helper edits

Set `swiftTestingRuntime` to `true` on an exact `helperOwnershipRules` entry.
List all direct and transitive Swift Testing callers, potential shared-state
readers and exact exclusions. This contract covers a single numeric threshold in
a synchronous comparison with an unchanged signature. It checks the compiler
paths and source references through wrappers and inherited support methods.
The edited helper must have unconditional source operations at both revisions.
Conditional statements, short-circuit expressions, optional chaining, closures,
macros and ternary arms with calls or property reads retain fallback. Matching
literal kinds may choose data for an unconditional write. Calls in the edited
body are limited to the supported `UserDefaults.standard.set` operation;
arbitrary Swift calls can inline SDK callbacks even in Debug builds. Debug compilation can
fold away a branch after a threshold change, so unchanged source tokens do not
establish the historical effects of that branch. Inlining attributes anywhere
in the runner sources also retain fallback because calls may disappear from the
head graph. These checks read both Git revisions, including saved-graph replays.
If a candidate reaches a global or stored field also reached from the helper
or its callers, the report identifies that storage in `retainedByRuntime`.
The selector treats `UserDefaults` access as potentially shared across
methods, keys and suites. It likewise treats `UIPasteboard` access as shared
across getters, setters and boards. The test stays selected even if the
mapping calls it independent. A helper or caller with an unmodeled external
call, dynamic operation or indirect invocation retains runtime uncertainty
even when its compiled Swift storage set is empty.
Escaped or dynamic references, use in registration or teardown, extra historical
callers, and stale fixture pins prevent exclusion. Only the named exclusions can
lose `head_only_runtime_uncertainty`. The existing declaration and callee
ownership rules retain their own behavior.

Excluded entries also undergo the compiled source-file input audit, including
their callees and assertion closures. Reading the checkout through `#filePath`
or an unverified external file API retains runtime uncertainty, even when the
helper has no shared storage. Preference readers using `CFPreferences` share
the same modeled state as `UserDefaults` readers.

The helper review checks value lifetime evidence in both complete runner
revisions. A project deinitializer or unmodeled SDK cleanup retains fallback
because releasing an erased value can invoke code without a captured call edge.
The reviewed Testing imports admit the standard `@Suite`, `@Test`, `#expect`,
`#require` and `@MainActor` declarations while retaining the lifetime checks.
Unknown macros, incomplete declaration inventories and unsupported imports
prevent exclusion. The compiled audit also checks selectors, Foundation
callbacks and every generic assertion specialization. A custom or unverified
comparison witness retains runtime uncertainty even when its body has no
direct dependency edge from the assertion call.

Passing those veto checks is not sufficient to exclude an entry. Its complete
runtime closure must also have positive effect contracts for every SDK call,
external reference and dynamic implementation. An unmodeled SDK method retains
fallback even without a protocol operand or a known callback owner. Literal-only
Swift Testing entries may instead use the existing complete source and compiler
proof, including their suite construction. Runner input and XCTest reporting
callback checks still apply before either proof can clear fallback.

Foreign Objective-C calls carrying protocol existentials retain fallback:
the SDK can enter a project implementation without a captured witness edge.
Item-provider operations also retain fallback for callbacks held in their
receivers, including initializer and method references. Constructing an
`NSItemProvider` from an `NSItemProviderWriting` object already invokes its
`writableTypeIdentifiersForItemProvider` property.

An excluded entry that launches or activates an app retains fallback. The
runner import inventory does not cover source reads or other runtime inputs
inside that process. A UI state or cleanup review cannot establish those inputs.

## Retained fixture

```sh
swift build
python3 Scripts/xcode_reviewed_effects_test.py --tool .build/debug/swift-test-impact \
  --destination "platform=iOS Simulator,id=$UDID" --output results.json
```

Use a fresh work directory for a new capture. The fixture uses a hostless
bundle and a UI runner. Each comparison uses one path, no excluded entries
and an identical `regression-support` scope. The script checks equality of
IDs, diagnostics and decisions before recording a single copy. The UI-message
capture is also compared with its saved-graph replay.

| Edit | Without rules | Reviewed | Change |
| --- | ---: | ---: | --- |
| UI assertion message | 8 | 6 | Both `UnitTests/Recovery` methods leave selection |
| UI helper threshold | 10 | 9 | `CheckoutUITests/Other/testUnrelated()` leaves selection |

Discovery clears for the three unit registrations. The two storage cases
also lose their callback diagnostic. The registered value-trait test retains
separate runtime uncertainty. The independent UI journey loses callback
uncertainty but retains UI discovery. The owner and observer stay selected.
The threshold edit keeps both inherited callers, both readers and the
unlisted XCTest method. Its two reviewed exclusions lose the runtime reason,
and only the XCTest exclusion has no other reason left.

The script runs the two storage cases and three UI journeys on the verified
products with parallel testing enabled. A separate Swift package exercises
throwing exits, cancellation, setup failure before continuation, shared child
task handles, file recovery and cleanup. It uses real Foundation storage with
a failure switch on directory creation and a deterministic XCUI double for
event order and the intentional foreground wait failure. Those fault injections
do not claim to measure worker reuse or simulate a device failure.

### Conflicting compiler evidence

Use `--inherited-callback-conflicts` in a fresh directory for the
[inherited SDK callback comparisons](ReviewedTestingEffectsInheritedConflicts.json).
An XCTest calls `ValueTransformer.reverseTransformedValue`, whose inherited SDK
implementation invokes a project `transformedValue` override that reads the
changed source. The captured graph has the inherited call but no edge to that
override. The positive runtime contract audit retains the XCTest in both primary
and scoped reports; the independent literal-only Swift Testing entry keeps its
verified exclusion. This variant builds and verifies products without executing
the deliberately failing test.

Use `--protocol-conflicts` in a fresh directory for the
[Objective-C protocol comparisons](ReviewedTestingEffectsProtocolConflicts.json).
An XCTest constructs an item provider whose protocol property reads the changed
source. The script verifies that the captured graph has the initializer but no
edge from the test to that property. The helper audit retains the XCTest in
both primary and scoped reports; the independent Swift Testing entry still
receives its verified exclusion. This variant builds and verifies its products
without executing test bodies.

Use `--folded-effects-conflicts` in a fresh directory for the
[historical effect comparisons](ReviewedTestingEffectsFoldedEffectsConflicts.json).
A threshold change folds a preference write out of Debug SIL. The helper rule
stays unproven and keeps the preference reader selected in both primary and
scoped reports. This variant builds and verifies its products without executing
test bodies.

Use `--application-conflicts` in a fresh directory for the
[launched-app comparisons](ReviewedTestingEffectsApplicationConflicts.json).
An XCTest launches the app, which reads the edited helper source and displays
the observed threshold. The XCTest keeps runtime uncertainty while the
independent Swift Testing entry keeps its verified exclusion. The variant
builds and verifies its products and matching scopes without executing the
deliberately failing test.

Use `--lifetime-conflicts` in a fresh directory for the
[destruction comparisons](ReviewedTestingEffectsLifetimeConflicts.json).
An excluded XCTest releases an erased object whose deinitializer reads the
changed source. The helper rule retains runtime uncertainty for all candidates
because the runner has unverified destruction effects.

Use `--witness-conflicts` in a separate directory for the
[comparison witness controls](ReviewedTestingEffectsWitnessConflicts.json).
`XCTAssertEqual` invokes a project `Equatable.==` that reads the changed source.
The XCTest keeps runtime uncertainty while the independent Swift Testing entry
still receives its verified exclusion. Both variants build and verify their
products and matching selection scopes without executing the failing tests.

Use `--input-conflicts` in a fresh work directory to check a source-file reader
and a Core Foundation preferences reader against the helper threshold edit.
Both retain runtime uncertainty in the [input comparisons](ReviewedTestingEffectsInputConflicts.json).
Use `--task-local-conflicts` in another fresh directory to check a constructor
overload outside the pinned storage file in the [initializer comparisons](ReviewedTestingEffectsTaskLocalConflicts.json).
Both recovery cases retain their callback diagnostic. These variants verify
the retained build and matching selection scopes without executing the
deliberately failing tests.

Run the script again with `--conflicts` and a fresh work directory to reproduce
the [negative comparisons](ReviewedTestingEffectsConflicts.json). This variant
builds and verifies the products and checks both selection reports. It skips
execution because the deliberately unsafe preference overload writes to
`UserDefaults.standard`.

* A preference overload keeps both recovery methods selected for the UI
  message edit. All eight baseline tests remain selected.
* An overloaded addition operator reads device orientation. Both UI reviews
  keep `head_only_unresolved_test` for the independent journey, which also
  remains selected through discovery.
* The helper writes a global that `Other/testUnrelated()` reads inside an
  XCTest assertion. All ten baseline tests remain selected for the threshold edit.

Use `--scope-conflicts` with a separate work directory for the
[setup and cleanup comparisons](ReviewedTestingEffectsScopeConflicts.json).
This variant also skips execution. The mappings and pinned files stay unchanged.

* A project getter returns the same UUID string for both cases. Both storage
  tests keep their callback diagnostic, preserving all eight selections.
* A custom orientation equality operator schedules another rotation and
  returns true. The portrait rule rejects that operator in cleanup. The
  session rule independently rejects it in the observer's assertion.
* The helper writes a preference that an XCTest assertion reads through a
  different SDK method. The report names `UserDefaults` as the conflict and
  keeps all ten selections.

Use `--runtime-conflicts` in a fresh directory for the
[provider, pasteboard and delayed work comparisons](ReviewedTestingEffectsRuntimeConflicts.json).
This variant adds a reset reader and skips execution. The UI message edit
keeps all nine baseline selections. The threshold edit keeps all eleven.

* An extension returns `nil` from `IsolatedStore.scopeProvider`. Both recovery
  cases keep their callback diagnostic even though discovery passes.
* The helper writes the comparison result to the general pasteboard.
  `Other/testUnrelated()` reads it inside an XCTest assertion. The report
  names `UIPasteboard` and keeps the reader's runtime fallback.
* The owner schedules a delayed rotation. The pinned reset in
  `ResetReader/reset()` cannot rule out a later write. The reset reader
  keeps its callback diagnostic as well as its separate discovery reason.

## ChainOfCustody replay

The [compressed ledger](ReviewedTestingEffectsConsumer.json.gz) records the
policy overlay, exact diffs, decisions, compiler IDs, diagnostic memberships
and selection deltas. Large lists use zero-based indices into `tests`.
Each full comparison and its one-file `regression-support` report agreed,
with no excluded entries. The overlay is a review probe. It grants no
execution approval.

The complete ChainOfCustody plan at `e6ce0c621ac109470bb17b6d7e51f26e7e7c0d62`
was captured with `11e983dba920e820464b56e0e36c10958e0a310b`, Xcode 27.3
and iOS Simulator 26.2. One strict head build supplied 51 module captures.
The products verified against the original selection. All four direct Git
comparisons used that graph with the existing policy and the combined
proposal. No compiler replay or base build was needed.

| Edit from synthetic base to head | Compiler dependencies | Existing policy | Combined proposal |
| --- | ---: | ---: | ---: |
| Whole-note assertion message | 1 | 2,919 | 2,919 |
| Sync-progress assertion message | 1 | 3,195 | 3,195 |
| Settled-control width from 0.6 to 0.5 | 16 | 3,195 | 3,195 |
| Shared launch setting from 0 to 1 | 295 | 3,195 | 3,195 |

The unit control retains 2,919 discovery IDs and 2,548 unresolved entries.
The saved graph lacks a verified hostless linked registration inventory.
It also lacks complete Xcode resource evidence, so the scope and helper
contracts cannot apply. The existing hostless boundary still reports
`CacheRecoveryTests.localCacheCloudRecoveryMarkerMergesAndClearsByRequestID()`
with both lifecycle and discovery uncertainty. The consumer's file-backed
preferences, optional shared fallback and predicate-based UI cleanup also lie
outside the checked source subset.

The UI message and width controls retain all 295 UI entries. Macro input
uncertainty covers the full plan on both. The width control independently
retains 3,195 runtime, 2,919 discovery and 2,548 unresolved IDs. Counts
overlap. The proposal lists the 16 compiled callers, including Calendar and
Session Proposal through `tapSettled`, keeps other UI methods as potential
observers, and probes one exclusion for the compact-tab overflow journey.
The shared launch control directly reaches every UI method and retains
unsupported-body and macro fallbacks. No IDs or diagnostic memberships
changed in the consumer replay. These are compiler selections. No consumer
test tier was capped and no CI savings were measured.
