# Mapping maintenance

The repository includes a reusable Codex skill for creating, improving, explaining,
and auditing UI mappings. AI reasoning happens during maintenance; ordinary test
selection remains deterministic and graph-based.

Install the skill from this checkout:

```sh
mkdir -p "${CODEX_HOME:-$HOME/.codex}/skills"
cp -R skills/ui-inline-mappings "${CODEX_HOME:-$HOME/.codex}/skills/"
```

Invoke `$ui-inline-mappings` with the requested task, captured graph paths, existing
configuration and any representative comparison. Coverage and previous test runs
are optional. The skill preserves unrelated rules and runtime policies.

## Deterministic review

```sh
swift-test-impact mapping-review --graph head-graph.json --output audit.json
swift-test-impact mapping-review --graph head-graph.json \
  --mappings proposed.json --base-graph base-graph.json \
  --changes changes.json --output review.json
```

These commands read existing captures; they neither build nor execute tests.
`--mappings` is a complete proposed central JSON configuration. Inline directives
remain part of the captured source evidence. The input files are never modified;
output cannot overwrite an input. Audit findings are JSON data (exit 0), including
`valid`, `errors`, graph diagnostics, full enabled inventory, per-rule compiled
root IDs and matched test IDs, unmatched entries/selectors, unmapped UI tests and
maintenance suggestions. Invalid command input or undecodable files fail normally.
Use the capture's dependency function dictionary to inspect any root's full name,
source regions and outgoing edges. Fixtures and explicit feature dependencies are
listed separately so shared policy is visible. Broad/overlapping rules are
suggestions, not structural failures.

`changes.json` is a JSON array of `FileChange` values (also available from the
library's `GitChanges` API), for example:

```json
[{"path":"App/Checkout.swift","oldRegions":[{"path":"App/Checkout.swift","startLine":12,"endLine":12}],"newRegions":[{"path":"App/Checkout.swift","startLine":12,"endLine":12}],"isPureMove":false,"requiresFallback":false}]
```

Supply actual matching base/head captures and diff regions. The preview evaluates
both central policies against the **same** compiled comparison, with each policy
applied at both revisions. It reports added/removed tests and suites, full before/
after selection reports (including counts, dependency/mapping explanations and
condition decisions), and new fallback diagnostics. Historical inline directives
remain attached to their respective source revisions. In this file-based mode,
provide both a base graph and a changes file to generate a preview.
This is a policy comparison, not a completeness or full-run-equivalence proof.

For an independently reviewed exact dependency set, repository-backed review can
also use `--expectations FILE`. [Exact dependency selection](ExactDependencySelection.md)
documents the bound comparison, primary/scope checks, explicit extra and missing
IDs, and nonzero exit on disagreement or unresolved evidence. Expectations never
change the selection or waive a runtime fallback.

Strict symbol validation checks every entry independently. The maintenance audit
additionally checks source patterns and test selectors, including a stale symbol
in a feature whose other symbols still match. Structural schema validation checks
fixture references, feature dependencies and cycles. Suggestions for new suites
or narrower patterns still require source and behavior review.

Examples to exercise: repair a renamed symbol without changing a sibling rule;
map a newly discovered suite; inspect a rule covering most of the inventory;
retain an intentional authentication/checkout overlap; optionally review a
[coverage proposal](UICoverageMappings.md) and its original provenance.

## Reviewing head-only rules and execution tiers

Use a retained head graph and the consumer Git checkout to review a proposed
policy against a real change. Supply the resolved comparison base (use the
merge base for a PR) and the same selection scopes as the consumer.

```sh
swift-test-impact mapping-review --graph retained/head-graph.json \
  --repository /path/to/consumer --base "$comparison_base" \
  --mappings proposed.json --selection-scopes scopes.json --output review.json
```

The head revision and Xcode configuration come from the capture. The baseline
replays its captured head policy and Git base policy. The proposal replays the
same changes with the proposed central policy at both revisions. The preview
reads the original Git sources and uses the captured compiler and build evidence.
The selected revisions must be available locally. The captured project directory
can be absent from a sparse checkout. If a decoded proposal fails structural
validation, the command returns its audit errors and omits the head-only preview.
Normal selection still requires policy agreement across the actual revisions.

The audit resolves each ownership declaration in its named Swift file at both
revisions. A member present only at base or only at head can match. A misspelling
or an overloaded member produces an error. A single-graph audit can suggest
supplying the base when the head no longer contains the member. If sources were
removed or build inputs changed, a head-only audit can lack historical target
membership. Replacing a Swift symlink with a regular file can also hide a base
overload at the same path. Add `--base-graph` to the repository-backed command
above to check both target inventories. Git supplies the changes for this mode.
A historical source that Git may transform during export,
such as a file with an active `export-subst` placeholder, also requires a base
graph for declaration verification. This also applies when Git can transform
build inputs, such as a project file that selects sources during export.

New retained head-only graphs record export evidence for the resolved base and
head in the checkout that built the head. Replay uses that evidence even when
local Git attributes differ. A substitution that applies only at base can keep
a test selected. A Swift source with an encoding attribute can support ownership
exclusions when each revision exports its original Git blob bytes. For build
inputs, an ordinary conversion such as CRLF can also be verified by comparing
the exported bytes across revisions. A Git path absent from both exports can
be added, deleted, edited, or change type without affecting historical target
membership when its enclosing directories also keep the same visibility. The
ownership audit checks for empty directories that Git exports after ignoring
their contents. A directory added to or removed from the export appears in
the build inputs with a trailing slash when no exported file accounts for it.
A file-to-directory replacement inside a fully export-ignored subtree can
therefore pass the audit using the retained head capture alone.
A visible deletion, symlink change, or move can still require historical
evidence. Test selection continues to evaluate the full Git change.

Retained head captures record files and directories consumed by Xcode resource
tasks, including copies and processed resources such as asset catalogs. A change
anywhere inside a consumed directory keeps helper-ownership fallback coverage.
Clang dependency files also identify embedded inputs. Native compilation keeps
fallback coverage even for unlisted paths because an assembler can embed their
bytes without recording them in the dependency file. Swift targets can also
embed source bytes through an Objective-C bridging header or an imported Clang
module. The capture must account for those compiler inputs before applying an
exclusion. Apple linker dependency records identify files embedded through
linker response files. A declared link
map and the `-ObjC` flag preserve ordinary selection. For a library such as
`-lsqlite3` or an optional framework such as `-weak_framework StoreKit`, the
capture checks that this link command opened the matching stub in its active SDK.
A search miss or an older capture without that resolution keeps coverage.
Replay can verify older
link commands from the sealed manifest and log. If a capture discarded its
input inventory for a link map, recapture to narrow selection.
A test stays selected when it can read the changed source at runtime. For example,
a bundle setting can supply a file URL to a Core Foundation stream, a URLSession
load, or a Core Graphics data provider. Both `CGDataProvider(url:)` and
`CGDataProvider(filename:)` can open that file. A test can also observe a size
change through a Darwin file-attribute query such as `getattrlist`. A
configured path passed to `DispatchIO` or `NSData(contentsOfMappedFile:)`
also keeps the reader selected. The compiler evidence follows URL requests
into loaders such as `NSURLConnection.sendSynchronousRequest`. An unverified
external call keeps the affected test selected when its saved graph lacks
the required evidence.

Constructing a request or reading a URL component can leave a test eligible
for exclusion. The compiler index identifies the initializer in
`let request: URLRequest = .init(url: url)`. The compiled calls identify
Foundation accessors such as `url.port`, `url.query` and `url.query(percentEncoded: true)`.
For a project initializer, the captured implementation can show that it only
stores the supplied field.
An omitted default argument can run additional code before the initializer.
The compiler can also verify that
`array.append(contentsOf: otherArray)` copies elements between Swift arrays,
including arrays of tuples. An explicit `Array<Int>` annotation needs a compiler
reference to `Swift.Array` because a project can declare its own `Array`.
A test that launches another app through XCTest or a subprocess through
Foundation `Process` keeps coverage because the launched process can read the
checkout. A predicate lookup can call a custom getter, a key-value write or
validation can invoke a project method, and registering an observer with
`.initial` can run it immediately. Decoding a model, copying an object or a
dictionary key, and scheduling an operation can also run project code that
reads the changed source. A direct call such as
`JSONDecoder().decode(Int.self, from: data)` can qualify for exclusion when
the source and compiled call agree on the SDK decoder and the scalar type.

The same applies to Swift protocols. `XCTAssertEqual(lhs, rhs)` and
`array.contains(value)` can call a project-defined `==`, `values.sort()` can
call a project-defined `<`, and `Array(sequence)` can call the sequence's iterator.
The selector keeps the caller when it cannot verify which implementation runs.
Primary and scoped reports record per-method reasons in `retainedByRuntime`.
Other methods in the group can still qualify for exclusion.

For older graphs, replay uses the original sealed build manifest, build settings,
and source export. For captures through build-evidence version 7, replay needs
the original compiler commands, import maps, and precompiled modules to verify
which headers Swift imported. An SDK module can include a project header, and
Clang can read a project file in place of an SDK header. Package resources also
need their pinned Git objects.
Missing evidence or an unverifiable external operand keeps coverage even if
a symlink has since been removed or retargeted.

For older version 3 graphs, the audit can recover an omitted addition from the
head receipt or, for a symlink, the retained head's sealed export manifest.
Some older comparisons recorded the same warning for a file omitted at base
and a file transformed at base. To resolve that ambiguity, add
`--base-graph retained-base/head-graph.json` to the repository-backed command
above. The audit then reads both compiled target inventories. The base graph
must match the requested commit and the head's Xcode build context. The
preview and scoped test counts still replay the saved head-only selection.
Replaying against a different base requires a new capture to apply these exclusions.

A configured smudge or process command can change historical build inputs.
An optional filter with neither command passes the bytes through, including
when a checkout configures only a clean command. A path with `-filter` also passes
through, even when a driver is literally named `unset`. Git applies the boolean
attributes `export-subst` and `ident` when enabled. Assigning the literal
value `set` to either leaves the marker bytes intact. The same distinction
applies to `export-ignore`: a file or directory with `export-ignore=set`
remains in the archive.

Version 5 export comparisons record changes to empty directories. Versions 3
and 4 can require a matching base graph or a new capture when the Git trees
and recorded file evidence leave a directory's visibility uncertain.
Selection includes submodule changes even when the checkout configures Git
to hide them. Version 4 also checks directory-only attributes on submodules.
A version 3 capture may lack evidence of a submodule's original visibility
when an ancestor's attributes changed.
Supply a matching base graph for the audit or recapture to enable exclusions.
Comparisons older than version 3 could miss substitutions in encoded files or Unicode paths. Recapture
with the requested base to enable helper ownership exclusions. Until then the
affected tests stay selected. The retained head source, manifest and SIL seal
can still verify reset-source pins at head. Existing runtime boundary rules use their own build and source
evidence. Write the review report outside both retained build directories.
Review protects their contents, including build settings, logs and dependency files.

The audit verifies each `resetSources` pin against the captured source hashes.
Use `--repository` and `--base` to verify committed reset files outside the
capture. Repository-backed reviews read the regular file at the captured head
commit and check its export attributes, including directory exclusions. A stale
hash or a file unavailable as reviewed in the export appears in the audit errors.

* `groupChanges` shows added and removed selectors and their expanded method
  changes against the captured inventory.
* `runComparison.primary` and `runComparison.scopes` report added and removed
  methods. For each proposed exclusion still selected, `retainedCandidates`
  lists the independent selection reasons and dependency paths.
* `preview.before` and `preview.after` are complete selection reports. Pass
  each through the consumer's usual execution policy to obtain its exact
  per-tier method lists.

To compare those execution lists, repeat the command with
`--before-tiers before.json --after-tiers after.json`. Each file maps a tier
name to the complete list of enumerated method IDs scheduled in that tier,
for example `{"Base":["UI/Calendar/testDay()"],"Regression":[]}`. Supply all
execution tiers from the corresponding preview. The tool checks identifiers
against the head inventory. The consumer owns the choice of tiers and IDs.

`runComparison.executionTiers` shows moves into and out of each tier.
`finalExecution` compares their unions, so moving a test between tiers counts
once in both runs. `retainedByExecutionTiers` identifies tiers that still run a
proposed exclusion. Without tier inputs, review reports primary and scoped
selection only. All results are read-only.
