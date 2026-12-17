# Bounded Swift Testing runtime evidence (#116)

Custom traits no longer require runtime uncertainty when fresh compiler evidence
accounts for their construction and every runtime witness. This is a bounded
contract, not a promise that arbitrary Swift Testing traits can be isolated.

The factory proof accounts for every existential array slot, including repeated
traits. Producers must construct trivial values without state access, dynamic
dispatch, unknown callees or destruction. Witness binding requires the complete
`Trait` requirements and the suite's recursion getter. Scoping follows the actual
associated provider conformance, which can differ from the trait itself.

Supported callbacks use a small positive SIL instruction contract and direct,
recursively checked callees. A supported scope invokes the borrowed test callback
exactly once, or forwards it unchanged through its concrete witness. Both normal
and throwing paths must have the expected compiler control-flow shape. Callback
escape, conditional/repeated invocation, arbitrary task-local scopes, global
state, opaque calls and owned payload cleanup retain uncertainty. Parameterized
argument iteration retains its separate fallback.

This evidence does not close an app-hosted process inventory or waive discovery
initializers. In particular, coverage instrumentation can leave an unmodeled
linked initializer even when all trait callbacks have supported bodies. The
analyzer keeps that independent discovery fallback. Native UI runner and hosted
ownership contracts are unchanged.

Known witness and helper dependency edges remain attached to genuine consumers.
The bounded proof changes uncertainty decisions, rather than deleting those
edges. Compact and JSON graphs retain versioned body, slot and witness evidence.
Missing, conflicting, incomplete or unknown-version evidence remains conservative.

## Validation

The release regression selection passes 36 tests, including parameterized cases:

```sh
swift test -c release --jobs 4 --filter \
  'compiledTestingRuntimeCallbacks|compiledSwiftTestingUIEntries|compiledComment|sharedReportEvidence|graphArchive|Discovery|discovery|runtimeBoundary|RuntimeBoundary'
```

Four additional release tests pass for complete graph archive round trips,
legacy JSON cache reads, deferred suite conditions, and suite argument scope.

`compiledTestingRuntimeCallbacks` compiles 14 scenarios with the installed Swift
Testing macros and captures the linked inventory independently. Positive controls
cover recursive and nested suites, direct scope invocation, and a distinct scope
provider. Negative controls cover state, opaque code, callback escape, repeated
and conditional invocation, task-local scopes, parameterized arguments, eager
effects, reference payloads and coverage initializers. Every scenario checks both
graph representations. Supported controls also remove individual evidence fields
and witnesses, change the proof version, and shadow an SDK default; each must
restore fallback. A separate assertion verifies that test-only ownership cannot
be assigned to an app-hosted bundle.

The native integration control is available through:

```sh
python3 Scripts/xcode_retained_archive_test.py \
  --tool .build/release/swift-test-impact \
  --baseline-tool /path/to/pre-runtime-proof/swift-test-impact \
  --testing-runtime --destination 'platform=iOS Simulator,id=SIMULATOR_UUID' \
  --output /tmp/testing-runtime-integration.json --keep-work
```

It builds one hostless head with coverage disabled, compares old and new tools
against the same graph, verifies retained products, and checks the exact native
execution signatures through archived reports from compact and JSON graphs.
The ordinary integration mode continues to use the app-hosted XCTest fixture.

The [native integration ledger](SwiftTestingRuntimeIntegration.json) records the
December 17 run on Xcode 27.3 and iOS Simulator 26.2. The pre-change binary
(`8902222`, production code shared with parent #127) selects
`UnitTests/Other/two()` and `UnitTests/Scoped/one()`. This change selects and
executes exactly `UnitTests/Other/two()` from both graph formats. Capture takes
42.915 seconds and occurs once. Saved queries do not rebuild. The ledger includes
tool hashes, exact IDs, scope evidence, verification and execution timings.
Corrupt reports and completion-bound graphs are rejected before runner invocation.

## Remaining consumer boundary

ChainOfCustody's real UI automation cleanup, orientation cleanup and isolated
persistence scopes execute application, task-local and filesystem effects.
Those callbacks require additional effect contracts. Their runtime guarantees
are not replaced with pure fixtures or weakened to obtain smaller counts.
Unsupported callbacks retain the existing runtime-trait explanation, and unknown
discovery code retains the discovery-effects explanation. This bounded support
does not by itself close the broader consumer request in #116.
