#!/bin/bash
# Shared do-release-upgrade retry loop, sourced by 03-upgrade20.sh and
# 06-upgrade22.sh.
#
# The meta-release fetch is a plain HTTPS request and can fail transiently
# (post-boot DNS race, flaky uplink). Retry only real network failures and
# stop as soon as the release actually changed, so a partially completed
# upgrade is never re-entered.
run_release_hop() {
    local target=$1
    local log=$2
    local attempt=1 rc=0

    while [ "$attempt" -le 3 ]; do
        echo "---- do-release-upgrade attempt $attempt ----"
        do-release-upgrade -m server -f DistUpgradeViewNonInteractive
        rc=$?
        . /etc/os-release
        echo "attempt $attempt: rc=$rc os=$PRETTY_NAME"
        [ "${VERSION_ID}" = "$target" ] && break
        [ "$rc" -eq 0 ] && break
        if ! tail -n 40 "$log" 2>/dev/null | \
             grep -qE 'Failed to connect|Temporary failure|Could not resolve|Network is unreachable|Connection timed out'; then
            echo "non-transient failure; not retrying"
            break
        fi
        attempt=$((attempt + 1))
        [ "$attempt" -le 3 ] && { echo "retrying in 60s"; sleep 60; }
    done
    return "$rc"
}
