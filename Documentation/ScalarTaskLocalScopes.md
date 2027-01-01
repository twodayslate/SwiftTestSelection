# Authenticated scalar TaskLocal scopes (#131)

The bounded Swift Testing runtime proof accepts an immutable, macro-generated
`TaskLocal<Int>` key with a literal default and a literal `Int` scoped value,
when a stack closure forwards the test continuation exactly once. For example:

```swift
enum Scope { @TaskLocal static var value = 0 }

private func forward(_ run: @Sendable () async throws -> Void) async throws {
    try await Scope.$value.withValue(1) { try await run() }
}
```

The outer `provideScope` can use the existing guarded forwarding proof. A TaskLocal
declaration in an unchanged source file does not itself broaden unrelated edits.
The initial supported payload is `Swift.Int` on the captured 64-bit ABI; other
scalar types remain conservative until their construction/lifetime shapes have
contracts. No source annotation or mapping opts a callback into this proof.

An independent whole-body contract also accepts `TaskLocal<Foundation.UUID?>`
initialized to nil and scoped with a freshly constructed `Foundation.UUID()`.
The addressor's demangled type must identify Foundation's UUID, not a same-named
project type. The captured call must construct only that SDK value in the
optional payload, borrow the continuation on the stack, and destroy the same
optional on both normal and error exits. The default nil initializer retains
its separate authenticated contract. Arbitrary optional payloads do not gain
this lifetime or construction proof.

This models a case identity, not filesystem, preference or application isolation.
The callback's actual effects still need their own proof. The native controls
retain fallback for shared writes, foreign callbacks, key aliases, a non-nil
default and a project UUID with effectful destruction. Missing authenticated
Foundation identity, project replacement of its constructor, corrupted push/pop
or cleanup instructions and incomplete archive evidence also reject narrowing.
All 16 compiled scalar/UUID cases, six nested nil-storage cases and both captured
ABI fixtures pass. These finite controls do not establish consumer-app exactness.

## Required evidence

Whole-body SIL templates check the generated immutable storage, one-time token,
initializer, scoped call, and SDK implementation. The compiler demangler must
identify the addressor's type as `Swift.TaskLocal<Swift.Int>`. A matching source
spelling alone cannot authenticate it. The initializer only constructs a literal
scalar using the exact SDK TaskLocal constructor and stores the result in the
captured `sil_global [let]` slot. Generated TaskLocal macro locations, that slot,
and the addressor/initializer references must agree.

The captured Swift 6.4.4 SDK `withValueNonisolatedNonsending` body must copy its
scalar argument and forward the operation unchanged to `withValueImpl`. The
latter obtains the SDK key, pushes one binding, invokes the operation once, and
removes the same binding on both its normal and error successors. The captured
key getter must only cast that final SDK object's identity to its raw key.
These contracts use the SDK's exact constructor and literal-string ABI symbols;
a project implementation of any contracted SDK symbol invalidates the proof.
There is no project deinitializer for `Swift.Int`, and the immutable static key
retains the final SDK TaskLocal object. String lifetime operations are limited
to the compiler's literal diagnostic filename.

The scope template checks stack capture of the same borrowed continuation, its
non-escaping conversion, and balanced closure, scalar-stack, string, and key
cleanup on both successors. Cancellation does not introduce a separate callback
or skip the operation: a thrown cancellation follows the checked error cleanup;
a handled cancellation follows normal cleanup. The proof does not assume that
the operation succeeds or suppress an error. Unknown SDK bodies, additional
operations, substitutions, ownership conversions, or control-flow shapes fail
closed. Debug annotations, SSA numbering and scalar/file literal contents do not
affect the contract.

The captured closure separately needs the existing continuation and transitive
effect proofs. Its actual dependencies remain in the graph. Exactly-once
forwarding can therefore be supported while shared mutation or an opaque foreign
callback still makes the scope unsupported. This does not infer TaskLocal
propagation through arbitrary foreign callbacks, Core Data, detached tasks or
escaping work.

Evidence is optional and versioned in JSON and compact graph archives. Missing,
conflicting or unknown-version fragments, missing type authentication, extra
state/dispatch edges, and incomplete inventories retain fallback. Both compiler
fragment and revision cache identities advance with this contract. Existing
linked, hosted and UI process discovery checks remain independent.

## Reproduction and controls

`compiledScalarTaskLocalScopes` compiles positive and negative sources and checks
exact selection through both archive formats. On pre-6.4 toolchains, it checks
that the unrecognized SDK ABI retains scalar-scope fallback. The independent
`capturedScalarTaskLocalContract` uses the retained Swift 6.4.4 SIL fixture to
exercise the positive proof, corrupted instructions and missing evidence even
on those older test runners. The compiled controls also corrupt emitted push/pop,
stack capture, scalar transfer and immutable-storage instructions, and remove
individual evidence fragments and provenance. `compiledTestingRuntimeCallbacks`
retains the previous controls, including unsupported `Bool` TaskLocal scopes.
The release regression selection recorded in the ledger passes all 26 tests,
including parameterized cases.

The native fixture uses unchanged `UnitTests/RuntimeScope.swift` registered in the
UnitTests sources phase, a hostless UnitTests target, strict mappings, declared
runtime policy, diagnostic line/column policy, and disabled coverage. Only
Other.two's assertion message changes between base and head. Each variant has
one retained head build, no base compiler build or compiler replay, and passes
`verify-build`. The native script checks the independent UI discovery diagnostic
and does not execute the test bodies:

```sh
python3 Scripts/xcode_scalar_tasklocal_test.py \
  --tool /path/to/swift-test-impact \
  --destination 'platform=iOS Simulator,id=SIMULATOR_UUID' \
  --output /tmp/tasklocal-controls.json
```

The [native capture ledger](ScalarTaskLocalIntegration.json) publishes exact IDs,
callback audits, inventory, graph/source digests and retained capture paths.
The December 18 controls use Xcode 27.3, Swift 6.4.4 and iOS Simulator 26.2.
Every row independently selects `CheckoutUITests/Smoke/smoke()` with
`swift_testing_discovery_effects`; it is additional to the UnitTests IDs below.

| Scope body | Supported | Continuation bounded | Exact UnitTests selection |
| --- | --- | --- | --- |
| Scalar `TaskLocal<Int>.withValue` | yes | yes | `UnitTests/Other/two()` |
| Forwarding + empty defer, TaskLocal declaration retained | yes | yes | `UnitTests/Other/two()` |
| Shared-global defer | no | yes | `UnitTests/Other/two()`, `UnitTests/Scoped/one()` |
| Scalar scope whose callback mutates a global | no | yes | `UnitTests/Other/two()`, `UnitTests/Scoped/one()` |
| UUID directory + cleanup + `TaskLocal<URL?>` | no | no | `UnitTests/Other/two()`, `UnitTests/Scoped/one()` |

Selection precision does not establish native execution timing or CI savings.
Filesystem/preferences cleanup, SnapshotTesting, application termination and
orientation cleanup remain outside this contract and the consumer's complete
adoption gate remains open.
