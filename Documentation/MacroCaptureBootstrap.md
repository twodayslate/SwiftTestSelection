# Explicit macro process bootstrap

Some macOS sessions stall executable compiler plugins during Foundation encoding
initialization or logging-service registration. Capture supports two explicit
inputs for those host processes:

```sh
IMPACT_CAPTURE_MACRO_TEXT_ENCODING=inherit \
IMPACT_CAPTURE_MACRO_ACTIVITY_MODE=disable \
swift-test-impact select ... --head-only --build-time-sil Scripts/capture-build.py
```

The encoding opt-in accepts the inherited `__CF_USER_TEXT_ENCODING` value or an
explicit hexadecimal triple for the current UID. The optional activity input
accepts only `disable` and requires the encoding bootstrap. Neither setting is
enabled automatically. `OS_ACTIVITY_MODE` affects the executable macro process;
it does not disable application logging or compiler diagnostics.

The capture helper compiles a small libSystem-only launcher which installs those
exact values before executing the original plugin. The compiler's sandbox,
original plugin bytes, arguments, standard I/O protocol and SDK library/server
loading remain in place. Capture seals the selected policy, closed launcher
source and executable, receipt and original plugin. Verification requires the
receipt policy to match the build identity, then checks the exact expected source
and every sealed file. Changing the policy requires fresh compatible products;
replay cannot silently add a different environment.

The local native reproducer used the same captured TCA macro executable and a
small attached-macro invocation. The default process timed out at 15 seconds with
no diagnostics; the explicit activity setting expanded the probe and returned its
expected compiler errors in 0.20 seconds. A stack sample of the stalled app build
showed Swift runtime tracing waiting in `os_log_create` and logging-service
bootstrap. This establishes a bounded local workaround, not a performance or
production compiler-correctness benchmark. Fresh complete app capture and normal
validation are still required.

Native launcher tests check the child environment and argument preservation,
unchanged parent environment, the closed opt-in, parallel reuse and changed
files/policies. Swift capture tests cover both receipt versions, source
substitution, policy mismatches and retained-input verification.
