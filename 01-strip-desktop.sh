#!/bin/bash
# Strip the desktop stack ahead of the 20.04/22.04 hop.
# Headless target: multi-user only, no xorg/gdm/unity, and nothing that starts
# a display manager on boot.
export DEBIAN_FRONTEND=noninteractive
OPTS='-y -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef'

systemctl set-default multi-user.target
systemctl disable gdm3 2>/dev/null
rm -f /etc/systemd/system/display-manager.service

# bionic has no ubuntu-desktop-minimal. Passing a nonexistent package makes
# apt abort the WHOLE transaction with rc=100 and remove nothing, so filter
# the list down to what is actually installed.

# ---- repair a broken dependency state left by the bionic->focal hop ----
# On this image chromium-browser is a snap transitional stub. After the hop,
# focal's chromium-browser-l10n requires >= 1:85.0.4183.83-0ubuntu0.20.04.3
# while the bionic stub (112.0.5615.49-0ubuntu0.18.04.1) is installed, so the
# pair is left unpacked-but-unconfigured and EVERY apt transaction then dies
# with "Unmet dependencies". Purging both together is the clean way out.
if dpkg -l 2>/dev/null | awk '$1 ~ /^(iF|iU|iH)$/ {found=1} END{exit !found}'; then
    echo "### repairing unpacked/broken packages"
    dpkg -l 2>/dev/null | awk '$1 ~ /^(iF|iU|iH)$/ {print "  " $2, $3}'
    apt-get $OPTS purge chromium-browser chromium-browser-l10n 2>&1 | tail -3
    apt-get $OPTS -f install 2>&1 | tail -3
    dpkg --force-confold --force-confdef --configure -a 2>&1 | tail -4
    echo "### audit after repair"
    dpkg --audit
fi

CANDIDATES="ubuntu-desktop ubuntu-desktop-minimal ubuntu-gnome-desktop gnome-shell gdm3 lightdm xorg snapd"
present=""
for p in $CANDIDATES; do
    if dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed"; then
        present="$present $p"
    fi
done

echo "### purge desktop metas:$present"
if [ -n "$present" ]; then
    apt-get $OPTS remove --purge --auto-remove $present
    rc=$?
else
    rc=0
fi
echo "### rc=$rc"

echo "### configure remaining"
dpkg --force-confold --force-confdef --configure -a
echo "### autoremove leftovers"
apt-get $OPTS autoremove

echo "### audit"
dpkg --audit
echo "### counts"
echo "upgradable=$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l) iU=$(dpkg -l 2>/dev/null | awk '$1=="iU"' | wc -l)"
echo "### key packages still present"
for p in libopencv-dev libopencv vpi1-samples nvidia-l4t-core; do
    printf "%-20s " "$p"; dpkg -l "$p" 2>/dev/null | awk 'NR==6{print $1, $2, $3}'
done
echo "### desktop packages"
for p in ubuntu-desktop ubuntu-gnome-desktop gdm3 xorg snapd; do
    printf "%-22s %s\n" "$p" "$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null | cut -d' ' -f3 || echo absent)"
done
echo "### target: $(systemctl get-default)"
echo "### disk"
df -h / | tail -1
echo "### STRIP_DONE"
exit "$rc"
