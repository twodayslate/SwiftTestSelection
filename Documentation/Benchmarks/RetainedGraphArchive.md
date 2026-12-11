# Compact retained graph output (#119)

Retained builds now write the existing `GraphArchive` representation to
`head-graph.json`. The filename, artifact identity, source/toolchain context,
completion schema and retained execution API stay the same. Completion hashes
the actual compact file and is still published after the graph. The reader
continues accepting completed JSON bundles. No graph cache or base compiler
build is introduced.

`graph --head-graph FILE --format json --output COPY` exports either representation
through the same decoder and validates retained completion first. Export refuses
to overwrite graph inputs, completion markers or retained build files, including
aliases and hard links. The repository's Python integration readers use this
command instead of assuming that the historical filename contains JSON.

## Inputs and measurement method

The real input is a preserved completed ChainOfCustody #383 capture at head
`3854a12328651d5b3ae8e6adba9453e029f50a8e`, compared with base
`fad070dd9e3d1a2e859b1bb4afdc38f16f392706`. Its original JSON is 528,899,503
bytes, sealed by SHA-256
`84eda059ca19a28d0e111ebee583d2061663ac5b402c57488d20fd420b58b730`.
This is a different preserved graph from the 1.25 GB graph reported in #119.
The benchmark re-encodes the same decoded graph in both formats; it performs no
consumer compilation or compiler replay.

The generated inventories contain 10,000 and 100,000 functions, ten modules,
100 repeated source paths, eight outgoing edges per function, explicit compiler
references and receiver/caller-location evidence. They are scaling controls,
not models of total CI work.

Each encoding, decoding and file-hashing operation runs three times in separate
release test processes. Encoding excludes input loading, output writing and the
subsequent parity check. Decoding excludes file reading. Compact encoding and
decoding include the archive's internal checksum; file hashing measures the
additional completion-manifest SHA-256. Process peak RSS includes preceding
setup in that process and is not an allocation attribution to the timed operation.
The separate total event includes setup, IO and parity validation. Measurements
come from a shared local Mac and are not controlled CI speedup estimates.

Measurements used an Apple M5 with 32 GB RAM, Xcode 27.2 (27B52) and Apple
Swift 6.4.2. The real graph contains 144,023 functions and 2,216 test IDs.
The following times and RSS values are medians of three processes per operation.

| Workload | Format | Bytes | Encode, s | Decode, s | Hash, s |
| --- | --- | ---: | ---: | ---: | ---: |
| Real consumer | JSON | 528,899,503 | 8.600 | 8.455 | 0.213 |
| Real consumer | Compact | 330,093,795 | 10.956 | 6.607 | 0.128 |
| Generated 10,000 | JSON | 5,953,909 | 0.112 | 0.117 | 0.002 |
| Generated 10,000 | Compact | 3,539,707 | 0.059 | 0.036 | 0.002 |
| Generated 100,000 | JSON | 61,735,913 | 1.420 | 1.813 | 0.030 |
| Generated 100,000 | Compact | 36,261,033 | 1.039 | 0.474 | 0.015 |

| Workload | Format | Encode peak RSS, MiB | Decode peak RSS, MiB | Hash peak RSS, MiB |
| --- | --- | ---: | ---: | ---: |
| Real consumer | JSON | 2,656.9 | 1,906.2 | 49.9 |
| Real consumer | Compact | 2,063.8 | 1,513.2 | 48.9 |
| Generated 10,000 | JSON | 91.9 | 99.9 | 48.9 |
| Generated 10,000 | Compact | 79.6 | 77.5 | 49.0 |
| Generated 100,000 | JSON | 528.0 | 546.5 | 50.0 |
| Generated 100,000 | Compact | 378.5 | 408.7 | 48.8 |

The real archive is 37.6% smaller. Its median encoding time is higher than JSON,
while decoding, file hashing and process peak RSS are lower in these samples.
Generated graphs show lower encoding times too; this does not establish a
real-consumer publication speedup.

Every encoding checks the complete decoded function dictionary (all node evidence
and exact region ordering), test-root sets, test IDs and artifact identity.
An additional full JSON export comparison covers every decoded field/value,
including all 445 source snapshots and retained context. Its recursive digest
compares arrays as multisets to accommodate Codable sets; exact function and
region ordering is checked separately by the Swift benchmark above.
The accompanying CLI replays compare complete primary and independent-scope
reports across both formats, excluding measurements and the representation's
file path. Retained product verification uses the original captured products.

The real CLI replay selected the identical 2,216 tests and reproduced the complete
primary and independent-scope reports in both formats. The old capture checkout's
Git object alternate had been removed; these queries used an isolated clone with
the exact original base/head commits and source bytes. No retained input or
consumer source was modified.

| Real retained CLI query, single sample | JSON | Compact |
| --- | ---: | ---: |
| Primary + independent-scope selection, seconds | 98.764 | 99.044 |
| `verify-build`, seconds | 10.162 | 11.440 |
| Selection process peak RSS, MiB | 1,969.2 | 1,555.3 |
| Verification process peak RSS, MiB | 2,099.4 | 1,501.8 |

Selection includes loading, scope analysis and report output; verification
includes loading, product hashing and toolchain/runtime checks. These samples
show no end-to-end speedup. They must not be treated as isolated encoding or
decoding measurements.

[Machine-readable observations](RetainedGraphArchive.json.gz) contain all 54
operation samples, operation/total events, workload inventories, exact selected
IDs per scope, report hashes, graph parity hashes, fresh execution results and
source/toolchain identities. Raw consumer source, graph contents and large
selection reports are excluded.

## Fresh retained execution control

`Scripts/xcode_retained_archive_test.py` captures one fresh head build with
build-time SIL and strict mappings. It compares compact and JSON bundles from
that identical graph, including primary selection, two independent scopes,
mapping review, primary/scope `verify-build`, and actual `test-without-building`.
The exact primary filters are:

- `CheckoutUITests/SharingUITests/testShareSheet()`
- `UnitTests/ProductionTests/testSharing()`

The UI scope contains only the first method; the unit scope contains only the
second. Both formats execute the same two methods. Damaged graph bytes must fail
before invoking the runner. Scope identity, diagnostics, explanations, contract
decisions and mapping-review evidence are compared; timing telemetry is excluded.
Result-bundle summaries and target-qualified executed IDs confirm two passes,
zero failures and zero skips for each representation.

| Fresh fixture measurement | JSON | Compact |
| --- | ---: | ---: |
| Graph bytes | 376,560 | 291,782 |
| Saved primary + two-scope selection, seconds | 0.877 | 0.859 |
| Three `verify-build` calls combined, seconds | 2.439 | 2.170 |
| Retained execution, seconds | 12.998 | 13.017 |

These are single shared-machine observations, in compact-then-JSON order. The
fixture's JSON is the inspection export; the archive microbenchmark uses the
former publisher's default `JSONEncoder`. The
fresh capture took 128.777 seconds, including 100.314 seconds building and 1.475
seconds in `retainBuild`; the latter includes other publication work. No JSON
baseline compilation is charged or credited to the representation change.

The Swift retained-bundle regression separately covers legacy JSON, exact compact
completion hashing, receiver/compiler/state/discovery evidence, corrupt and
truncated data, interrupted publication and missing completion. CLI controls
cover invalid schemas, payload corruption even with an updated outer checksum,
and rejected exports before any Xcode invocation. Existing receiver-call-site
controls exercise crossed, missing, partial, unknown and legacy location evidence
through both archive formats.

The release regression run passed 37 selected Swift tests, including parameterized
negative controls. The retained-bundle/benchmark build gate separately passed
five tests (the benchmark is an opt-in no-op without configuration). Saved-graph,
Xcode-argument, failed/cancelled-retention, mapping-maintenance and inline-mapping
CLI regressions passed. The full Swift suite remains the PR CI check.

## Reproduction

Build the release test bundle, then run the opt-in benchmark with a config file:

```sh
swift test -c release --filter retainedGraphEncodingBenchmark
IMPACT_RETAINED_GRAPH_BENCHMARK=/absolute/path/config.json \
  swift test -c release --skip-build --filter retainedGraphEncodingBenchmark
```

For generated compact encoding, use an existing output directory:

```json
{"operation":"compact","nodes":"100000","artifact":"/absolute/output/graph.bin","output":"/absolute/output/metrics.json"}
```

For real graphs, replace `nodes` with `input` pointing at the original completed
`head-graph.json`. Use `operation: "json"` for the JSON comparison. For `decode`
or `hash`, set `input` to the encoded file and omit `nodes`/`artifact`. Run each
config serially in a separate process. The metrics include operation/total time,
analyzer CPU and process peak RSS.

```sh
python3 Scripts/xcode_saved_graph_cli_test.py --tool .build/release/swift-test-impact
python3 Scripts/xcode_retained_archive_test.py \
  --tool /absolute/path/swift-test-impact \
  --destination 'platform=iOS Simulator,id=SIMULATOR_UUID' \
  --output /absolute/path/retained-archive.json
```

These measurements cover graph representation and retained queries. They do not
establish compilation savings, smaller test selections or whole-CI wall time.
