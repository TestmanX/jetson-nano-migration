#!/bin/bash
# Bring focal fully up to date before the jammy hop.
# do-release-upgrade refuses with "Please install all available updates for
# your release before upgrading" while anything is upgradable, so this is a
# separate phase with its own reboot (the dist-upgrade sets reboot-required).
exec >>/var/log/jetson-22-upgrade.log 2>&1
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none
OPTS='-y -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef'

echo "==== $(date -Is) jammy prep ===="
. /etc/os-release; echo "from: $PRETTY_NAME"

if [ "${VERSION_ID}" != "20.04" ]; then
    echo "REFUSING: expected 20.04, found ${VERSION_ID}"
    echo "EXIT=99"
    exit 99
fi

# repair any unpacked/broken package before touching anything else: one iU
# package makes every subsequent apt transaction fail (see 01-strip-desktop.sh)
if dpkg -l 2>/dev/null | awk '$1 ~ /^(iF|iU|iH)$/ {f=1} END{exit !f}'; then
    echo "### repairing unpacked packages"
    apt-get $OPTS -f install 2>&1 | tail -3
    dpkg --force-confold --force-confdef --configure -a 2>&1 | tail -4
fi

# ---- freeze held packages that still have a newer archive candidate ----
# Shared helper: single implementation for both prep phases (the two copies
# had drifted before; one carried a comment-syntax bug that kills all of apt).
. "$(dirname "$0")/lib-pin-held.sh"
freeze_held_packages || { echo "EXIT=1"; exit 1; }

if ! apt-cache policy >/dev/null 2>&1; then
    echo "FAILED: apt cannot read its configuration; refusing to continue"
    apt-cache policy 2>&1 | head -3
    exit 1
fi

# apt-get update can exit non-zero *after* successfully fetching the lists when
# a Post-Invoke-Success hook misbehaves. The usual culprit right after a hop is
# appstreamcli, whose binary and libappstream4 are momentarily out of sync:
#   appstreamcli: symbol lookup error: undefined symbol: AS_APPSTREAM_METADATA_PATHS
# The lists themselves are fine (Hit:/Get: lines), and the follow-up
# dist-upgrade is exactly what fixes the mismatch -- so do not abort on this.
if ! apt-get update >/tmp/aptupdate.log 2>&1; then
    if grep -qE 'appstreamcli: symbol lookup error|Post-Invoke-Success' /tmp/aptupdate.log; then
        echo "WARN: apt update hook failed (appstreamcli/libappstream4 mismatch); lists were fetched"
        tail -2 /tmp/aptupdate.log
    else
        echo "FAILED: apt-get update"
        tail -6 /tmp/aptupdate.log
        exit 1
    fi
fi
apt-get $OPTS dist-upgrade || { echo "FAILED: apt-get dist-upgrade"; exit 1; }

# now that packages are consistent, the hook must pass cleanly
if ! apt-get update >/tmp/aptupdate2.log 2>&1; then
    echo "WARN: apt update still failing after dist-upgrade"
    tail -4 /tmp/aptupdate2.log
fi
apt-get $OPTS -f install
dpkg --force-confold --force-confdef --configure -a
apt-get -y autoremove

# re-assert the LTS prompt: dist-upgrade may have rewritten the file
f=/etc/update-manager/release-upgrades
grep -q '^Prompt=lts' "$f" 2>/dev/null || {
    mkdir -p /etc/update-manager
    printf 'Prompt=lts\n' > "$f"
}

echo "upgradable=$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l) held=$(apt-mark showhold 2>/dev/null | wc -l) iU=$(dpkg -l | awk '$1=="iU"' | wc -l)"
echo "reboot_required=$([ -f /var/run/reboot-required ] && echo yes || echo no)"
echo "l4t: $(dpkg-query -W -f='${Status}' nvidia-l4t-core 2>/dev/null)"
echo "PREP22_DONE"
