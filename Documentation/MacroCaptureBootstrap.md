# Explicit macro process bootstrap

Some macOS sessions stall executable compiler plugins during Foundation encoding
initialization or logging-service registration. Capture supports three explicit
inputs for those host processes:

```sh
IMPACT_CAPTURE_MACRO_TEXT_ENCODING=inherit \
IMPACT_CAPTURE_MACRO_ACTIVITY_MODE=disable \
IMPACT_CAPTURE_MACRO_LOG_MODE=disable \
swift-test-impact select ... --head-only --build-time-sil Scripts/capture-build.py
```

The encoding opt-in accepts the inherited `__CF_USER_TEXT_ENCODING` value or an
explicit hexadecimal triple for the current UID. The optional activity input
accepts only `disable` and requires the encoding bootstrap. Neither setting is
enabled automatically. The independent log input also accepts only `disable`
and requires the encoding bootstrap; it installs `OS_LOG_DISABLE=YES` in the
executable plugin. These settings affect only executable macro processes, not
application logging or compiler diagnostics. SDK library/server loading retains
its normal environment.

The capture helper compiles a small libSystem-only launcher which installs those
exact values before executing the original plugin. The compiler's sandbox,
original plugin bytes, arguments, standard I/O protocol and SDK library/server
loading remain in place. Capture seals the selected policy, closed launcher
source and executable, receipt and original plugin. Verification requires the
receipt policy to match the build identity, then checks the exact expected source
and every sealed file. Changing the policy requires fresh compatible products;
replay cannot silently add a different environment.
The analyzer also keys analysis reuse on all three resolved policies, including
the inherited encoding value. Invalid policies fail before cache lookup. A
changed bootstrap cannot reuse a graph captured with another environment.

The local native reproducer used the same captured TCA macro executable and a
small attached-macro invocation. The default process timed out at 15 seconds with
no diagnostics; the explicit activity setting expanded the probe and returned its
expected compiler errors in 0.20 seconds. A stack sample of the stalled app build
showed Swift runtime tracing waiting in `os_log_create` and logging-service
bootstrap. Later full-app attempts stalled there again with activity disabled.
The logging opt-in is therefore an additional experiment, not an established
repair. Small probes can also start successfully without it; their results do
not establish reliable full-build completion. Fresh complete app capture and
normal validation are still required. Neither bootstrap is an accuracy or
performance benchmark.

Native launcher tests check the child environment and argument preservation,
unchanged parent environment, the closed opt-in, parallel reuse and changed
files/policies. Swift capture tests cover all three receipt versions, source
substitution, independent activity/log policies, cache identity changes, policy
mismatches and retained-input verification. No bootstrap disables the compiler
sandbox or supplies missing runtime dependency evidence.
