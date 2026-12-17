# December consumer validation follow-up

This follow-up validates the supported changes merged in #126 for #120, #123
and #118. It keeps the custom Swift Testing runtime and stateful predicate
boundaries in #116 and #124 conservative.

## Reproduction identity

The consumer head is ChainOfCustody
`5722e484ff35df79d38b2c9f5c001847c84ba83b`, the exact head recorded in #120.
Reverse-applying the complete binary diff of consumer squash commit
`a17e02ac` (#423), without fuzzy context, creates comparison tree
`d8d45d7cbbd192f658167187618ab41b98294ce3`. The local parentless base commit
is `bd4fae40bccf8afb4974644ef76fe60e67fd2ef8`. Recreate it from that patch;
it is not an upstream consumer revision. Compare these explicit revisions
without `--merge-base`.

The independent `regression-support` scope contains only
`ChainOfCustodyUITests/XCUIElement+Waiting.swift`, with no excluded entries.
The primary comparison also includes #423's production and hosted-test edits.
Both modes build this recorded head afresh. The counterfactual base is
source-only; no base compiler graph or base products are used.

Both captures use Xcode 27.3 (27C47), Swift 6.4.4, arm64 and iOS Simulator
26.2. They build the complete `ChainOfCustody` plan with strict mappings,
`ONLY_ACTIVE_ARCH=YES`, `ARCHS=arm64`, `COMPILER_INDEX_STORE_ENABLE=NO` and
`-skipMacroValidation`. Compilation caching is YES or NO respectively. Each
retained directory owns its own head build, source export and SIL capture.
Both final captures use the release tool built from merged `8902222`.
An initial cache-enabled attempt used a stale debug binary and was canceled;
it is excluded from the validation and timing evidence. No graph or selection
from that attempt is adopted. Capture timings are observations under competing
host compilation, not a calibrated build-cache performance comparison.

## Nil-object consumer result (#120)

The actual `waitForValue` helper has version 8 SDK syntax evidence with no
body blocker. All 27 compiled positive/negative helper cases pass. A replay
that changes only this helper's proof to a conservative rejection preserves
the captured compiler graph, source fingerprints and all other uncertainty.
The supported replay exactly matches the public CLI report's selected IDs,
diagnostic messages and scope IDs.

| Same disk-map head graph | Primary selected | Helper-only scope selected | Primary positive | Scoped positive |
| --- | ---: | ---: | ---: | ---: |
| Nil proof disabled (validation control) | 2,916 | 2,916 | 157 | 156 |
| Nil proof supported | 2,916 | 2,916 | 157 | 156 |

The control reports `Nil-object proof disabled for validation control`.
The supported replay advances to `Incomplete test or lifecycle bindings`.
The global helper-isolation gate checks every test's bindings. This graph
has runtime/discovery diagnostics on 1,580 Core and 653 hosted entries;
none of these binding diagnostics belongs to the 406 XCTest UI entries.
This is existing Swift Testing uncertainty, not evidence that those tests
are safe to omit. The analyzer retains it.

Consequently **#120 is implemented but remains consumer-blocked**. No
smaller execution set or CI saving is demonstrated. Closing it as a full
consumer precision fix would overstate this validation. The independent
binding/runtime work must be resolved or safely scoped before claiming that
outcome. This control is an ablation, not a historical-binary execution.

The disk-map capture has empty graph and SIL extraction diagnostics, complete
406/406 UI mappings, and successful retained verification for both primary
and scoped archived reports. No consumer test body was executed by these
selection/verification queries; native archive execution is checked separately
in the fixture below.

## CAS import-map consumer result (#123)

The cache-enabled capture completes with 51 authenticated CAS import maps
and 788 authenticated CAS outputs, including the Sharing2 dependency. The
helper binding build succeeds. All 51 imported-module inventories exactly
match the disk-map capture. Both primary and independent helper-scope reports
preserve the exact selected and positive test IDs, and both retain the same
SDK helper rejection. Capture wall times were 795.034 seconds (disk maps)
and 638.575 seconds (CAS); these are not controlled performance samples.

Public retained verification passes for both archived reports in each mode.
Removing this capture's CAS store causes verification to reject it with
`Missing or redirected compiler CAS`; restoring the store restores success.
An altered report is rejected with `Report archive checksum mismatch`.
No consumer test body is executed during these checks.

This validates the original #123 CAS import-map capture and verification
failure. It does **not** establish complete diagnostic parity. The disk-map
primary report additionally contains `attached_macro_inputs` for three
changed production/hosted sources; the CAS report does not. Their primary
explanation digests consequently differ. The independent helper scope has
identical diagnostic counts and explanation digests. Disk-map macro evidence
contains an empty declaration inventory; CAS macro evidence is absent.
The origin of this difference is unresolved, and neither is evidence of a
complete macro proof. Existing runtime uncertainty keeps all 2,916 tests
selected in both modes. Keep the macro-evidence discrepancy open separately
before claiming stronger cross-mode evidence equivalence.

[The compressed consumer ledger](DecemberConsumerValidation.json.gz) retains
exact IDs, inventories, phase timings, proof-ablation summaries, binary
identities, commands, verification outcomes and negative controls. Its
`retainedRoot` records the local directories containing the original graphs,
reports, source exports, compiler captures and products. Decompress with
`gzip -dc Documentation/DecemberConsumerValidation.json.gz`.

## Report archive execution

`Scripts/xcode_retained_archive_test.py` now produces archived reports from
saved selections and passes them through public `verify-build` and `run`.
One head build supplies compact and JSON graph representations, each with
independent unit/UI scopes. Both representations executed exactly:

- `CheckoutUITests/SharingUITests/testShareSheet()`
- `UnitTests/ProductionTests/testSharing()`

[The integration ledger](DecemberArchiveIntegration.json) records the checks.
The result bundles contain exactly these two passed cases, with no skips or
failures. Truncated report payloads and corrupted completion-bound graphs
are rejected before a runner invocation. Saved selection, scope reports,
mapping review and retained verification preserve their expected evidence.
No saved-query execution builds or extracts a second compiler graph.

## Report codec results (#118)

Three release samples per codec, seconds (medians). JSON bytes below use
canonical compact JSON, so the archive comparison does not rely on indentation.
The real input was 1,166,321,718 bytes before canonicalization.

| Input | JSON bytes | Archive bytes | JSON encode | Archive encode | JSON decode | Archive decode |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Generated 64, two scopes | 1,446,145 | 142,428 | 0.003 | 0.005 | 0.010 | 0.002 |
| Generated 256, two scopes | 22,160,512 | 568,815 | 0.030 | 0.066 | 0.127 | 0.006 |
| Generated 1,024, two scopes | 353,252,443 | 2,276,370 | 0.459 | 0.972 | 2.009 | 0.024 |
| Consumer 3,142, no nested scopes | 1,015,015,284 | 252,077,388 | 2.910 | 3.874 | 3.073 | 2.204 |

Consumer peak RSS, GiB, median (range), measured in separate processes:

| Operation | JSON | Archive |
| --- | ---: | ---: |
| Encode | 5.715 (4.656–5.716) | 4.650 (3.478–4.716) |
| Decode | 3.879 (3.827–3.879) | 1.605 (1.319–1.726) |

The archive reduces canonical report bytes by 75.2%. Encoding is slower:
the three archive samples span 3.608–8.393 seconds, versus 2.637–3.213
seconds for JSON. These measurements support a size/memory tradeoff, not an
end-to-end CI speedup. Host load varied; the raw ledger records each sample.
Outer process wall time can include SwiftPM lock queueing; codec intervals
exclude that wait. File loading and writing have separate measurements.

[Measurements and exact canonical parity digests](DecemberReportBenchmarks.json)
retain every sample. The real resolved report's canonical SHA-256 is
`688031fd16ef2ae6db4c8621352b5d41dd5b78cfd6b4a2259dbc89bbf7ad3a43`
for both representations. The original #118 report remains unavailable;
these results do not relabel the newer input as that historical artifact.

## Reproducing codec measurements

```sh
swift test -c release --filter sharedReportEvidence
python3 Scripts/report_archive_benchmark.py --input /path/to/impact.json \
  --output /tmp/report-archive-benchmark
```

The driver creates scaling fixtures with 64, 256 and 1,024 entries and two
additional independent scopes. Each codec runs in a separate process, three
times per input. Logs retain load averages, input/output bytes, file-loading,
decoding, encoding and writing times, process wall time and peak RSS.
Generation time is recorded for synthetic fixtures only. RSS includes the
test runner, input bytes, decoded report and codec buffers; it is not an
allocation attributed solely to serialization.

The real benchmark input is the preserved December 16 integration report,
not a new execution of that consumer and not the unavailable original
1,330,751,981-byte #118 report. Full canonical JSON resolved from the archive
must have the same SHA-256 as canonical JSON from the input. This compares
all metadata, diagnostics, explanations, classifications, IDs and scopes.
The versioned archive is opt-in; existing JSON consumers retain their format.

The archive unit controls also cover distinct UTF-8 spellings that Swift
considers canonically equivalent, missing and extra references, missing
string/region tables, nonempty placeholders and invalid reason cardinality.
Their checksums are recomputed so schema rejection is exercised independently
of payload corruption detection.

## Validation performed

The release build and focused release tests pass: shared report evidence,
archive schema/UTF-8 controls, live SDK CAS import capture, and all 27 compiled
SDK helper boundary cases. The opt-in consumer replay passes against the
actual retained disk-map report; both graph summaries and four retained
report verifications complete successfully. The native fixture integration
passes for compact and JSON graphs using archived reports. Python syntax
checks and `git diff --check` pass. This is targeted validation, not a claim
that the repository's entire test suite was rerun.
