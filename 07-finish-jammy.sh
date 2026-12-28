#!/bin/bash
# Finish the jammy hop: purge the leftover desktop package that broke it,
# then run the remaining migration to completion.
exec >>/var/log/jetson-jammy-finish.log 2>&1
export DEBIAN_FRONTEND=noninteractive
OPTS='-y -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef'

echo "==== $(date -Is) finish jammy ===="
echo "--- purge remaining desktop packages"
apt-get $OPTS remove --purge --auto-remove gnome-control-center gnome-control-center-data \
    gnome-settings-daemon\* gnome-session\* gnome-shell\* gnome-terminal\* \
    gnome-user-docs\* gnome-online-accounts\* gnome-menus\* 2>&1 | tail -4
dpkg --force-confold --force-confdef --configure -a

echo "--- fix deps"
apt-get $OPTS -f install
echo "--- remaining migration"
apt-get $OPTS dist-upgrade
echo "--- autoremove"
apt-get -y autoremove
dpkg --force-confold --force-confdef --configure -a

# The upgrader reinstalls snapd on jammy (pulled in by the snap-transitional
# packages). A headless board does not want it; purge AFTER the dist-upgrades
# so nothing drags it back in.
echo "--- purge the snap stack"
apt-get $OPTS remove --purge --auto-remove firefox lightdm lightdm-gtk-greeter snapd 2>&1 | tail -3
rm -f /etc/systemd/system/display-manager.service   # alias must not survive a headless hop
echo "snapd: $(dpkg-query -W -f='${Status}' snapd 2>/dev/null | cut -d' ' -f3 || echo absent)"

echo "==== state ===="
. /etc/os-release; echo "os=$PRETTY_NAME"
echo "audit:"; dpkg --audit
echo "iU=$(dpkg -l | awk '$1=="iU"' | wc -l) upgradable=$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l)"
echo "glibc=$(ldd --version | head -1 | grep -oE "[0-9]+\.[0-9]+$")"
echo "python=$(python3 --version 2>&1)"
echo "=== compilers still present (CUDA needs gcc <= 8) ==="
for c in gcc gcc-7 gcc-8 gcc-9 gcc-10 gcc-11 gcc-12; do
    printf "%-8s " "$c"; command -v "$c" >/dev/null 2>&1 && echo "$(dpkg -l $c 2>/dev/null | awk 'NR==6{print $3}')" || echo "-"
done
echo "==== JAMMY_DONE ===="