#!/bin/bash
# Bounded retry helper, sourced by phase scripts that call apt/Pro/network.
#
# Usage:
#   retry <attempts> <delay_seconds> <command> [args...]
#
# Returns the command's exit code; logs each failed attempt. Used for transient
# network errors (DNS races after boot, flaky uplink). Permanent failures burn
# one attempt per retry and still return non-zero, so callers keep failing hard.
retry() {
    local tries=$1 delay=$2
    shift 2
    local n=1 rc
    while true; do
        "$@"
        rc=$?
        if [ "$rc" -eq 0 ]; then
            return 0
        fi
        if [ "$n" -ge "$tries" ]; then
            echo "retry: giving up after $n attempt(s) (rc=$rc): $*" >&2
            return "$rc"
        fi
        echo "retry: attempt $n/$tries failed (rc=$rc); sleeping ${delay}s: $*" >&2
        sleep "$delay"
        n=$((n + 1))
    done
}
