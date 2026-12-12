# Helper-symbol membership index (#117)

Binding and formatting review contexts now share an immutable, invocation-local
index of compiler regions. Each entry contains a function identity, start line
and end line, partitioned by exact module and source path. Buckets are sorted by
start line; queries binary-search the lower bound and check end-line containment.
No `FunctionNode` evidence is copied into a per-helper filtered inventory.

Membership preserves the previous predicate exactly: a node's module must match,
and any one of its regions must have the same path, start at or after the helper
start, and end at or before the helper end. Repeated/overlapping regions contribute
one result per original function entry. Distinct entries sharing a symbol ID keep
their multiplicity. Comparisons do not normalize path spelling or assume ordered
line ranges. Results keep the original sorted symbol ordering and explicit empties.

The existing `HelperBindingDigestCache` builds the index lazily and shares it
across review previews and independent scopes. Its structural graph check covers
every `FunctionNode` field before reuse. Queries always consume the current source
units and regions; revisions, source identities, contract decisions and selection
policy are not cached. No persistent graph cache or base compiler graph is added.

## Validation and workloads

The release regression run passed 41 selected tests, including compiler-backed
binding reviews, stale/invalid evidence, formatting reviews and independent scopes,
SDK helper boundaries, raw declaration inventories, and the new membership controls.
The latter compare the original scan with exact boundaries, multiple paths/modules,
overlapping/nested queries, repeated regions, shared functions, duplicate IDs, empty
results and unordered/extreme line ranges. Another 250 generated queries compare
the complete result arrays. Source-region changes and changes to compiler identity,
module, regions or supplemental evidence cannot reuse stale answers. A review
preview/repeated-scope control requires exactly one index construction.

The real input is the preserved completed ChainOfCustody #383 head capture at
`3854a12328651d5b3ae8e6adba9453e029f50a8e`: 144,023 functions, 2,216 test IDs
and 33 distinct captured SDK/private helper units. This is a different preserved
workload from the 2,916-test capture described in #117. Both implementations read
the same compact graph; neither recaptures a consumer graph or builds base
products. The original consumer product files have been removed from disk, so
both binaries must reject verification of that capture with the same empty-product
error. A separate completed nine-test Xcode fixture still has intact products;
its primary and two scoped reports are verified successfully by both binaries.

For the full selector comparison, an isolated Git clone adds a counterfactual base
that substitutes nil predicate objects in `waitForValue`; the captured head retains
its original self objects. The explicit base/head comparison exercises helper review
context creation. It is a source counterfactual against the captured current suite,
not a build or execution of that synthetic base. Two independent scopes cover the
same helper file, with and without an explicit excluded test entry. Baseline and
indexed reports compare every
field except `analysisEvents`, including exact selected IDs, helper-symbol lists,
contract decisions, source/review fingerprints and complete raw inventories.
Mapping review is compared separately. The completed fixture compares its complete
primary/scoped reports, mapping review and three successful retained-product
verifications against the same graph and unchanged products. It selects exactly
`CheckoutUITests/SharingUITests/testShareSheet()` and
`UnitTests/ProductionTests/testSharing()`; the independent scopes each select one.

## Measurement method

The baseline CLI was built from `998705f`, whose production sources match the
`16faa99a694a4c91d39467d607e5f3abe390b961` merge base of this change. The two
release binaries use the same Apple Swift/Xcode toolchain. Full CLI samples run
serially after this task’s compilation and compiler-backed regression tests finish.
Unrelated Xcode jobs were active on the host; no idle-machine claim is made.

The microbenchmark runs three separate release processes per mode/workload,
alternating mode order by repetition. Real queries use all 33 exact helper keys
from the captured source snapshots. Generated inventories have 10,000 or 100,000
functions, ten modules, 200 source paths, repeated/shared regions and 1,000 queries.
Every indexed result is compared with the original union-of-regions scan outside
the measured operation. The runner also checks identical queries, complete sorted
memberships and inventories across all modes and repetitions.

`membership` includes index construction and all queries. Separate `indexBuild`
and `queries` events expose those costs. Graph loading, fixture generation, output
encoding and reference parity are excluded from membership timing; the `total`
event includes setup and parity. RSS is the process high-water mark at the event,
including preceding graph loading, not allocation attribution to the index.
CLI wall time and peak RSS include complete graph loading, Git/source analysis,
report generation/output or retained-product verification. These shared-machine
samples are not controlled whole-CI savings estimates.

## Membership benchmark results

Medians of three samples per mode/workload, in milliseconds. Indexed membership
includes construction and queries; the construction/query columns are independent
medians and need not sum exactly to the membership median.

| Inventory / queries | Original membership | Indexed membership | Index construction | Indexed queries |
| --- | ---: | ---: | ---: | ---: |
| Consumer 144,023 / 33 | 123.333 | 15.929 | 14.432 | 1.629 |
| Generated 10,000 / 1,000 | 154.989 | 1.805 | 1.320 | 0.448 |
| Generated 100,000 / 1,000 | 3,361.922 | 29.912 | 28.937 | 0.945 |

| Membership process peak RSS, MiB | Original | Indexed |
| --- | ---: | ---: |
| Consumer | 1,436.0 | 1,341.8 |
| Generated 10,000 | 62.1 | 63.7 |
| Generated 100,000 | 256.0 | 266.3 |

The real membership operation is 7.7× faster including construction; generated
controls are 86× and 112× faster. Every sorted membership array matches the
reference scan in all 18 processes. Generated process peaks rise by about 1.6 and
10.2 MiB with the index. Real RSS is dominated by graph loading and varies
substantially between processes; its lower indexed median does not establish
lower index allocations. No whole-CI savings follow from these measurements.

[Machine-readable observations](HelperSymbolIndex.json.gz) contain every sample,
exact queries and memberships, complete selected IDs per scope, semantic report
and mapping-review hashes, contract-decision/diagnostic hashes, successful fixture
verification evidence, graph/binary/source identities and toolchain context. The
full consumer reports and raw graph contents are excluded. The semantic comparison
retains array order and excludes only `analysisEvents`.

## Consumer report comparison

Both versions select the identical 2,216 test IDs in the primary report and each
scope. Complete reports and mapping review match after excluding only telemetry.
The intact retained fixture separately passes all six product verifications
(primary plus two scopes in each version), with identical complete evidence.

The consumer source counterfactual changes one helper, while the membership
microbenchmark below queries all 33 captured helpers. A single full CLI sample
per mode records:

| Consumer operation | Original scan | Indexed |
| --- | ---: | ---: |
| Primary + two-scope selection, seconds | 75.671 | 77.688 |
| Primary `helperReviewContext`, seconds | 8.815 | 9.790 |
| First scope `helperReviewContext`, seconds | 1.019 | 1.055 |
| Second scope `helperReviewContext`, seconds | 1.134 | 0.968 |
| Selection process peak RSS, MiB | 1,483.8 | 1,689.9 |
| Mapping review, seconds | 257.156 | 151.559 |
| Mapping review process peak RSS, MiB | 1,845.6 | 1,687.8 |

These observations show no selection speedup. The mapping-review difference is
also subject to shared-machine variance and other work in that command; it is
not an isolated membership measurement. The full context phase includes binding
fingerprints and raw inventories, beyond the membership query changed here.
Missing consumer products prevent successful verification of this large capture;
its matched rejections are not counted as verification passes.

## Reproduction

Build the release test bundle, then run the benchmark serially from the repository:

```sh
swift test -c release --jobs 4 --filter helperSymbolMembershipBenchmark
python3 Scripts/benchmark_helper_symbols.py \
  --graph /absolute/path/to/completed/head-graph.json \
  --helpers /absolute/path/to/helper-keys.json \
  --output /absolute/path/to/new-results-directory
```

The optional helper-key file is a JSON array of exact `SourceUnit.key` values.
Without it, the benchmark uses all captured SDK/private helper units. Omitting
`--graph` runs the generated inventories only. Each sample writes its configuration,
metrics and log; `results.json` retains complete memberships and all operation
events. The benchmark never runs consumer tests or builds consumer products.
