#!/bin/bash
# Jetson Nano fan controller v3.2 — reference copy.
# The live installer is 10-fan-setup.sh, which installs this file verbatim as
# /usr/local/sbin/jetfan.sh (single source of truth for the fan logic).
#
# Why it looks like this:
#   * the Nano fan is NOT a generic pwm0; the node is /sys/devices/pwm-fan
#   * sample named zones only. PMIC-Die is excluded: it reads a constant ~50 C
#     and would hold the fan at a fixed duty cycle instead of following the SoC
#   * thresholds 47/52/57/63 C, 1 C hysteresis so it cannot flap at a boundary
#   * kickstart at 255 for 2 s when going from idle, otherwise a stalled fan
#     may not spin up at low duty
SYS=/sys/devices/pwm-fan
LOG=/var/log/jetfan.log
ZONES="CPU-therm GPU-therm thermal-fan-est"

echo 0 > "$SYS/temp_control" 2>/dev/null   # take control away from firmware
LEVEL=0
FIRST=1
echo "==== $(date -Is) controller v3.2 (named zones) ====" >> "$LOG"

# max temperature (C) across the named zones; 60 if none are readable
sample() {
    local best=-1 zone type raw
    for zone in $ZONES; do
        for d in /sys/devices/virtual/thermal/thermal_zone*; do
            type=$(cat "$d/type" 2>/dev/null) || continue
            [ "$type" = "$zone" ] || continue
            raw=$(cat "$d/temp" 2>/dev/null) || continue
            [ "$raw" -gt "$best" ] && best=$raw
        done
    done
    [ "$best" -lt 0 ] && best=60000
    echo $((best / 1000))
}

while true; do
    t=$(sample)
    case "$t" in ''|*[!0-9]*) t=60 ;; esac

    want=0
    if   [ "$t" -ge 63 ]; then want=255
    elif [ "$t" -ge 57 ]; then want=210
    elif [ "$t" -ge 52 ]; then want=150
    elif [ "$t" -ge 47 ]; then want=80
    fi

    # down-shift only once the temperature clears the level's entry point by 1 C
    case "$LEVEL" in
        255) lo=62 ;;
        210) lo=56 ;;
        150) lo=51 ;;
         80) lo=46 ;;
          *) lo=44 ;;
    esac
    if [ "$want" -lt "$LEVEL" ] && [ "$t" -ge "$lo" ]; then want=$LEVEL; fi

    if [ "$FIRST" -eq 1 ] || [ "$want" != "$LEVEL" ]; then
        if [ "$want" -gt 0 ] && [ "$LEVEL" -eq 0 ]; then
            echo 255 > "$SYS/target_pwm"
            sleep 2
        fi
        echo "$want" > "$SYS/target_pwm"
        LEVEL=$want
        echo "$(date -Is) t=${t}C pwm=$LEVEL" >> "$LOG"
        FIRST=0
    fi
    sleep 5
done
