#!/bin/bash
# Hop 18.04 -> 20.04 (focal). Detached; logs survive a reset.
# Prep (holds, source disabling, dist-upgrade) lives in 02-prep20.sh: the
# upgrader refuses to run while /var/run/reboot-required is set, so the
# runner reboots between the two.
# NVIDIA/l4t bionic sources stay disabled afterwards (bionic debs are not
# installable on jammy); CUDA 10.2 comes from the pre-installed /usr/local/cuda.
exec >>/var/log/jetson-20-upgrade.log 2>&1
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none

echo "==== $(date -Is) starting 20.04 upgrade ===="
. /etc/os-release; echo "from: $PRETTY_NAME"

if [ "${VERSION_ID}" != "18.04" ]; then
    echo "REFUSING: expected 18.04, found ${VERSION_ID}"
    echo "EXIT=99"
    exit 99
fi

if [ -f /var/run/reboot-required ]; then
    echo "REFUSING: /var/run/reboot-required present; reboot first"
    echo "--- packages requiring reboot ---"
    cat /var/run/reboot-required.pkgs 2>/dev/null | sort -u
    echo "EXIT=98"
    exit 98
fi

grep -q '^Prompt=lts' /etc/update-manager/release-upgrades 2>/dev/null \
    || { echo "REFUSING: Prompt=lts not configured (run 02-prep20.sh)"; echo "EXIT=97"; exit 97; }

# do-release-upgrade refuses while ANY package has a newer candidate, held
# ones included (python-apt's is_upgradable() ignores hold). prep pins them;
# prove both that apt works and that nothing is upgradable before hopping.
apt-cache policy >/dev/null 2>&1 \
    || { echo "REFUSING: apt cannot read its configuration"; echo "EXIT=96"; exit 96; }

up_list=$(apt list --upgradable 2>/dev/null | tail -n +2 | cut -d/ -f1)
if printf '%s\n' "$up_list" | grep -q .; then
    echo "REFUSING: packages still upgradable; run 02-prep20.sh first"
    apt list --upgradable 2>/dev/null | tail -n +2 | head -10
    echo "EXIT=97"
    exit 97
fi

# Shared retry loop (retries only transient network failures).
. "$(dirname "$0")/lib-hop.sh"
run_release_hop 20.04 /var/log/jetson-20-upgrade.log
rc=$?

echo "==== do-release-upgrade rc=$rc at $(date -Is) ===="
. /etc/os-release; echo "to: $PRETTY_NAME"
echo "audit:"; dpkg --audit
echo "iU=$(dpkg -l | awk '$1=="iU"' | wc -l) upgradable=$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l)"
echo "l4t: $(dpkg-query -W -f='${Status}' nvidia-l4t-core 2>/dev/null)"
echo "cuda: $(ls /usr/local/cuda/bin/nvcc 2>/dev/null || echo MISSING)"
echo "reboot_required=$([ -f /var/run/reboot-required ] && echo yes || echo no)"
echo "EXIT=$rc"
