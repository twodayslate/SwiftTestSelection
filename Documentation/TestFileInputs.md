# Complete test reference inputs

`fileChanged` conditions add readers. They do not assert that the reader list is
complete, and therefore cannot remove a resource or runtime fallback.

Mapping version 3 can separately declare a complete, case-only reference input:

```json
{
  "version": 3,
  "runtimeDependencyPolicy": "declared",
  "testFileInputs": [
    {
      "path": "UITests/__Snapshots__/CalendarTests/day.dark.png",
      "access": "testCaseReference",
      "consumers": {
        "UITests/CalendarTests/day()": "UITests/CalendarTests.swift"
      },
      "rationale": "Reviewed the snapshot helper and every caller. It forwards this case's file and test identity unchanged. This is the complete list of readers; no compiler, macro, process startup, discovery, other test or shared-state reader consumes the file."
    }
  ],
  "features": []
}
```

The contract is an explicit dependency declaration. Review all direct and
indirect readers, explicit snapshot-directory overrides, legacy reference names,
helper forwarding and any state that can publish the file's contents. A filename
or a passing full test run cannot establish completeness. Shared references must
list every executable consumer, with the source containing each entry. Inherited
or renamed test identities must use the actual captured inventory, rather than
guessing an executable ID from the reference filename. Do not declare a bundled
asset, generated input or startup configuration as a case-only reference.

Head-only selection accepts a contract only when both review revisions agree,
the reference is an existing regular tracked file at both revisions, the consumer
IDs have complete compiler roots bound to the declared sources, and the complete
Git comparison changes only registered references and authenticated documentation.
Every captured source must still match unchanged Git bytes. The captured build
must separately exclude the references from resource processing and compiler
inputs, including the Clang-importer audit. Missing evidence, unknown diagnostics,
archive transformations, symlinks, additions, deletions, moves and any code,
configuration or policy edit keep the ordinary conservative fallback. A scope
omitting a code/configuration edit cannot bypass these checks.

Uncompiled Swift scripts and package manifests must also retain identical regular
Git blobs. Their unchanged presence does not invent a reader. Generated compiler
inputs retain separate validation: sealed native actool output must match the
closed asset syntax, and an Xcode auxiliary package accessor must match its
captured resource-bundle settings and the complete native accessor syntax.
Changed bytes, redirected outputs, custom producers and additional declarations
retain fallback. Recognizing that unchanged scaffolding here grants no startup,
environment, callback or cross-test isolation for a production-code edit.

The selected set is the union of the declared consumers of the changed references.
Other positive rules still apply. Independent scopes select only their own
inputs; an empty scope remains empty. `testFileInputDecisions` records each
accepted or unproven contract and its reason. Raw graph warnings remain intact;
unchanged case callbacks do not create a dependency on a reference the contract
explicitly excludes. This does not authorize narrowing unrelated code edits or
waiving startup and lifecycle evidence.

Validate a proposed contract with `mapping-review --expectations` and independently
reviewed exact sets, including shared readers, unrelated controls and omitted
code/build inputs. Expectations are acceptance data and never create mappings or
override fallback diagnostics.
