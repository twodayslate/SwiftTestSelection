# Scalar TaskLocal SIL capture

`Swift-6.4.4.sil` retains the two TaskLocal globals and seven relevant function
definitions from a real compilation of `Scope.swift` with Xcode 27.3 (27C47),
Apple Swift 6.4.4, on arm64 macOS. Instructions, SDK signatures, ownership,
debug locations and normal/error successors are preserved. Unrelated functions,
nominal declarations, dispatch tables and debug-scope declarations are omitted.

To reproduce a full capture with that toolchain:

```sh
PLATFORM=$(xcrun --sdk macosx --show-sdk-platform-path)
swiftc -module-name UI -whole-module-optimization -Onone -g \
  -F "$PLATFORM/Developer/Library/Frameworks" \
  -I "$PLATFORM/Developer/usr/lib" \
  -emit-sil Scope.swift -o full.sil
```

Retain the TaskLocal initialization token and immutable storage globals, the
initializer and addressor, `Marker.forward` and its closure, and the SDK
`withValueNonisolatedNonsending`, `withValueImpl` and `key` definitions. Private
symbol discriminators and source paths depend on the compilation directory.

`capturedScalarTaskLocalContract` checks the positive proof, archive round trips,
corrupted instructions and missing evidence on every supported test toolchain.
The compiled controls separately expect conservative fallback on pre-6.4 SDKs;
their bodies do not match the captured caller-isolated ABI contract.

`UUID-Swift-6.4.4.sil` contains the equivalent native capture of `UUIDScope.swift`
with an optional Foundation UUID key and a fresh UUID scoped value. It preserves
the same two globals and seven complete function definitions. Reproduce it with
`swiftc -parse-as-library -module-name UI -Onone -g -emit-sil UUIDScope.swift`.
The shared archive/rejection control exercises both ABI fixtures on older test
toolchains; the native compiler matrix separately checks its own emitted ABI.
