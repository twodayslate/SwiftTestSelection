# Swift Testing selection accuracy

The hostless closed-module contract now distinguishes stateful per-case effects
from eager registration and process startup. For a change outside the unchanged
closed module universe, the declared ownership contract can bound case-effect
uncertainty without claiming that the callback is pure. Complete linked startup
and explicit hostless process roles remain required. This does not grant a
contract to hosted or UI targets, remove direct dependency edges, or isolate
features inside one module.

SDK Testing synthesis is authenticated against the captured macro-origin seal
and unchanged historical sites, imports and declaration structure. A same-named
project macro, unknown plugin, stale origin seal or unsupported attribute retains
the historical-expansion failure. The native origin producer has independent
positive, archive and rejection checks.

The compiled Git fixture executes its stateful Testing scope and checks its
counter, builds only head SIL, and uses actual linked native registrations.
Capture build seals in this fixture are explicit test doubles. Four combinations
of function/stored-initializer edits and legacy/scoped Testing entries verify
unrelated process exclusions. Missing/old linked inventories, unknown eager
roots, missing lifecycle/entry roots, wrong process roles, macro-origin changes,
explicit cross-module references, changed policy/build inputs and stale Git
evidence retain selection. An entry-only edit is recompiled; empty comparisons
remain empty. The broader targeted matrix passed 27 test functions in 39.046
seconds. These checks do not establish exact selection for ChainOfCustody or
provide a CI timing benchmark; fresh consumer capture and exact-set controls
remain necessary.

A runtime proof has separate obligations when checking an ordinary function and
when checking a function that forwards the borrowed test callback. Successful
verification in one context applies only to that context. The traversal cache
now keys completed checks and recursion detection by both symbol and context.
Previously, a callback checked through a forwarding path could be accepted again
through an ordinary reference without checking its different obligations.

The regression control constructs a graph in which a wrapper forwards a callback
and also calls an observer that references that callback as ordinary code. The
old traversal accepts the wrapper even though the observer fails its independent
check. The new traversal rejects the wrapper. Removing the observer's unsupported
reference restores acceptance. This control covers direct, compact archive and
JSON graphs. It demonstrates a proof-checking defect. No missed consumer test
has been attributed to it.

The runtime audit follows both contexts separately and reports the exact path
and the expected `scope` value on each effect. A checked TaskLocal wrapper
continues at its borrowed callback. Its already verified storage and lifetime
operations do not become spurious missing-body diagnostics.

`compiledTestingRuntimeCallbacks` also checks exact execution IDs from fresh
compiler output and the independently linked registration inventory. Each
selection runs against both compact and JSON graph representations.

| Change | Expected selection |
| --- | --- |
| Edit the body of `Other.two` with supported trait effects | `UI/Other/two()` |
| Edit `hook`, called by the lifecycle of only `Scoped` | Only the scoped test |
| Edit `hook` when both suites apply the trait | Both tests |
| Edit a test with unmodeled linked startup or eager effects | Keep process fallback coverage |
| Edit `hook` with unsupported deferred effects | Keep the affected suite's fallback and any independently proven paths |
| Empty comparison | None |
| Comments with unchanged executable syntax | None |
| `AGENTS.md` and another Markdown file, with matching exclusions | None |
| Missing or incompatible runtime proof, witness or argument evidence | Keep conservative coverage |

The scoped entry is `UI/Scoped/one()`, `UI/Scoped/Inner/one()` for the nested
suite and `UI/Scoped/one(_:)` for parameterized cases. The shared control binds
the same trait to `Other` and `Scoped`. Its helper edit must preserve both
compiler paths. The focused control must preserve its actual path and exclude
the unrelated suite. Documentation skipping requires the same policy at both
revisions. An empty selection is asserted explicitly.

The existing controls cover callback escape, conditional and repeated invocation,
shared state, opaque callees, reference lifetimes, unsupported argument iteration,
SDK shadowing, missing witnesses and coverage instrumentation. They continue to
retain the corresponding uncertainty. These checks make no CI timing claim.

Run the focused checks with the selected Xcode toolchain.

```sh
swift test --jobs 4 --filter \
  'runtimeProofDoesNotReuseScopeEvidence|compiledTestingRuntimeCallbacks|capturedScalarTaskLocalContract|compiledScalarTaskLocal'
```

The native acceptance script can also run without an older baseline binary.
It captures one head build with build-time SIL, compares compact and JSON
selection and independent scopes, verifies retained products, and confirms the
exact selected method executes from those products. Corrupt reports and
completion seals must be rejected before the runner is invoked. Supply a
dedicated Simulator destination.

```sh
python3 Scripts/xcode_retained_archive_test.py \
  --tool .build/debug/swift-test-impact \
  --destination 'platform=iOS Simulator,id=YOUR-SIMULATOR-UUID' \
  --testing-runtime --output /tmp/swift-testing-accuracy.json
```

`--baseline-tool` remains available for a comparison with a binary from before
runtime proof support. A current parent binary already supports the positive
fixture and cannot serve as that historical negative control.

The consumer still needs evidence for its actual persistence scope, transitive
writers, linked initializers and package loader calls. Complete UI mapping
coverage does not establish those runtime facts. A change to a shared lifecycle
can also have genuine compiler paths to every UI test. The new proof check
preserves those paths and grants no new runtime exemptions.

[Exact dependency selection](ExactDependencySelection.md) adds an independently
reviewed expected-set gate to mapping review. It distinguishes extra from missing
IDs and fails unresolved or stale comparisons without changing their candidates.

## Native UI process ownership

The runtime inventory now includes native UI targets instead of silently
omitting them. It resolves `TEST_TARGET_NAME` against one application target's
captured build settings, not its product or Swift module name. The runner's
project modules and the application-under-test modules have separate process
roles and transitive import closures. An app-hosted unit bundle retains one
process containing both its test and application modules. Hostless bundles
retain a distinct hostless role. The existing `hosts` field is the union of
project roots, not a claim that separate UI processes share memory.

Missing, ambiguous, non-application or conflicting UI owners and missing compiler
inventories remain target-scoped failures. Unknown target names remain global
failures because they cannot safely be attributed. Both graph archive formats
preserve the roles; legacy graphs leave roles unknown. The public runtime audit
reports each process closure and identifies unsupported UI runner/application
startup explicitly.

This fixes missing ownership evidence. It does not verify the generated runner,
application startup, loaded plug-ins, per-launch environment, callbacks or
cross-process effects. Native UI targets still cannot use the hostless discovery
proof or the non-UI closed-module boundary. Selection and runtime uncertainty
remain conservative until those separate contracts are implemented and verified.

`UIProcessInventoryTests` covers separate processes, app-hosted ownership,
archive/legacy behavior and ten rejected configuration variants in both settings
orders. Existing runtime-boundary controls retain their outcomes.
