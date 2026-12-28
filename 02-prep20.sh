#!/bin/bash
# Prep for the 18.04 -> 20.04 hop. Everything except the hop itself, so the
# reboot that the pre-upgrade dist-upgrade demands can happen in between.
# do-release-upgrade refuses to run while /var/run/reboot-required exists.
exec >>/var/log/jetson-20-upgrade.log 2>&1
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none

echo "==== $(date -Is) focal prep ===="
. /etc/os-release; echo "from: $PRETTY_NAME"

if [ "${VERSION_ID}" != "18.04" ]; then
    echo "REFUSING: expected 18.04, found ${VERSION_ID}"
    echo "EXIT=99"
    exit 99
fi

# ---- global dpkg behaviour for the whole hop (no conffile prompts) ----
cat >/etc/apt/apt.conf.d/99jet-migrate <<'EOF'
Dpkg::Options { "--force-confdef"; "--force-confold"; };
EOF

# ---- keep the L4T/OpenCV packages from being pruned by the upgrader ----
for p in $(dpkg-query -W -f='${Package}\n' 'nvidia-l4t-*' 'libopencv*' 2>/dev/null); do
    apt-mark hold "$p" >/dev/null 2>&1
done
echo "held: $(apt-mark showhold | wc -l) packages"

# ---- third-party sources out of the way (idempotent) ----
. "$(dirname "$0")/lib-apt-sources.sh"
disable_third_party_sources pre20

# ---- freeze held packages that still have a newer archive candidate ----
# Shared helper: single implementation for both prep phases (the two copies
# had drifted before; one carried a comment-syntax bug that kills all of apt).
. "$(dirname "$0")/lib-pin-held.sh"
freeze_held_packages || { echo "EXIT=1"; exit 1; }

# ---- current system fully up to date first (the upgrader insists) ----
# Fail loudly: a half-finished prep would still print PREP20_DONE and the
# runner would move on to a hop that cannot succeed.
apt_ok=0
for i in 1 2 3; do
    if apt-get update >/tmp/aptupdate.log 2>&1; then apt_ok=1; break; fi
    echo "apt-get update failed (attempt $i)"
    sleep 30
done
if [ "$apt_ok" -ne 1 ]; then
    echo "FAILED: apt-get update"
    tail -6 /tmp/aptupdate.log
    echo "EXIT=1"
    exit 1
fi
apt-get -y dist-upgrade || { echo "FAILED: apt-get dist-upgrade"; echo "EXIT=1"; exit 1; }
apt-get -y -f install || { echo "FAILED: apt-get -f install"; echo "EXIT=1"; exit 1; }
dpkg --force-confold --force-confdef --configure -a

# ---- LTS prompt + upgrader metapackage ----
f=/etc/update-manager/release-upgrades
if [ -f "$f" ]; then
    sed -i 's/^Prompt=.*/Prompt=lts/' "$f"
else
    mkdir -p /etc/update-manager
    printf 'Prompt=lts\n' > "$f"
fi
grep -q '^Prompt=lts' "$f" || printf 'Prompt=lts\n' >> "$f"
apt-get -y install update-manager-core

echo "reboot_required=$([ -f /var/run/reboot-required ] && echo yes || echo no)"
echo "upgradable=$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l) iU=$(dpkg -l | awk '$1=="iU"' | wc -l)"
echo "l4t: $(dpkg-query -W -f='${Status}' nvidia-l4t-core 2>/dev/null)"
echo "PREP20_DONE"
