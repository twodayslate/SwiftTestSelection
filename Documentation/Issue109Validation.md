# Function-free build-time SIL capture (#109)

The captured primary output can contain Swift declarations and SIL tables
without any function bodies. The validator now parses the Swift declaration
envelope with SwiftSyntax and validates supported witness, default-witness and
vtable structures separately. The existing SIL parser still merges dispatch and
external-witness evidence across every fragment in the module. Macro lookup
continues to use the authenticated source and compiler import evidence.

Canonical stage, Builtin/Swift/SwiftShims imports, complete file mappings and
closed tables remain required. Executable Swift bodies/initializers, malformed
declarations, unsupported SIL definitions and incomplete tables are rejected.
The existing source, primary-coverage, output and product seals are unchanged.
When replay is forbidden, the extraction diagnostic retains the module, complete
fragment path and layout failure.

## Targeted validation

29 targeted Swift tests passed locally with Xcode 27.2, including capture seals,
primary coverage, tampering, replay policy, macro metadata, streamed SIL and
protocol-witness ownership. The new fixtures cover re-export-only,
macro-declaration-only and witness-only output, including generic conditional
conformances, external witnesses and dispatch tables. Negative controls cover
truncated headers/footers/declarations/tables, executable getters and functions,
statements in conditional-compilation branches, initializers, unknown SIL
definitions and malformed table entries.

The optional corpus test also passed for all 60 function-free fragments across
28 modules inventoried from the original consumer capture. The corpus is a JSON
array of objects containing module, original path and captured text; it is local
validation evidence, not a repository dependency.

Run the self-contained new fixtures with:

~~~sh
swift test --jobs 3 --no-parallel --filter functionFree
~~~

## Exact consumer reproduction

Use the analyzer and capture helper from this same checkout. The consumer is
ChainOfCustody PR #297 at its corrected strict-mapping head. Set CONSUMER to
that repository, DESTINATION to an installed iOS 26.2 Simulator, BUNDLE to
a new absolute directory, and REPORT to the output JSON path.

~~~sh
TOOL="$SWIFT_TEST_SELECTION/.build/release/swift-test-impact"

"$TOOL" select \
  --project "$CONSUMER/ChainOfCustody.xcodeproj" \
  --scheme ChainOfCustody --test-plan ChainOfCustody \
  --configuration Debug --destination "$DESTINATION" --strict-mappings \
  --base 116d871fc822d3c5179f4d581b360fb46b95d7b7 \
  --head 591350fe4c6a0b8e6389f003337904aa3426aade --merge-base \
  --head-only --extraction-workers 3 \
  --build-time-sil "$SWIFT_TEST_SELECTION/Scripts/capture-build.py" \
  --retain-build "$BUNDLE" --format json --output "$REPORT" \
  -- -skipMacroValidation ONLY_ACTIVE_ARCH=YES ARCHS=arm64

"$TOOL" verify-build \
  --project "$CONSUMER/ChainOfCustody.xcodeproj" \
  --scheme ChainOfCustody --test-plan ChainOfCustody \
  --configuration Debug --destination "$DESTINATION" --strict-mappings \
  --report "$REPORT" --head-graph "$BUNDLE/head-graph.json" \
  -- -skipMacroValidation ONLY_ACTIVE_ARCH=YES ARCHS=arm64
~~~

The local run additionally passes a version-1 selection-scopes file with an empty
regression-support scope, matching the consumer's original validation query.
An xcodebuild wrapper records each argv list to independently count builds.

## Fresh consumer result

The fresh local run completed successfully and passed retained-product
verification. Its independent audit reconciles the captured module inventory
with the consumption log and analysis events:

| Check | Result |
| --- | --- |
| Head builds | 1 |
| Base compiler builds / compiler replays | 0 / 0 |
| Sealed frontend manifests | 385 |
| Declared / consumed modules | 51 / 51 |
| Compiler extraction failures | 0 (previously 19) |
| Mapped UI tests | 399 |
| Unmapped tests / unmatched selectors / unresolved boundaries | 0 / 0 / 0 |
| Retained completion manifest and product verification | Passed |

The build took 185.58 seconds; selection including capture took 365.28 seconds.
These are local validation timings, not a CI performance benchmark. The analyzer
binary SHA-256 was
7b8cea3cb02c8376ef6611905fe7b468881532bb987ce7ecb7a72672cb82a431.
The capture helper SHA-256 was
ed0eab4657fc82ae5fcebffb00afa82214a9fa33b515545349fe05e10dd555a7.

Evidence is retained locally at /tmp/coc-109-validation-final/: command.json,
selection.log, calls.jsonl, impact.json, verify.json, audit-summary.json and the
head-build directory containing the complete graph, products and raw SIL seal.

The report retains one head_only_incomplete_graph diagnostic for the separate
macro-plugin input-inventory limitation tracked in
[#110](https://github.com/twodayslate/SwiftTestSelection/issues/110). This run
establishes complete SIL extraction; that independent input-evidence limitation
still prevents claiming a fully authenticated graph. Macro/runtime uncertainty
and source/build-input fallbacks remain enabled. The consumer's CI/configuration
diff also requests conservative coverage, so selected-test counts do not isolate
the precision or CI cost of #109.
