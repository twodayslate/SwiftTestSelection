# Optional native macro logging bootstrap

The capture helper can explicitly initialize Swift's `com.apple.swift` /
`SectionScan` logging channel in its native launcher before executing an
unchanged third-party macro binary:

```sh
IMPACT_CAPTURE_MACRO_TEXT_ENCODING=inherit \
IMPACT_CAPTURE_MACRO_ACTIVITY_MODE=disable \
IMPACT_CAPTURE_MACRO_LOG_BOOTSTRAP=swift \
swift-test-impact select ... --head-only --build-time-sil Scripts/capture-build.py
```

`__CF_USER_TEXT_ENCODING` must contain the current user's explicit hex triple.
The new option accepts only `swift` and requires the other two bootstrap
policies. It is disabled by default. The launcher still executes inside the
compiler's original sandbox, preserves arguments and the original macro binary,
and introduces no general environment, filesystem or permission override.

Version 3 receipts seal the exact C source, launcher executable, original macro
executable, encoding, activity policy and logging-bootstrap policy. The capture
session includes that policy in its compatibility identity. Swift's consumer
independently checks the closed source and rejects mismatched policy/version,
changed receipts or executable bytes, and plugins outside the sealed products.
Existing version 1 and 2 receipts retain their original policy and source checks.

On December 25, a local Xcode 27.3 capture stalled inside the Swift runtime's
logging initialization, waiting for a macOS bootstrap-service reply. A standalone
TCA type-check probe also exceeded a 30-second deadline. Initializing the logging
channel before `exec` let the next probe finish successfully in 0.557 seconds.
After cancelling the stalled build, three alternating probes without bootstrap
also passed (0.720, 0.592 and 0.473 seconds), as did the three bootstrapped probes
(0.500, 0.481 and 0.597 seconds). These observations establish an intermittent
startup problem and a bounded diagnostic option. They do **not** establish a
causal fix, a performance improvement or successful end-to-end app validation.

Validation includes seven native Python launcher tests, ten capture-reuse tests,
and the Swift capture-seal test with version 1/2/3 policy mismatch and tampering
controls. A completed fresh app capture and retained-product checks remain
necessary before adopting an analyzer pin.
