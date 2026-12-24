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
retains both contexts. Removing an override or omitting it is unknown: the app
can inherit its environment. Conditional assignments/launches, aliases, escaped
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
`launchEnvironmentDecisions` lists verified values and per-entry refusal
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
The complete consumer acceptance corpus remains necessary for app-wide exactness.

The December 24 release-tool fixture captured one head, three modules and five
native entries, with no base build or compiler replay. The guarded feature kept
the settings entry, the settings/notes relaunch and the unknown-input entry;
the notes-only entry was excluded from that feature path. Independent fallbacks
still selected all five entries. Retained-product verification passed, and all
four UI methods and the independent unit method executed and passed. This
demonstrates the supported feature-path reduction and build reuse, not a smaller
complete suite or an end-to-end CI saving.
