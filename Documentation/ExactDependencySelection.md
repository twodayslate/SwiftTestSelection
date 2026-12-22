# Exact dependency selection

The consumer's requirement is the exact set of tests with genuine dependencies
on a change. A dependent test remains required even when that particular edit
does not make its assertions fail. Compare raw impact selection separately from
Base/Regression execution policy, which can deliberately execute extra coverage.

A complete dependency specification can be the source of truth for dependencies
that the compiler cannot see. Its declarations still need independent review.
Schema validity, complete suite ownership, or agreement with one test run does
not establish that no dependency is missing or unnecessarily broad.

## Exact-set acceptance check

Repository-backed `mapping-review` accepts `--expectations FILE`. It compares
the proposed policy's raw primary result and every independent selection scope
against independently reviewed, exact execution IDs. It reports `falsePositives`
and `falseNegatives` separately. Both lists must be empty. Fallback diagnostics,
full-run reasons, invalid mappings, missing scope reports and changed input
identities prevent a passing accuracy check, including when the IDs happen to
match. An explicitly empty expected set is supported.

Expectations are a test oracle, never selection input. They cannot remove a
candidate, clear an uncertainty, supply missing runtime evidence or authorize
execution. Existing mapping checks and retained-product verification remain
necessary. Do not generate the expected IDs by copying the selector's output.

```sh
swift-test-impact mapping-review --graph retained/head-graph.json \
  --repository /path/to/consumer --base "$comparison_base" \
  --mappings proposed.json --selection-scopes scopes.json \
  --expectations independently-reviewed.json --output accuracy.json
```

A valid check writes the normal review plus `selectionAccuracy`. Exit status 0
means the check passed for this comparison; status 2 means disagreement or
unresolved evidence. Invalid expectation input fails normally. Output may not
overwrite the expectations, mappings, graph or retained inputs.

The required JSON fields are:

```json
{
  "version": 1,
  "baseRevision": "<resolved Git object ID>",
  "headRevision": "<resolved Git object ID>",
  "buildArtifactID": "<captured build identity>",
  "graphDigest": "<SHA-256 of the graph file bytes>",
  "mappingsDigest": "<SHA-256 of the proposed mapping file bytes>",
  "changedFiles": ["UnitTests/ProductionTests.swift"],
  "tests": ["UnitTests/Other/two()"],
  "scopes": [
    {
      "scope": {"name": "support", "paths": [], "excludedTestEntries": []},
      "tests": []
    }
  ],
  "rationale": "Independent review of the changed entry and its consumers."
}
```

Use lowercase hexadecimal object IDs and digests. All test IDs must match the
captured inventory exactly, including parameter labels and parentheses. Declare
every requested scope, even an empty one, with its paths and exclusions. The
digests bind the reviewed inputs; they do not generate or approve their rationale.
A new capture or mapping edit requires a new review of the matching inputs.

## Remaining mapping work for ChainOfCustody

The current consumer's version-1 feature mappings are not yet a complete exact
dependency specification. Their file and suite boundaries can be broader than
individual methods. A parent feature's compiled path can also select its tests
when an explicit leaf feature matches. Additional ownership entries alone cannot
establish that either set is exact.

Its actual `IsolatedCloudPersistence` trait uses a custom scope provider, a
UUID directory, TaskLocal storage, a preferences factory, file-backed writers and
deferred cleanup. The compiler now verifies its case-only identity scope provider. The separate
reviewed-storage contract still covers a narrower storage implementation. UI session cleanup also includes asynchronous predicates and
application launches. Their dependencies must be modeled explicitly without
asserting that process termination erases persistent data. Linked startup and
package loader effects need their own input and callback contracts.

A complete runtime specification needs exact code owners, transitive callees,
test consumers, fixture/resource and source-file readers, shared-state readers
and writers, resets, lifecycle stages, callback escape and lifetime boundaries,
loaded processes and package/SDK inputs. These contracts must bind both source
revisions and captured compiler/runtime evidence. Contradictory observed edges
must be reported rather than removed. Missing declarations must prevent claiming
exact selection. A shared lifecycle change with genuine paths to every UI entry
correctly requires every one of those entries.

The acceptance corpus must include isolated test-body and helper edits, shared
lifecycle edits, cross-feature production changes, fixture/resource changes,
source readers, stale bases, mixed documentation changes, empty comparisons and
incomplete or stale contracts. Independently review expected test sets, then
compare actual selections and fault-injected missing/extra dependencies. A green
finite corpus establishes those cases, not a universal correctness guarantee.

This change supplies the exact-set gate. It does not yet add the missing consumer
runtime contracts or declare the consumer's map complete. No timing or universal
accuracy claim follows from a passing gate.
