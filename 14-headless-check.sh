#!/bin/bash
# Assert the board boots and runs with nothing attached: no monitor, no USB
# device, no disk swap, no display manager. Fails loudly if the boot path has
# grown a dependency on removable hardware.
# Exit 0 = headless-safe, 1 = something still depends on an attached device.
fail=0
ok()  { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fail=1; }

echo "==== headless check $(date -Is) ===="
. /etc/os-release; echo "os=$PRETTY_NAME kernel=$(uname -r)"

# --- 1. no graphical boot ---
t=$(systemctl get-default 2>/dev/null)
[ "$t" = "multi-user.target" ] && ok "default target=$t" || bad "default target=$t (expected multi-user.target)"

if systemctl is-enabled gdm3 lightdm sddm 2>/dev/null | grep -qx "enabled"; then
    bad "a display manager unit is enabled"
else
    ok "no display manager enabled"
fi
if systemctl is-active display-manager >/dev/null 2>&1; then
    bad "display-manager is active"
else
    ok "display-manager inactive"
fi
if [ -e /etc/systemd/system/display-manager.service ]; then
    bad "display-manager.service alias still present"
else
    ok "no display-manager alias"
fi

# --- 2. no removable-device dependency in fstab ---
extra=$(awk '!/^[[:space:]]*#/ && NF && $2!="/" {n++} END{print n+0}' /etc/fstab)
[ "$extra" -eq 0 ] && ok "fstab mounts only /" || bad "fstab has $extra non-root mount(s)"
if grep -vE '^[[:space:]]*#' /etc/fstab | grep -qE '^[[:space:]]*(UUID|PARTUUID|LABEL)='; then
    bad "fstab references a UUID/PARTUUID/LABEL device"
else
    ok "fstab has no UUID/LABEL entries"
fi

# --- 3. swap must not be a disk/USB partition ---
if awk 'NR>1 && $1 !~ /^\/dev\/zram/ {print $1}' /proc/swaps | grep -q .; then
    bad "non-zram swap present: $(awk 'NR>1 && $1 !~ /^\/dev\/zram/ {print $1}' /proc/swaps | tr '\n' ' ')"
else
    ok "swap is zram only"
fi

# --- 4. no mount units for external media ---
if systemctl list-units --type=mount --all --no-legend 2>/dev/null \
        | awk '{print $1}' | grep -qE '^(media|mnt)-'; then
    bad "mount unit for external media exists"
else
    ok "no external media mount units"
fi

# --- 5. no unit hard-requires a device ---
hits=$(grep -rlE '^[[:space:]]*(Requires|BindsTo)=.*(dev-disk|usb)' \
        /etc/systemd/system/*.service /etc/systemd/system/*.target 2>/dev/null | head -3)
[ -z "$hits" ] && ok "no unit Requires a device" || bad "unit requires a device: $hits"

# --- 6. clean boot state ---
n=$(systemctl list-units --state=failed --no-legend 2>/dev/null | wc -l)
[ "$n" -eq 0 ] && ok "no failed units" || bad "$n failed unit(s)"
state=$(systemctl is-system-running 2>/dev/null)
[ "$state" = "running" ] && ok "system state running" || bad "system state '$state' (expected running)"

# --- 7. desktop stack actually gone ---
for p in ubuntu-desktop gdm3 lightdm xorg snapd; do
    if dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed"; then
        bad "$p still installed"
    else
        ok "$p absent"
    fi
done

# --- 8. the essentials still run without input devices ---
for u in ssh docker llama-cpp jetfan; do
    s=$(systemctl is-active "$u" 2>/dev/null)
    [ "$s" = "active" ] && ok "$u active" || bad "$u is $s"
done

echo "HEADLESS_CHECK fail=$fail"
exit "$fail"
