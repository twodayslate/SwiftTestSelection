# Linked Foundation classes during Swift Testing discovery

Hostless discovery enumerates Swift Testing registrations; it does not construct
arbitrary Foundation subclasses. The linked-image inventory accepts direct
`UserDefaults`, `FileManager` and `NSExtensionContext` subclasses with no class
methods. Principal-class and extension bundle metadata, categories, `+load`,
image constructors, interposition and unsupported superclass identities remain
unverified. Instance initializers, overrides, destruction and shared state keep
their ordinary compiler and runtime dependencies.

Inventory version 12 additionally accepts direct `URLProtocol` subclasses whose
only class methods are the SDK request callbacks `canInit(with:)` and
`canonicalRequest(for:)`. Both are request-time callbacks. Neither is a test
discovery hook. A subclass may implement either, both or neither; any additional
class method retains fallback.

The contract checks each actual linked selector, Objective-C type encoding and
demangled Swift implementation against that exact subclass. For supported thin
64-bit little-endian images, it resolves a relative method name through the
selector-reference section and the platform decoder's explicit rebase target.
The target must contain a bounded, terminated ASCII selector in the linked
method-name section. A Swift name alone cannot establish the selector: an
Objective-C alias could designate `+initialize`. Unsupported fixups, method-table
layouts, missing bytes or symbols and ambiguous sections retain fallback.

This establishes linked registration behavior only. `URLSession` callback
ownership, global `URLProtocol.registerClass`, startup networking and request
effects remain separate obligations. Passing this check does not make a
protocol's callbacks pure or limit their consumers to the test containing its
declaration. Fresh capture is required; older linked inventories cannot acquire
this contract during replay.

The native controls compile actual Swift Testing objects, inspect linked bundles
and execute separate test processes. Discovery leaves a marker absent; an actual
consumer constructs the Foundation fixture or receives a response through its
session-local URL protocol and creates the marker. Extra class hooks are refused.
Changing only the linked request selector to `initialize` is also refused while
retaining its original Swift implementation symbol. Missing selector sections
and out-of-range references are rejected. Effectful request callbacks and global
registration remain unbounded in the ordinary runtime proof.

```sh
swift test --filter 'linkedFoundationInstancesArePassiveOnlyWithoutMetaclassHooks|linkedURLProtocolRequestCallbacksDoNotRunDuringDiscovery|linkedDiscoveryReportsEveryUnsupportedClassWithoutAcceptingThem|hostlessDiscoveryFollowsTransitiveRetainedFrameworks'
```

These controls establish the stated discovery contract. They do not establish
exact selection or CI savings for an entire application.
