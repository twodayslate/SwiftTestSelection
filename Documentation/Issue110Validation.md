# Package macro input evidence (#110)

Package macros no longer require an unconditional failure of the fresh compiler
input inventory. A consumer can commit an explicit, reviewed access contract at
`.swift-test-selection-macro-inputs.json`. See the schema and access assertion in
[README](../README.md#build-time-sil-capture-opt-in).

The capture helper checks the declared packages against exact `Package.resolved`
revisions and Git blob bytes, including tracked resources and executable modes.
It seals the contract, lockfiles, package files, repository files and explicitly
hashed external files before/after the head build. Frontend journals separately
seal the executable/library bytes actually loaded before/after each compiler
invocation. Extraction requires complete captured sources for each admitted
executable module under its declared package, matching binary bytes in the
original product seal, and unchanged file/package inventories. Incremental
sessions cannot adopt changed macro inputs without a fresh capture.

The access contract is a consumer assertion about reviewed plugin behavior and
read-only file contents, including transitive implementation dependencies.
File timestamps and undeclared filesystem metadata are excluded. It is not inferred purity or
an OS sandbox. Undeclared environment, clock, network, subprocess and Git
metadata inputs are excluded. Unknown plugins, custom libraries/servers/search
paths, missing evidence, modified files and unbounded symlinks remain
conservative. Diagnostics identify the consuming compiler module and plugin or
resource boundary. Existing macro semantic and runtime rules are unchanged.

## Targeted checks

~~~sh
swift test --jobs 3 --no-parallel \
  --filter 'Capture|capture|bindingBuild|Macro|macro|Fresh|fresh'
python3 Scripts/Experimental/test_macro_inputs.py
python3 Scripts/capture_build_test.py
python3 Scripts/Experimental/test_capture_filelists.py
python3 Scripts/release_distribution_test.py
~~~

The Swift checks cover capture provenance, exact compiler/source/product
identities, fresh rechecks, retained evidence, contract and binary omission,
package ownership, explicit import maps, forwarded/joined/response-file plugin
arguments, SDK plugin roots, unknown plugin forms, file changes and symlinks.
The Python fixtures use a real pinned Git package with resources and external
files, reject stale/missing/untracked/symlink/unknown-contract inputs, and reject
a plugin binary changed during a successful compiler invocation.

72 targeted Swift tests passed locally, including the complete compiler-input
inventory of the first real consumer capture after correcting Xcode's `/tmp`
versus `/private/tmp` spelling. The alias regression also checks that a binary
symlink below the products root stays rejected. The four Python macro-contract
tests, nine capture-helper tests, real frontend file-list checks, Xcode argument
checks and release distribution fixtures pass (one optional distribution check
skipped because no release archive was supplied).

The optional retained-capture corpus check reads existing journals, source files
and products without launching a compiler:

~~~sh
IMPACT_MACRO_INPUT_CAPTURE=/absolute/path/to/retained-bundle \
  swift test --jobs 3 --no-parallel --filter realPackageMacroCapturedInputCorpus
~~~

The existing real CasePaths integration also declares its reviewed package
contract and asserts the resulting compiler-input evidence:

~~~sh
python3 Scripts/xcode_macro_validation_test.py \
  --tool .build/release/swift-test-impact --destination "$DESTINATION" \
  --output /tmp/macro-input-validation.json
~~~

## Real TCA consumer adoption and reproduction

Validation uses a separate temporary clone of ChainOfCustody PR #297. The actual
base remains `116d871fc822d3c5179f4d581b360fb46b95d7b7`. The original consumer
head is `591350fe4c6a0b8e6389f003337904aa3426aade`. The validation head
`9ec06f3aceda6b590e1fefbd7b7527b5f6a02728` adds only the committed
[macro access contract](Issue110MacroInputs.json); no app, package, mapping or CI
code changes. The original consumer checkout is untouched.

The contract names CasePathsMacros, ComposableArchitectureMacros,
DependenciesMacrosPlugin, PerceptionMacros and SwiftNavigationMacros and pins
their five implementation packages plus SwiftSyntax. The reviewed macro source
paths use compiler syntax/context; no extra repository or external resources
are declared. Capture authenticates all tracked files in those six packages,
not only the source files containing macro entry points.

To reproduce, check out the original consumer head, copy Issue110MacroInputs.json
to its repository root as `.swift-test-selection-macro-inputs.json`, commit that
single file, and use the resulting revision as HEAD below. Use the analyzer and
helper from this same checkout, an installed iOS 26.2 Simulator, and a new BUNDLE.

~~~sh
"$TOOL" select \
  --project "$CONSUMER/ChainOfCustody.xcodeproj" \
  --scheme ChainOfCustody --test-plan ChainOfCustody \
  --configuration Debug --destination "$DESTINATION" --strict-mappings \
  --base 116d871fc822d3c5179f4d581b360fb46b95d7b7 --head HEAD --merge-base \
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

The validation command also uses the original empty regression-support scope
query and records each xcodebuild argv list to independently count builds.
