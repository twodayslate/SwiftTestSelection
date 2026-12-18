# Swift Testing lifecycle evidence (#116)

This extends the [initial runtime proof](SwiftTestingRuntimeProof.md) with
compiler-proven control flow, bounded argument iteration, and an inspectable
account of the actual consumer's lifecycle effects. A bound callback, a callback
invoked once, and a callback with isolated effects are distinct facts.

## Contracts

A scope can branch, directly invoke the borrowed callback, or forward that same
input to a direct concrete callee. Every reachable normal and throwing exit
must consume the input exactly once. The analyzer follows the actual parameter
position through forwarding. It rejects loops, callback aliases, storage,
captures, repeated invocation and paths that skip invocation. Cleanup can run on
both exits when its callees independently satisfy the effect proof. Proving this
control flow alone never grants an effect or storage-ownership contract.

Non-scoping callbacks can inspect an optional and return a trivial value. This
covers a provider that returns `nil` for a suite and `self` for a test case. State,
dynamic dispatch, unknown callees, destruction and unsupported instructions still
prevent a bounded effect proof. New control-flow facts use new body versions;
older readers cannot silently treat them as the original small instruction proof.

Argument iteration is bounded for native arrays of `Swift.Bool`, `Int`, `UInt`,
`Int8`, `Int16`, `Int32`, `Int64`, `UInt8`, `UInt16`, `UInt32`, `UInt64`, `Float`
and `Double`. The compiler-demangled provider result authenticates the
module and element type. Each provider must independently construct its result
using the supported metadata/native-array operations, without state access,
unknown references, dynamic dispatch or destruction. A project type named `Bool`,
a custom collection, and an effectful provider returning `[Swift.Bool]` all retain
fallback. Every provider operand and its count must match the captured factory.
Missing, conflicting, unauthenticated and unknown-version facts retain fallback.

These proofs preserve producer, witness, helper and consumer dependency edges.
They do not transfer a hostless Core ownership contract to an app-hosted target,
waive linked initializers, or infer TaskLocal propagation through SDK callbacks.

## Auditing a captured project

```sh
swift-test-impact runtime-audit --graph retained/head-graph.json --output runtime.json
```

The read-only report accepts compact and JSON graphs. It records the captured
revision, toolchain, compiler import closure, Xcode host ownership, discovery and
per-test diagnostics. Every factory lists its directly bound consumers, producers,
complete witness inventory, custom-trait construction proof and argument-iteration
decision.
These flags describe captured custom-trait evidence; SDK-only metadata defaults
can be supported without a custom producer or witness inventory.
Suite callback consumers remain connected through the graph's witness roots. Each
callback separates continuation control flow from supported effects. Unsupported
callbacks include exact symbols, dependency paths, source regions, state accesses,
dynamic dispatch and missing/lifetime evidence. Traversal truncation is explicit
and cannot establish support. The report does not create an isolation contract.

Retained CAS builds recover their runtime imports from the authenticated build
seal and matching compiler log/settings. This also works when an older retained
graph recorded unavailable filesystem dependency maps. The graph, SIL, source and
products stay unchanged. A missing CAS store, changed log/settings, mismatched
seal or incomplete inventory retains an unavailable runtime inventory. Reduced
CAS import evidence grants no helper, macro, callback-effect or storage proof.
Mixed CAS/disk builds preserve every import entry authenticated by full binding
evidence. A reduced CAS seal leaves neighboring unsealed disk modules unavailable.
Suite witnesses remain auditable when mixed trait construction is unsupported.

## Actual consumer boundaries

The real consumer's UI session and orientation scopes use the guarded continuation
shape above. Application cleanup and orientation effects still require ownership.
The captured sources are [UI scoping](https://github.com/twodayslate/ChainOfCustody/blob/b5f77b5a976ed27be7adccb0f6d6c42e7a17775b/ChainOfCustodyUITests/SwiftTestingUISupport.swift),
[persistence scoping](https://github.com/twodayslate/ChainOfCustody/blob/b5f77b5a976ed27be7adccb0f6d6c42e7a17775b/TestSupport/IsolatedCloudPersistence.swift),
and the [outbox initializer](https://github.com/twodayslate/ChainOfCustody/blob/b5f77b5a976ed27be7adccb0f6d6c42e7a17775b/ChainOfCustodyCore/Data/CloudUploadOutbox.swift).

| Path | Effect that prevents an isolation inference |
| --- | --- |
| UI session cleanup | XCUIApplication state, termination and wait; terminating a process does not reset its persistent preferences/files |
| Orientation cleanup | Shared XCUIDevice orientation and application/SpringBoard window queries, including the predicate callback |
| Core isolated persistence | TaskLocal scope, filesystem creation/removal, UserDefaults domain cleanup and a captured preferences factory |
| Hosted isolated persistence | The same persistence source emitted in the app-hosted module, with the application included in its process ownership |
| Discovery | Opaque linked/runtime initialization is independent of callback control-flow support |

The [earlier consumer observation](ConsumerPrecision101.md#task-local-storage-across-the-core-data-callback)
is a negative control for assuming storage ownership from the trait alone. The
scope was present before each of nine snapshot saves and absent inside the Core
Data callbacks. Paired outbox controls followed case preferences before the
callback and app-group preferences inside it. Passing cleanup tests does not
establish propagation across that callback. Those paired controls deliberately
inserted the outbox constructions. At the newly captured consumer head, the named
recovery-marker test exercises an in-memory `LocalCache`; its body does not
construct an outbox. The current outbox initializer still chooses between the
TaskLocal scope and app-group storage at the construction site. Consequently an
ownership proof must follow the actual captured handle and each SDK callback,
rather than approving an entire module from the suite trait. Consumer lifecycle
code remains unchanged.

The consumer's source-policy adaptation remains separate (#298 in
ChainOfCustody). Conservative runtime fallbacks are retained where the consumer
cannot establish the required effect/storage assumptions.

## Fresh consumer reproduction

The December 18 capture uses consumer `b5f77b5a976e`, actual merge base
`b343421a6183`, Xcode 27.3 and iOS Simulator 26.2. One head build supplies all 51
SIL modules and all 51 required CAS import maps, with no baseline compilation or
compiler replay. Source/export, helper, CAS and product identities are bound to
that build. Graph/extraction diagnostics and unsupported source/product-role
inventories are empty. Both retained-product verifications pass.

The [consumer ledger](SwiftTesting116Consumer.json.gz) publishes the exact
commands, source-only control patch, revisions, hashes, selected/positive/
uncertainty-only IDs, Base UI IDs, scopes, diagnostics and timing events.
The [runtime audit](SwiftTesting116ConsumerAudit.json.gz) publishes the captured
factory/witness, callback-effect and import/host evidence.

The capture binary hash starts `7199cec21f5c`; it includes the scope and argument
proofs above. Its original runtime inventory reported unavailable filesystem
maps for all 51 CAS modules. The final analyzer recovers those inventories from
the already authenticated seal in memory. It does not rewrite or recapture the
graph. The ledger distinguishes capture and analysis binary identities and
preserves the original unavailable inventory. The saved graph SHA-256 is
`29ca17befaef571920ed1a9a4129c5b724312bf7cbd3f3c3b4e421301c4aa831`.

The authenticated hostless `ChainOfCustodyTests` closure has 21 modules, exactly
matching the declared Core module set. Hosted has 25, including `ChainOfCustody`.
The UI runner imports two project/dependency modules: `ChainOfCustodyUITests` and
`SnapshotTesting`; application effects remain a separate process boundary.
Import completeness establishes no callback or storage ownership contract.

The assertion control changes only “in” to “for” in
`ChainOfCustodyUITests/AppLaunchAndRecoveryUITests/testSettingsShowsCloudSyncProgress()`.
Its source-only comparison base is `57ddce56f274`; both tools use the same fresh
head graph. The baseline is tool `9c7648f`, not a separately built consumer base.

| Selected candidates | Baseline | Final |
| --- | ---: | ---: |
| Core (`ChainOfCustodyTests`) | 1,823 | 1,823 |
| Hosted | 748 | 748 |
| UI | 295 | 295 |
| Total, out of 3,142 | 2,866 | 2,866 |
| Positive dependency | 1 | 1 |
| Uncertainty only | 2,865 | 2,865 |
| Base UI projection | 45 | 45 |

The one positive ID is the named edited UI method. No selected IDs are added or
removed. Strict mapping coverage is 295/295. The independent empty
`regression-support` scope selects zero IDs with zero diagnostics. The control
has no full-run, structural or attached-macro-input fallback.

`head_only_unresolved_test` diagnostics decrease from 2,525 to 2,507 as 18
argument-iteration uncertainties close. The single
`swift_testing_discovery_effects` diagnostic remains. Stateful scoping, mixed
trait construction, unknown argument providers and discovery effects still
prevent a smaller candidate set. The full actual-main comparison selects all
3,142 methods and additionally has structural, configuration and source-policy
fallbacks; it is recorded separately from the assertion control.

The audit examines 30 runtime roots: 24 are supported and six remain unsupported.
No unsupported-root traversal is truncated. The two UI `provideScope` witnesses
have bounded continuation paths, but application cleanup and orientation effects
remain unproven. Core and Hosted independently support the case-only
`IsolatedCloudPersistence.scopeProvider` branches; their `provideScope` paths
remain unsupported because filesystem work can throw before continuation and
TaskLocal/storage cleanup requires further evidence. SnapshotTesting's
configuration producer and scope also remain unsupported. UI mixed-trait factory
construction is still unproven even though its concrete suite witnesses are now
auditable. These are separate stages, with exact symbols, source regions and
dependency paths in the audit.

Consumer test bodies were not executed in this reproduction. Candidate counts
and debug analysis timings do not establish consumer CI execution savings. The
consumer lifecycle, source policy, tier projection and runner configuration are
unchanged; CoC #298 remains separate. The bounded tool contracts and explained
conservative disposition satisfy this ticket's investigation scope without
granting unsupported consumer isolation.

## Validation

The initial full serial suite passed all 832 tests on Xcode 27.3 / Swift 6.4.4.
All eight Python commands in the CI workflow pass (the packaged-release smoke
case is skipped without a distribution argument). Full, helper and import-scope
diagnostic reports are identical across five fresh processes.

The real CAS compiler fixture recovers runtime imports even when an unsupported
macro plugin disables helper proofs. Changed settings, missing CAS data and a
partial seal beside unsealed disk maps retain unavailable inventories. Existing
host-ownership controls independently preserve the app-hosted boundary.
The mixed-build regression checks both graph formats: full binding evidence
preserves sealed disk imports after the original map is removed, while a reduced
CAS seal cannot adopt a neighboring disk map.

`compiledTestingRuntimeCallbacks` compiles 21 scenarios with the installed Swift
Testing macros and independently captures linked inventory. Positive cases cover
recursive/nested traits, distinct providers, guarded forwarding, cleanup on both
exits, case-scoped providers and scalar-array arguments. Negative cases cover
opaque/stateful/escaping/repeated/conditional callbacks, TaskLocal, owned payloads,
custom collections, shadow scalar types, effectful providers and linked profiling
initializers. Both graph formats preserve the same selections and genuine helper
consumers. Removing or changing individual flow, argument, body, slot and witness
facts restores fallback. App-hosted ownership is checked separately. A direct
control additionally rejects loops, callback aliases and skipped error paths.
The documented-suite control verifies that scalar-array iteration can close while
another suite's unsupported trait still retains process-wide discovery fallback.

The native retained-build fixture uses guarded forwarding, deferred cleanup and
a parameterized scalar-array test:

```sh
python3 Scripts/xcode_retained_archive_test.py --testing-runtime \
  --tool .build/debug/swift-test-impact --baseline-tool /path/to/9c7648f-tool \
  --destination 'platform=iOS Simulator,id=SIMULATOR_UUID' \
  --output /tmp/testing-116-native.json --keep-work
```

It captures one head, compares both tools on that graph, verifies products,
executes exact selected IDs from compact and JSON archives, and rejects corrupt
report/completion inputs before runner invocation.

The [native integration ledger](SwiftTesting116Integration.json) records one head
build on Xcode 27.3 / iOS Simulator 26.2. Against that same captured graph,
`9c7648f` selects `UnitTests/Other/two()` and `UnitTests/Scoped/one(_:)`.
The new tool selects and executes exactly `UnitTests/Other/two()` in both
formats, with no runtime-trait diagnostic. Product verification, scoped queries,
review and corruption rejection pass. The audit CLI produces identical reports
from both formats, with all six reported runtime roots supported. The real
callback dependency remains covered by the compiler controls above.

The initial native execution was interrupted by restarting the temporary fixture
simulator. Both final executions resumed from the existing captured build;
there was no second capture. The ledger preserves that interruption and does not
invent an overall capture time. The temporary fixture device was removed after
both executions passed. These fixture results do not claim execution savings for
the consumer.
