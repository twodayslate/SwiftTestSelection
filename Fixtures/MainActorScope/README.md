# MainActor callback lifetime

`Swift-6.4.4.sil` retains the native `forward`, defer and hook bodies from
`Scope.swift`, plus the SDK getter declaration. It was compiled with Xcode
27.3 / Swift 6.4.4, `-whole-module-optimization -Onone -g -emit-sil` on macOS.
Only the temporary source path is replaced with `Scope.swift`.

The control proves an executor-only SDK singleton lifetime. It preserves the
ordinary defer-to-hook dependency and both normal/error cleanup paths. Tests
reject malformed releases, escapes, aliases, loops, substituted SDK identities,
missing evidence and unknown versions. It supplies neither application cleanup
nor filesystem, shared-state or process-isolation evidence.
