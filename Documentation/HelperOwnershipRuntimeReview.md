# Reviewing runtime effects for helper ownership

A `helperOwnershipRules` entry may include a `runtimeReview`. This is an explicit
consumer assertion about SDK callbacks and the application, backed by independent
review. A generated fingerprint or a passing test run does not establish these
properties. The default selection is unchanged without a matching review.

The review must establish all eight guarantees:

- `runner-imported-actor-identities-are-authenticated`: imported modules and
  re-exports at both revisions resolve `@MainActor` and `@Swift.MainActor` to the
  Swift actor, with no namesake macro or additional declaration effects.
- `runner-imported-witness-identities-and-conformances-are-authenticated`: all
  runner imports and re-exports at both revisions preserve the identities and
  conformances used by the closed SDK witness contracts. Review imported aliases,
  nested types and retroactive formatting conformances, including transitive
  exports. A printed generic substitution alone does not authenticate its type.
- `runner-compiled-dependency-bindings-are-authenticated`: audit the closed SDK
  type names and chosen witnesses inside every captured dependency body in the
  proposed exclusions, including bodies without repository-relative locations.
  Pin the package sources and transitive imports to the sealed compiler inputs;
  exclude shadowing declarations, aliases and retroactive formatting conformances
  in both revisions. Module ownership alone does not establish these bindings.
- `predicate-block-bindings-cannot-invoke-project-code`: audit every SDK and
  source producer of the Objective-C predicate block adapter's substitution
  dictionary. Its bindings must be absent or closed Foundation values, with no
  project subclass accessors or bridging callbacks. This does not authenticate
  arbitrary erased values or other block adapters.
- `callbacks-complete-before-return`: callbacks used by the reviewed helper and
  the proposed exclusions finish before their operation returns, including
  completion, timeout and interruption.
- `application-and-sdk-effects-have-only-declared-state-observers`: all effects
  relevant to this helper change are covered by the rule's callers and declared
  shared-state observers. Include accessibility getters and superclass behavior,
  persistent preferences, launch/reset code, and cross-process communication.
- `application-cannot-observe-compared-runner-source-files`: the launched app
  cannot distinguish the compared runner source files through filesystem reads,
  resources, diagnostics, or another process.
- `runtime-cannot-invoke-reviewed-declarations-or-test-selectors`: opaque runtime
  operations cannot introduce additional callers of the reviewed declarations
  or XCTest entries.

The `evidence` string must identify the source and SDK implementation review
supporting those guarantees. Feature names, receiver types, and observed callback
counts alone are insufficient. Review both revisions; a head build cannot supply
historical compiler bindings.

The selector independently checks historical callers, immediate call sites,
escaped references, overloads, lifecycle ownership, fixture readers, resource and
Clang inputs, source-file consumers, and selector dispatch. A witness review
cannot waive those checks. Only the specific imported-actor ambiguity above can
use the actor review; other unknown attributes, project destructors, XCTest
observers and runtime metadata mutation remain conservative. A matching SDK
import review can authenticate imports for the closed witness contracts; it
cannot admit arbitrary types, erase generic operands, or waive either revision's
local aliases, declarations and formatting extensions. Missing import or generic
call inventories still retain fallback. A matching SDK
effect review also covers opaque SDK value cleanup. The runtime identity review
can cover `class_getClassMethod` and `class_getInstanceMethod` existence queries;
other runtime metadata operations retain their checks. It covers unmodeled runtime effects and the app-input
barrier for `XCUIApplication.launch` and `activate`; subprocesses and other
application launch APIs remain conservative. Other reasons to select a test
continue to apply.

Reviewed imports also permit the complete runner import inventory to separate
dispatch candidates captured only in another process. Direct function and
callback references remain dependencies. A closed SDK comparison or collection
witness uses its verified concrete substitutions instead of expanding an
uninstantiated generic body to every captured conformance. The exact imported
`XCUIApplication.State` and `XCTWaiter.Result` equality forwarders have separate
integer-RawValue contracts; custom witnesses and altered forwarding bodies remain
conservative.

For a dependency operation with erased operands or SDK callback-capable value inputs,
a runtime review may contain
`witnesses`. Each entry names one `caller`, its exact candidate `body` digest,
the SDK `symbols` reviewed in that body, two guarantees, and supporting `evidence`.
Supported references include the closed witness families, CFData/CFString, Core
Graphics contexts/providers/color spaces/fonts, NSString-to-String and NSError conversion and
Error.localizedDescription.
A review must close every concrete producer, including bitmap patterns, provider
callbacks, object subclasses and SDK error producers where applicable. Scheduling
APIs such as CFRunLoop and CFNotificationCenter are excluded from this mechanism.
`runtimeReviewContext.witnessCandidates` exposes the captured candidates; it does
not approve them. The two additional per-entry guarantees are:

- `all-concrete-and-erased-operand-producers-are-authenticated`: review every
  incoming producer reachable from the proposed excluded tests, including SDK
  defaults, other call sites and both revisions' source. A printed `Any` or a
  generic function's return type supplies no such proof.
- `reviewed-witnesses-cannot-invoke-unmodeled-project-code`: establish the chosen
  concrete witnesses and any object accessors they enter. Record the SDK/package
  source identities and the closed producer shapes in `evidence`.

These entries require the matching enclosing runtime context and a source-free
dependency body captured in this runner. Unknown symbols, missing call/reference
inventories, duplicate entries, stale bodies and out-of-closure callers do not
qualify. The selector preserves explicit producer and callback references and all
independent file, selector, KVC and lifecycle checks. A reviewed SDK reference can close
its own Foundation callback boundary; it cannot authorize arbitrary bridges in
the function or give another function a producer proof.

File inputs have a separate `files` review list. Each entry binds one `caller`
and exact candidate `body`, with nonempty `evidence` and both guarantees:

- `all-file-path-and-request-producers-are-authenticated`: audit all incoming
  paths, URL/request operands, defaults, configuration and environment overrides
  in both revisions. Include symlinks and filesystem mutation where relevant.
- `file-operations-cannot-observe-compared-runner-sources`: every operation in
  that body is confined to reviewed non-source inputs and outputs and cannot
  reveal the changed runner files or their metadata.

`runtimeReviewContext.fileCandidates` lists captured dependency bodies that may
consume file operands; it supplies no approval. A file review requires the full
matching runtime context, reference and file-operand inventories, a source-free
dependency body and a runner capture origin. It does not approve repository
readers, another body's paths, a new producer or missing capture evidence.
Callbacks, witnesses, selectors, explicit dependencies and lifecycle effects
retain their separate checks. A source path used to derive a PNG directory is
not itself a proof that the resulting read cannot observe source files.

A version 4 review can authenticate a pinned dependency body's missing source
location only when all its capture origins belong to the complete runner import
closure. Unlocated repository bodies and bodies contributed by other processes
remain conservative. Generic operands still need closed contracts. The supported
additional cases are Swift's internal array-buffer fast path with matching numeric
or Boolean element types, and formatting plain CoreGraphics geometry values with no project
formatting conformance. Custom collections, custom elements and unknown operands
retain fallback. A separately captured constant default argument with a complete,
call-free, state-free body does not inherit its enclosing declaration's file reads;
the enclosing body and defaults that call readers remain audited.

Literal predicate formats can also use directly bound String parameters under a
matching import review and complete two-revision storage proof. Aliases, variadic
parameters, unknown values and Foundation storage subclasses retain fallback.
A predicate subject obtained from a literal-key `collectionViews` query on an
application parameter requires the application/query/String identities and both
SDK member bindings to remain unshadowed in the complete runner.

Predicate varargs have a source proof for immediate constructors whose format
and arguments are all string literals in both revisions. Any unknown operand,
initializer reference, interpolation, nested unverified use or literal-type
alias invalidates it. Every `format:` use participates in the proof: aliased
and contextual constructors retain fallback even alongside a valid literal
`NSPredicate` call. Older function-wide proofs are refreshed from authenticated
source before reuse. Other CVarArg consumers remain opaque. Foundation
collection bridges additionally require closed scalar operands and a complete
class/alias inventory that excludes Foundation storage subclasses in both
runner revisions. The concrete NSString-to-String bridge requires that same
inventory and unshadowed String/NSString bindings.

## Capture and review

1. Capture the original comparison with one head build, strict mappings and the
   independent selection scopes. Retain the products and graph.
2. Run repository-backed `mapping-review` with the proposed ownership rules.
   Decisions that reach runtime checking expose `runtimeReviewContext`.
3. Independently review the effects above. Add that exact context, all eight
   guarantee strings, and the supporting evidence to each rule's `runtimeReview`.
4. Repeat `mapping-review` over the same immutable graph. Inspect the primary
   report, every independent scope, and the consumer's final execution policy.
   Verify retained products before executing the resulting exact identifiers.

The version 4 context requires the imported-witness and compiled-dependency binding reviews and binds the expanded ownership policy, including each named
fixture state's association, readers, independence/reset declarations, reset
source pins and rationale, as well as both revisions' source bytes,
complete changed-path inventory, build and simulator runtime identity, sealed
compiler inputs, the complete runner import closure, and each excluded test's complete captured closure, including
lifecycle roots and external references. It intentionally binds one capture;
recapturing compiler inputs requires a new review. Editing a caller, source file,
state observer, named-state contract, build flag, runtime, or compiled edge
invalidates it. Missing or stale evidence retains the ordinary runtime fallback.
The context is evidence identity, not an automatically generated approval.

Old graphs that lack matching compiler-input evidence cannot obtain this review.
When the retained inputs are available, replay can recheck a missing or rejected
Clang inventory against the original compiler-input seal. SDK header paths with
parent components qualify only when every traversed prefix stays inside Xcode.
Xcode's generated JSON `all-product-headers.yaml` with version zero and no roots
is accepted as an empty Clang overlay. Repository overlays, redirections,
fallthrough changes, unsupported keys,
missing files and unverified PCM overlays remain conservative.

[Compiler input closures](CompilerInputClosures.md) describes authenticated
relative PCM imports and unchanged pinned package module maps. The saved runtime
audit preserves the first rejected module, dependency or package input.
