# Verified launch inputs

An app entry point often dispatches among fixtures using an environment value.
The ordinary call graph includes every branch. Version-3 declared mappings can
name a supported immutable input so feature reachability can be evaluated for
the actual explicit launches in each native Swift Testing entry:

```json
{
  "version": 3,
  "runtimeDependencyPolicy": "declared",
  "features": [],
  "launchEnvironmentRules": [{
    "target": "UITests",
    "applicationTarget": "Application",
    "source": "Application/Configuration.swift",
    "sourceBlob": "<Git blob ID of the unchanged source>",
    "declaration": "Configuration.mode",
    "key": "MODE",
    "rationale": "Describe why this immutable input identifies fixture dispatch."
  }]
}
```

The declaration must be the complete native source shape
`enum Configuration { static let mode = ProcessInfo.processInfo.environment["MODE"] }`.

Captured native C access to mutable environment storage (`setenv`, `putenv`,
`unsetenv`, `getenv` and related entry points) prevents input narrowing. A
`static let` does not prevent a mutation before its first lookup. The check
includes imported C thunks and retains independent startup/runtime uncertainty.
Other enum members are allowed. The tool matches the initializer and addressor
against their complete captured SIL bodies and exact global identity. Fresh
primary-file compiler index evidence must bind the lookup to Foundation's SDK
`ProcessInfo`. A similarly named project declaration is insufficient.

The rule supplies neither values nor test consumers. A supported entry uses an
immutable application binding and a direct literal assignment such as
`app.launchEnvironment["MODE"] = "settings"` before **every** direct `app.launch()`.
Both operations need exact SDK compiler index and SIL/source location bindings.
Every launch is evaluated separately, so a relaunch with a different value
retains both contexts. A direct `app.launchEnvironment["MODE"] = nil` is a
distinct absent-value context, after the same SDK/compiler binding checks.
Apple documents that this dictionary is the environment passed by Xcode and
supports removing variables; this is not `Process`'s override API.
An unmodified key remains unknown. SDK-type shadows and compatible project
receiver overrides refuse narrowing at both review revisions. Conditional assignments/launches, aliases, escaped
application handles, dynamic keys, whole-dictionary access, additional system
entry points and transitive tracked-input mutations retain the original graph.
The application source and reachable launch-source files must be unchanged,
captured Git inputs at both revisions. Old archives without this evidence
cannot authorize the optimization.

Within each verified context, a bounded SIL control-flow interpreter follows
concrete SDK String equality and optional branches. Unknown values preserve
both successors; unknown memory effects invalidate address facts. It removes
only unreachable direct reference edges whose complete compiler inventory
matches the graph. Independently added witness/override/dispatch edges survive.
Unsupported control flow, stale inventories, SDK shadows and incomplete evidence
refuse pruning. The raw captured graph is preserved.

Only indirect UI feature paths use the resulting projection. Direct source
ownership, registration changes, `dependsOn`, other tests and unrelated
startup/discovery/runtime/resource fallbacks remain in force. A report's
`launchEnvironmentDecisions` lists verified literal values, `absentValueTests`, and per-entry refusal
reasons. `validated` describes the input binding; it does not mean the complete
selection is exact or that a runtime callback is isolated. One rule per test
target is supported; correlated multiple inputs require a joint proof rather
than an unsafe Cartesian product.

Run the real Xcode fixture with an independently owned Simulator destination:

```sh
python3 Scripts/xcode_launch_inputs_test.py \
  --tool .build/debug/swift-test-impact \
  --destination 'platform=iOS Simulator,id=<owned UUID>' \
  --output /tmp/launch-inputs.json --execute
```

It captures one head with build-time SIL and no base build or compiler replay.
The checks distinguish feature-path precision from retained independent
fallbacks. `--execute` runs `verify-build` before and after retained execution,
uses `test-without-building`, and requires every selected native leaf to pass
with no missing, extra or skipped methods. Without that flag, it only analyzes
the captured products. An existing `--work` directory can reuse its captured
head, subject to the same verification; native result bundles are never overwritten.
Both modes authenticate the captured executable and the complete capture-helper
identity and run `verify-build` before inspecting the audit. A replaced release
symlink or a stale captured head fails instead of becoming current-version evidence.
The complete consumer acceptance corpus remains necessary for app-wide exactness.

The December 24 release-tool fixture captured one head, three modules and five
native entries, with no base build or compiler replay. The guarded feature kept
the settings entry, the settings/notes relaunch and the unknown-input entry;
the notes-only entry was excluded from that feature path. Independent fallbacks
still selected all five entries. Retained-product verification passed, and all
four UI methods and the independent unit method executed and passed. This
demonstrates the supported feature-path reduction and build reuse, not a smaller
complete suite or an end-to-end CI saving.

Actool-generated asset symbols have a separate, closed input contract. The
review revalidates the retained generated file, its content digest, generator
identity, repository-input seal and physical source coordinates. It accepts
only the complete modern resource-bundle scaffolding and literal, SDK-qualified
ColorResource and ImageResource declarations, with generated UIKit/AppKit/SwiftUI
symbol extensions disabled. Back-deployment support and symbol extensions retain
the uninspected-input fallback. Added helpers, initializers, imports, computed
names, redirected files, stale bytes and unknown generators remain uninspected.
This contract does not declare generated code pure or close application startup;
it allows the environment review to inspect its already captured compiler nodes
instead of rejecting the input solely because actool generated it. The review
still rejects mutable C environment access throughout the application process.
The Xcode fixture includes an actual asset catalog to exercise that boundary.

Global launch-rule refusals identify their first missing evidence: historical
callers, compiler/ownership diagnostics, captured build seal, process roles,
generated/unsupported input path or SDK identity. Per-entry refusal reasons and
all independent runtime fallbacks remain visible.

Xcode's package-resource accessor uses a separate closed contract shared with
reference-input review. It requires the native auxiliary-file producer seal,
resource-accessor build settings, one verified bundle name, retained physical
bytes and the complete supported `Foundation.Bundle.module` syntax. Both
`PACKAGE_RESOURCE_BUNDLE_PATH` and `PACKAGE_RESOURCE_BUNDLE_URL` reads and all
bundle-lookup dependencies remain in the graph. An added environment write,
different initializer, stale output, unknown generator or redirected path
refuses the contract. This permits launch-input inspection; it does not declare
the accessor pure or close any startup, callback, storage or resource fallback.
SDK type and alias inventories must be complete and unshadowed at both review
revisions, including `Bundle` and `URL` used by this template.

Add `--package-resources` to the fixture command to capture a real local Swift
package with a processed resource. The native app executes `Bundle.module`
and checks the resolved bundle name before presenting each fixture. The ledger
records the generated accessor's module, logical path, byte digest and producer
identity. A resource-less fixture alone does not exercise this boundary.

The December 25 resource-bearing fixture fails before this correction with an
uninspected `ResourceSupport/resource_bundle_accessor.swift` refusal. With the
correction it captures all four modules in one head build, consumes captured
SIL with no base build or compiler replay, and selects and executes five of
seven native methods. Notes-only and absence-only entries remain excluded;
unknown-input and hosted-startup fallbacks remain selected. Products verify
before and after execution. The app executes the native accessor in each UI
launch. The [before/after ledger](NativePackageResourceLaunch20261225.json)
binds both analyzer binaries, captured heads, graphs and the generated bytes.
This establishes the supported accessor boundary, not whole-app exactness or
CI savings. The combined launch-input matrix passes fifteen functions and
forty-five cases; all twelve Python/CLI checks pass against the immutable
matching executable.

The modern asset-bearing Xcode fixture also passed: one captured head, three
modules, no base build or compiler replay, and all five selected native methods
executed. Retained verification passed before and after execution. The notes-only
entry was excluded from the settings feature path; independent fallbacks still
selected all five methods. A separate back-deployment/symbol-extension build was
refused by the generated-input contract, as intended. Neither result establishes
complete consumer accuracy or CI savings.

The removal fixture adds two native methods: one removes a configured literal
before launch; the other launches with that literal, terminates, removes the
key and launches again. Both assert the application-side environment is absent,
not merely that the test runner's dictionary lacks a key. One captured head
supplied all seven native methods, which passed with retained verification
before and after execution. The settings feature excludes both the notes-only
and absence-only entries and keeps the relaunch that previously used settings.
Independent fallbacks still select every method. Six compiler-backed variants
also cover a project subclass overriding the SDK environment property: even
through a statically SDK-typed receiver, that implementation refuses narrowing.

The fixture control checks the union of the independently expected feature
consumers and every remaining fallback. It does not require a supported UI
runner to retain an unrelated notes entry. Before accepting an excluded notes
or absence-only entry, it also checks the public runtime audit for graph,
per-test and linked-process failures. The hosted unit process retains its
independent startup fallback. A smaller fixture set alone does not establish
app-wide exactness or a CI timing improvement.

The December 25 fixture was repeated with an immutable executable built from
`038fd7c`. Its SHA-256 matches the captured completion manifest. One head build
supplied all three modules with no base build or compiler replay. Five of seven
entries were selected and executed successfully: settings, both settings
relaunch journeys, unknown input, and the hosted unit fallback. Notes-only and
absence-only journeys were excluded. The unchanged selection and retained
products verified before and after execution. The compact provenance and
executed-ID ledger is [LaunchEnvironmentPrecision20261225.json](LaunchEnvironmentPrecision20261225.json).
This establishes precision for the supported fixture and preserves unknown
launch/startup cases; it does not establish exact consumer selection or CI savings.
