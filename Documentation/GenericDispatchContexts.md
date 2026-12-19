# Concrete generic dispatch (#133 and #135)

Previously, the single graph vertex for `send<R: Feature>` combined every captured
`Feature.reduce` witness. Consequently, `send(Sharing())` could reach Notes through
its witness, and the shared default `reduce` implementation could again cross from
Sharing into Notes' `value` getter. Both unit dependency explanations and source
based UI mapping matches inherited these paths.

The parser now records ordered generic binders, witness receivers, and the complete
uses of each direct `function_ref`. Before dispatch expansion, supported concrete
calls receive separate graph vertices. Substitutions flow through generic helpers,
recursive calls, witness thunks and default protocol implementations. Each copy
retains the original source locations, so editing the generic implementation still
affects every concrete caller. Literal compiler references remain unchanged.
Ordinary graph traversal, the dependency index, and UI mappings use the same
contextual edges; no selector has a separate pruning rule.

## Evidence and conservative limits

A callee edge can be replaced only when every reference to that callee is consumed
by an immediate `apply`, `try_apply` or `begin_apply` with supported substitutions.
Unused references, conversions, captures, storage, callbacks and other escapes keep
the entire edge broad, including when another reference is directly applied.

Supported substitutions are atomic nominal names or bound generic parameters.
Because SIL can print local and imported types with the same unqualified name,
a new concrete binding also needs an authenticated nominal identity. Supported
origins are direct constructor results, including stack stores/loads, and the
receiver forwarded by a concrete protocol witness. The compiler demangler
must identify the constructor's returned nominal or the witness's conforming type.
Ordinary concrete input parameters without this evidence remain broad. Bound
generic parameters can then flow through helpers without introducing a new type
identity. Formal argument positions split only at top-level commas, so nested
generic types do not shift constructor provenance to another operand.

For a default implementation, the receiver is the final formal parameter. A
single `@out` result adds a leading address to both the entry block and the
`apply` operands. For example, the witness
`(@inout Int, Int, @in_guaranteed Sharing) -> @out Int` receives the result
address, state address, action and receiver in that order. The parser checks the
typed entry arguments and requires the witness to forward those values in order
to a direct method reference with the concrete receiver substitution.
The SIL entry annotations `@noImplicitCopy` and `@noImplicitCopy @_eagerMove`
preserve the operand's type and position.

For a class-constrained default, Swift can load the reference from an
`@in_guaranteed` receiver address and pass it as `@guaranteed` self. This requires
a plain load as the first instruction in the entry block and the exact loaded
value in the final operand slot. A default may borrow an `@owned` reference
directly. A consuming default needs a `strong_retain` on the exact borrowed
reference, including when the witness first loads it from the receiver address.
These steps apply only to the following method reference.
The reference, call and captured method definition must agree on the method type,
including the passing conventions. An associated type in an argument or result
slot binds to the entire concrete type. For example, if `Self.State` is
`Array<Int>`, a later `Box<Self.State>` must match `Box<Array<Int>>`. The parser
checks each wrapper and its arguments in order, up to 32 nested generic levels.
Those types never establish a receiver identity. Reordered arguments, multiple
indirect results and unsupported layouts keep the generic body reachable.

A constrained default keeps all of its protocol and same-type requirements in
the signature comparison. A comma inside a tuple or a nested type such as
`Dictionary<String, Array<Int>>` stays within that requirement. Generic
superclass bounds such as `Self: Base<Int>` and suppressed constraints such as
`Self: ~Copyable` participate in signature comparison. Only direct nominal
constraints on `Self` can identify the receiver's protocol.

If `Child` refines `Feature`, either protocol's extension can supply the default
for a requirement on the other. The graph checks for a chain of compiler
`base_protocol` entries from the more specific protocol to its ancestor for
that receiver and module. A shared ancestor or a chain for a different
conforming type is insufficient.

A type can also conform independently to `Feature` and `Other`, with an
extension on `Other` supplying `Feature.reduce()`. The graph starts from
protocols listed on the type or its extensions that have matching witness
tables for the same receiver and module. Both protocols must be reachable
from these declarations. For example, a type declaring only `Combined`
needs both branches of `Combined: Feature, Other` in its `base_protocol`
records. An inherited witness table alone cannot replace a missing link.

### Protocol identity

SIL can print `Feature` in the witness convention and table header while
printing `Group.Feature` in the default method's constraints. The demangled
witness symbol identifies the conforming type and the protocol. The convention
must agree with that identity. Only the full protocol path participates in
the relationship checks.

`SILConformances` parses each printed Swift declaration header with SwiftSyntax.
This preserves the enclosing type or extension, separates attributes from
protocol names, and expands the components of `Feature & Other` without
collecting names inside generic superclass arguments. SwiftParser 600 predates
`nonisolated` conformances, so the parser treats that modifier as an attribute
in its temporary header.

For each receiver and module, the parser reconciles table labels with the
declared conformances and qualified method slots such as `#Group.Feature.reduce`.
In `#Group.Feature."..<"`, the periods inside the quoted operator belong to
the member name. The protocol is still `Group.Feature`.
A marker protocol without slots can use a unique protocol declaration.
Duplicate table labels or conflicting names supply no conformance edges.
Ordinary witness targets remain available for broad dispatch.

Associated types, constructed generic types, packs and opened existentials cannot
establish a concrete receiver. Narrowing a witness requires one captured
implementation in both its emitter-scoped and ordinary concrete table.
Ambiguous type names, conflicting
fragments, multiple emitters, absent implementations or missing/version-mismatched
evidence preserve broad dispatch. Context creation is limited to eight parameters,
32 substitutions per body and 4,096 vertices overall; exhausting a budget retains
the ordinary broad body. Unsupported SDK dispatch remains conservative.

The unbound generic body remains available for unknown and escaped calls. Paths
through a recorded generic witness that remains broad, including a concrete
context whose witness lookup failed, are described as possible dependencies
through unresolved generic dispatch in unit explanations and UI mapping reasons.
Dispatch binding records the candidate edges supplied by those broad witnesses.
Only paths traversing one of those edges receive that wording: unrelated direct
calls, contextual direct calls, concrete witnesses and paths ending at the generic
body keep their ordinary dependency explanations. An independent known edge to the
same target also takes precedence over a broad witness candidate.
UI feature dependencies preserve that uncertainty transitively, including through
cycles. An independent confirmed match takes precedence and supplies its own
explanation path, regardless of feature order.
Missing older evidence cannot always identify the uncertainty more precisely.
JSON and compact archives preserve the optional evidence. Earlier proof versions
disable narrowing. Proof versions 2 through 8 retain their recorded unresolved edges.
Compiler-fragment and revision cache identities advance with the new proof.

## Validation

`compiledGenericDispatchPreservesConcreteContexts` compiles real Swift Testing
sources using both supplementary capture SIL and replay SIL. It checks ordinary
graph paths, dense-index paths, unit `dependency` explanations and UI
`explicitMapping` matches, including JSON and compact archive round trips.
Controls cover separate conformances, direct property access, a genuine Notes
call, both concrete calls in one body, generic relays, recursion, existential and
escaped calls, mixed direct/escaped references, independent direct and contextual
calls inside unbound generic bodies, and missing, conflicting,
ambiguous or differently owned evidence. A separately compiled module with its own
`Sharing` type verifies that an imported receiver cannot be mistaken for the local
conformance when its witness table is absent, including when a dictionary with
nested type arguments precedes the receiver and a local namesake follows it.
Missing and ambiguous witness controls verify uncertainty wording after archive
round trips. Dependency controls cover possible-only chains and cycles, mixed
confirmed/possible matches, and both feature orders in both selector modes.
Generic-helper edits verify that stopping at an unbound body introduces no
dispatch uncertainty. Candidate binding controls cover independent concrete edges
and overlapping direct/concrete targets for both table and source fallback binding.
Repeated dispatch resolution and source binding preserve the graph.

The default witness controls cover ordinary and `inout` arguments, an indirect
associated result, and a reducer with both arguments and an indirect result.
They check both a disjoint Sharing call and a real Notes call in both selectors.
Additional cases exercise associated state and action types, a generic result
wrapper, swapped addresses, mismatched conventions and escaped method references.
The constrained and refining protocol controls also check nested same-type
requirements, class receiver loads, parent and child defaults, multi-level
refinement, missing conformance records and mismatched constraints.
Ownership controls cover explicit borrowing and consuming methods, a borrowed
reference passed to a consuming default, and missing or mismatched retains.
The independent-protocol controls cover direct and inherited conformances,
composition aliases, nested receivers, nested protocols, annotated conformances,
indirect enums, SPI declarations and same-named types in different scopes.
They remove each conformance or inheritance link in turn and check ambiguous
getters. Associated-type cases exercise optional results,
array and dictionary state, and conflicting substitutions inside generic wrappers.

The native reproduction uses app-hosted Swift Testing unit tests and two separate
`@MainActor` Swift Testing UI suites which launch and terminate the app. Only
`notesValue()` changes from `1` to `2` in `App/Notes.swift`. Each variant starts
with fresh DerivedData, strict source mappings, `diagnosticLineColumn`, declared
runtime policy, disabled coverage and a retained head-only capture:

```sh
python3 Scripts/xcode_generic_dispatch_test.py \
  --tool /path/to/swift-test-impact \
  --destination 'platform=iOS Simulator,id=SIMULATOR_UUID' \
  --output /tmp/generic-dispatch-controls.json
```

| Sharing body | Positive unit dependencies | Positive UI mappings |
| --- | --- | --- |
| `send(Sharing())` | Notes | NotesUI |
| `Sharing().value` | Notes | NotesUI |
| `send(Notes())` | Notes, Sharing | NotesUI, SharingUI |
| `unknown(Sharing())` through `any Feature` | Notes, Sharing (possible) | NotesUI, SharingUI (possible) |

The retained controls use Xcode 27.3, Swift 6.4.4 and iOS Simulator 26.2.
The [original native ledger](GenericDispatchIntegration.json) records the four
zero-argument controls. The script also checks `argument`, `inout`, `indirect`
and `combined` against the `send(Sharing())` row and `combinedNotes` against
the `send(Notes())` row. Each variant requires one head build, three consumed
capture modules, no base compiler build or compiler replay, and a successful
`verify-build`.

All four tests remain selected in every native variant due to the independent
`head_only_runtime_uncertainty`, `head_only_test_host` and
`swift_testing_discovery_effects` fallbacks. The improved paths and mapping matches
do not establish test execution, consumer adoption, runtime savings or CI savings.
