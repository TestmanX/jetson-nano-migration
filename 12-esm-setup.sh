#!/bin/bash
# Post-hop hardening: automatic security updates + Ubuntu Pro/ESM.
# Token, if any, is read from /etc/jetson-pro-token (never from this file),
# mode 0600, removed after a successful attach.
exec >>/var/log/jetson-esm.log 2>&1
export DEBIAN_FRONTEND=noninteractive
OPTS='-y -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef'

echo "==== $(date -Is) ESM/unattended-upgrades ===="
. /etc/os-release; echo "os=$PRETTY_NAME"
. "$(dirname "$0")/lib-retry.sh"

# ---- 1. automatic security updates ----
retry 3 30 apt-get $OPTS install unattended-upgrades \
    || { echo "FAILED: could not install unattended-upgrades"; exit 1; }
cat >/etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::Download-Upgradeable-Packages "1";
APT::Periodic::AutocleanInterval "7";
EOF
grep -q '^Unattended-Upgrade::Automatic-Reboot' /etc/apt/apt.conf.d/50unattended-upgrades 2>/dev/null || \
    printf 'Unattended-Upgrade::Automatic-Reboot "false";\n' >> /etc/apt/apt.conf.d/50unattended-upgrades
systemctl enable --now unattended-upgrades

# ---- 2. Ubuntu Pro / ESM ----
# The token is read from a 0600 file and removed only after a successful
# attach, so a failed attach can be retried without re-pasting the secret.
if [ -s /etc/jetson-pro-token ]; then
    if pro attach "$(tr -d '[:space:]' </etc/jetson-pro-token)"; then
        shred -u /etc/jetson-pro-token 2>/dev/null || rm -f /etc/jetson-pro-token
        echo "token used and removed"
    else
        echo "WARN: pro attach failed; /etc/jetson-pro-token kept for retry"
    fi
    pro status 2>/dev/null | grep -E '^(esm-|This machine)' || true
    retry 3 30 apt-get $OPTS update || { echo "FAILED: apt update after Pro attach"; exit 1; }
    retry 3 30 apt-get $OPTS upgrade || { echo "FAILED: apt upgrade after Pro attach"; exit 1; }
else
    echo "no /etc/jetson-pro-token -> staying on standard archive only"
fi

# ---- 3. hop leftovers (~20.04 versions pinning unrelated packages) ----
# Reported, never auto-purged: removing the wrong leftover can take a runtime
# with it. Inspect with `apt-cache policy <pkg>` before acting.
leftovers=$(dpkg-query -W -f='${Package} ${Version}\n' 2>/dev/null | awk '$2 ~ /~20\.04$/ {print $1}')
if [ -n "$leftovers" ]; then
    echo "leftover focal versions found:"
    for p in $leftovers; do echo "  $p $(dpkg-query -W -f='${Version}' "$p")"; done
else
    echo "no ~20.04 leftovers"
fi

# The one leftover that pins another package forever: focal's libgcc1 holds
# gcc-10-base at a ~20.04 version, so `apt upgrade` can never clear it.
# Purge it ONLY when the simulated removal plan touches libgcc1 and nothing
# else; anything wider is left for a human (removing the wrong leftover can
# take a runtime with it).
if dpkg-query -W -f='${Status}' libgcc1 2>/dev/null | grep -q "install ok installed" \
   && dpkg-query -W -f='${Version}' libgcc1 2>/dev/null | grep -q '~20\.04'; then
    plan=$(apt-get -s purge libgcc1 2>/dev/null | grep -E '^(Remv|Purg) ')
    n=$(printf '%s\n' "$plan" | grep -cE '^(Remv|Purg) ')
    if [ "$n" -eq 1 ] && printf '%s\n' "$plan" | grep -q 'libgcc1'; then
        echo "libgcc1 leftover pins gcc-10-base; purging it (plan: $plan)"
        apt-get $OPTS purge libgcc1
        apt-get $OPTS install gcc-10-base || echo "WARN: gcc-10-base install failed"
        apt-get $OPTS autoremove
    else
        echo "libgcc1 leftover present but its removal plan touches $n packages; not auto-purging"
        printf '%s\n' "$plan"
    fi
fi

# ---- 4. health ----
apt-get $OPTS autoremove || { echo "FAILED: autoremove"; exit 1; }
dpkg --audit || { echo "FAILED: dpkg --audit reports broken packages"; exit 1; }
upgradable=$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l)
echo "upgradable=$upgradable"
service_state=$(systemctl is-active unattended-upgrades 2>/dev/null)
echo "service: $(systemctl is-enabled unattended-upgrades)/$service_state"
[ "$service_state" = "active" ] || { echo "FAILED: unattended-upgrades is not active"; exit 1; }
echo "ESM_DONE"
