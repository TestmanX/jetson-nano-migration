#!/bin/bash
# Hop 20.04 -> 22.04. Runs detached; logs survive a reset.
# Prep (dist-upgrade, reboot) belongs to 05-prep22.sh: the upgrader refuses
# while anything is upgradable OR while /var/run/reboot-required is set.
# NVIDIA/l4t sources stay disabled afterwards; CUDA 10.2 lives in /usr/local/cuda.
exec >>/var/log/jetson-22-upgrade.log 2>&1
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none

echo "==== $(date -Is) starting 22.04 upgrade ===="
. /etc/os-release; echo "from: $PRETTY_NAME"
echo "held: $(apt-mark showhold | tr '\n' ' ')"

if [ "${VERSION_ID}" != "20.04" ]; then
    echo "REFUSING: expected 20.04, found ${VERSION_ID}"
    echo "EXIT=99"
    exit 99
fi

if [ -f /var/run/reboot-required ]; then
    echo "REFUSING: /var/run/reboot-required present; reboot first"
    sort -u /var/run/reboot-required.pkgs 2>/dev/null
    echo "EXIT=98"
    exit 98
fi

# a zero from a broken tool is not a zero: prove apt still parses first
apt-cache policy >/dev/null 2>&1 \
    || { echo "FAILED: apt cannot read its configuration"; echo "EXIT=96"; exit 96; }

up_list=$(apt list --upgradable 2>/dev/null | tail -n +2 | cut -d/ -f1)
echo "upgradable=$(printf '%s\n' "$up_list" | grep -c .)"
# do-release-upgrade refuses while ANY package has a newer candidate. Held
# packages count too (python-apt's is_upgradable() ignores hold); the prep
# phase pins them at the installed version so they disappear from this list.
# If any remain, the pin did not do its job -- refuse, do not attempt the hop.
if printf '%s\n' "$up_list" | grep -q .; then
    echo "REFUSING: packages still upgradable; run 05-prep22.sh first"
    apt list --upgradable 2>/dev/null | tail -n +2 | head -10
    echo "EXIT=97"
    exit 97
fi

# keep L4T r32 (bionic-built) packages out of the jammy resolution
. "$(dirname "$0")/lib-apt-sources.sh"
disable_third_party_sources pre22

# Shared retry loop (retries only transient network failures).
. "$(dirname "$0")/lib-hop.sh"
run_release_hop 22.04 /var/log/jetson-22-upgrade.log
rc=$?

echo "==== do-release-upgrade rc=$rc at $(date -Is) ===="
. /etc/os-release; echo "to: $PRETTY_NAME"
echo "audit:"; dpkg --audit
echo "iU=$(dpkg -l | awk '$1=="iU"' | wc -l) upgradable=$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l)"
echo "l4t: $(dpkg-query -W -f='${Status}' nvidia-l4t-core 2>/dev/null)"
echo "cuda: $(ls /usr/local/cuda/bin/nvcc 2>/dev/null || echo MISSING)"
echo "reboot_required=$([ -f /var/run/reboot-required ] && echo yes || echo no)"
echo "EXIT=$rc"
