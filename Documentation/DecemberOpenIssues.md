# December 2026 selection checks

See [the consumer and archive validation follow-up](DecemberValidationFollowup.md)
for subsequent #120, #123 and #118 checks.

Tests used Xcode 27.3 and Swift 6.4.4 on arm64. Counts below are selection
candidates. The comparisons do not measure test execution or CI savings.

## Swift Testing discovery (#116)

A suite whose only applied traits are compiler-generated Testing comments
can use the metadata proof. Each slot must come from an SDK comment constructor,
with modeled eager construction, a bound metatype and no deferred callbacks or
project witnesses. Independent process discovery effects still apply. The
compiled control places a documented suite alongside a custom recursive trait
and a parameterized member. The ordinary member keeps process uncertainty.
The other two also keep their trait and iteration diagnostics respectively.

The consumer's `IsolatedCloudPersistence.provideScope` creates a directory,
supplies a task-local storage scope, executes an async callback and cleans
up files and defaults. A factory reference cannot establish that all writers
observe that scope or finish before cleanup. A recursive UI automation trait
also needs process and app isolation evidence. Neither gets an exemption.
No new generic collection iteration or app-hosted runtime contract is assumed.

I replayed the December 16 ChainOfCustody assertion-message control using
the existing exported head graph, strict mappings and its original scope.
The explicit base was `e1aac7a1c047d8633a6696868cce444222855548` and the
head was `196ddca7ff75cc004d1e78b72d63a48da1a7233e`. Both versions selected
2,866 of 3,142 entries and zero in regression-support. The 2,525
`head_only_unresolved_test` diagnostics and one `swift_testing_discovery_effects`
diagnostic matched exactly, as did the explanations. The original products
were unavailable for reverification. [Exact IDs before and after](Issue116Replay.json.gz)
are gzip-compressed JSON. This replay does not recreate the older #380 or #383 builds.

## Shared evidence (#118)

Use `--format archive` for selection. The wire prefix is `STIREPORT1` followed
by LF and 64 ASCII hex SHA-256 characters covering the remaining UTF-8 JSON
payload. It contains report metadata, ordered lists and regions, and a
reference stream in the traversal order of `ImpactReportArchive.visit`.
Changing the traversal requires another format version. The decoder checks
the checksum, table bounds, placeholders, reason cardinality and exhaustion
of references. Keep an independent digest for the entire file to detect
substitution. Existing JSON readers and the default output are unchanged.

Single debug runs, seconds, with no compiler work in the codec benchmark.

| Input | JSON bytes | Archive bytes | JSON encode | Archive encode | JSON decode | Archive decode |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Generated, 256 IDs and two additional scopes | 24,131,200 | 568,815 | 0.076 | 0.220 | 0.354 | 0.016 |
| December 16 integration report, 3,142 candidates | 1,166,321,718 | 252,077,388 | 2.719 | 28.132 | 5.563 | 2.845 |

The generated fixture took 0.002 s to construct. The real input was an
existing report with independently allocated arrays after JSON decoding.
Its capture recorded extraction at 559.22 s, retention at 124.82 s, base
syntax at 17.01 s and selection at 34.92 s. Those are original phase
measurements, not a new end-to-end capture. The 42.02 s round-trip test
peaked at 6,785,024,000 resident bytes across both codecs and the equality
check. It used sorted pretty JSON for the real input and sorted compact JSON
for the generated one. Both compared complete re-encoded reports, including
IDs and scopes. The archive cost more encoding time in these debug runs.
The original 1,330,751,981-byte report from #118 was unavailable.

Reproduce with `swift test --filter sharedReportEvidence` and
`IMPACT_REPORT_BENCHMARK=/path/to/impact.json /usr/bin/time -l swift test --filter retainedReportBenchmark`.
The selector now also shares immutable changed-symbol and region lists
until the change set changes, and reuses the full inventory and repeated
classification arrays. The existing-report benchmark excludes those
generation improvements.

## Nil objects and geometry scratch (#120 and #124)

The compiled SDK helper test changes both object arguments from self to nil.
Only a named predicate with two ignored parameters and a supported query
can accept nil. Format predicates, used parameters, mutation, escaping and
missing compiler evidence retain fallback. In the three-entry control, the
positive primary and helper-file scope both select
`UI/Sharing/testAnother()` and `UI/Sharing/testChange()`. The rejected
controls also include `UI/Notes/testUnrelated()`. These controls are local
fixtures. The original #423 and #420 consumer captures were unavailable.

For the settling predicate, the installed iPhoneSimulator XCTest header
`XCTNSPredicateExpectation.h` limits its documented main-actor guarantee
to Swift asynchronous fulfillment. The synchronous waiter in #124 has
no corresponding guarantee there. A timeout and a local variable cannot
establish exclusive access or the end of callback lifetime. The analyzer
therefore keeps the callback fallback and names the missing evidence.
When the helper is added, the compiled fixture retains `UI/Suite/testDirect()`,
`UI/Suite/testWrapper()` and `UI/Suite/testUnrelated()`. A separate timeout edit to the existing
helper retains the direct and wrapper callers through compiler edges. No consumer wait
or assertion changed.

## Captured import maps (#123)

Two fresh ImpactDemo captures used the same source change, one head
build apiece, with compilation caching YES and NO. The Sharing UI tests
called the nil-object helper. Both consumed captured SIL for ImpactDemo,
UnitTests and CheckoutUITests with zero compiler replays, empty graph and
SIL diagnostics, identical imported module inventories and successful
`verify-build` with archived reports. The builtin CAS run authenticated
102 distinct cache keys. Validation checked the action result and compared
its primary output to the on-disk compiler input. A different cache layout,
custom plugin, ambiguous frontend jobs or missing outputs cannot provide
this proof. Verification needs the original store. Removing that store
from the fixture or appending a byte to the report independently caused
`verify-build` to reject the request.

Both primary and regression-support selected these same nine IDs. The
fixture's unresolved `@main` declaration inventory independently requires
the broad SDK helper fallback.

```text
CheckoutUITests/InheritedUITests/testInheritedOne()
CheckoutUITests/InheritedUITests/testInheritedTwo()
CheckoutUITests/NotesUITests/testNotes()
CheckoutUITests/SharingUITests/testShareCopy()
CheckoutUITests/SharingUITests/testShareLink()
CheckoutUITests/SharingUITests/testShareSheet()
CheckoutUITests/SharingUITests/testStandalone()
UnitTests/ProductionTests/testNotes()
UnitTests/ProductionTests/testSharing()
```
