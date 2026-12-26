#!/bin/bash
# Same queue for every runner registration under the Mac's CI account.
set -euo pipefail
export SATELLITES_STATE_DIR="$HOME/.cache/satellites"
export HEAVY_DIR="$SATELLITES_STATE_DIR/heavy"
export HEAVY_MIN=1 HEAVY_MAX=1 HEAVY_WAIT_MAX=21600 HEAVY_MIN_FREE_GB=15
export JOB_SIM_GRACE=2 JOB_SIM_SLIM=0
unset HEAVY_SLOT_HELD SATELLITES_JOB_ID SIM_UDID
if ! command -v satellites >/dev/null; then
    # A job-local executable is fine. The locks and device records must be shared.
    tools=$(mktemp -d "${RUNNER_TEMP:?}/satellites.XXXXXX")
    curl -fsSL --retry 3 --max-time 120 -o "$tools/source.tgz" \
        https://codeload.github.com/joshuanewton/satellites/tar.gz/529195d641a5525202f7715f341e1754f95dde1b
    echo "b777cc282cdfd9d12a0d090335ea0dd2ce788c03ffd7625fad114f06d5d13196  $tools/source.tgz" | shasum -a 256 -c - >&2
    tar -xzf "$tools/source.tgz" --strip-components 1 -C "$tools"
    export PATH="$tools/bin:$PATH"
fi
[[ $(satellites --version) == 'satellites 0.3.0' ]] || { echo 'Expected Satellites 0.3.0' >&2; exit 69; }
export CI_QUEUE_START
CI_QUEUE_START=$(date +%s)
# Expand variables after acquiring the slot.
# shellcheck disable=SC2016
exec satellites heavy-slot -- bash -euc '
    [[ "${HEAVY_SLOT_HELD:?}" == 1 ]] || exit 70
    printf "Satellites slot 1 acquired after %ss\n" "$(( $(date +%s) - CI_QUEUE_START ))" >&2
    # A global SimSlim watcher can mutate stock devices across projects.
    processes=$(ps -axww -o command=)
    if grep -Eq "^[[:space:]]*([^[:space:]]*/)?simslim[[:space:]]+([^[:space:]]+[[:space:]]+)*watch([[:space:]]|$)" <<< "$processes"; then
        echo "A global SimSlim watcher is running. Check this runner before starting new jobs." >&2
        exit 69
    fi
    exec "$@"
' ci-heavy "$@"
