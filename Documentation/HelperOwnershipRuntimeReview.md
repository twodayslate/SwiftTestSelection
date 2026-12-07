# Reviewing runtime effects for helper ownership

A `helperOwnershipRules` entry may include a `runtimeReview`. This is an explicit
consumer assertion about SDK callbacks and the application, backed by independent
review. A generated fingerprint or a passing test run does not establish these
properties. The default selection is unchanged without a matching review.

The review must establish all seven guarantees:

- `runner-imported-actor-identities-are-authenticated`: imported modules and
  re-exports at both revisions resolve `@MainActor` and `@Swift.MainActor` to the
  Swift actor, with no namesake macro or additional declaration effects.
- `runner-imported-witness-identities-and-conformances-are-authenticated`: all
  runner imports and re-exports at both revisions preserve the identities and
  conformances used by the closed SDK witness contracts. Review imported aliases,
  nested types and retroactive formatting conformances, including transitive
  exports. A printed generic substitution alone does not authenticate its type.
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
Clang inputs, source-file consumers, and selector dispatch. A runtime review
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
3. Independently review the effects above. Add that exact context, all seven
   guarantee strings, and the supporting evidence to each rule's `runtimeReview`.
4. Repeat `mapping-review` over the same immutable graph. Inspect the primary
   report, every independent scope, and the consumer's final execution policy.
   Verify retained products before executing the resulting exact identifiers.

The version 3 context requires the imported-witness review and binds the expanded ownership policy, including each named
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
