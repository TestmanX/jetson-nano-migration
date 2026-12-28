#!/bin/bash
# Jetson Nano fan controller: install the v3.2 hysteresis controller and unit.
# Single source of truth: jetfan.sh and jetfan.service in this kit.
# (The previous inline copy drifted from jetfan.sh: it sampled every thermal
# zone including PMIC-Die and its hysteresis arithmetic added the PWM duty to
# the temperature, so hysteresis never took effect.)
set -u
DIR=$(cd "$(dirname "$0")" && pwd)

echo "==== $(date -Is) fan setup ===="
[ -d /sys/devices/pwm-fan ] \
    || { echo "FAILED: /sys/devices/pwm-fan missing (not a Jetson Nano with a fan?)"; exit 1; }
install -m 0755 "$DIR/jetfan.sh" /usr/local/sbin/jetfan.sh \
    || { echo "failed to install /usr/local/sbin/jetfan.sh"; exit 1; }
install -m 0644 "$DIR/jetfan.service" /etc/systemd/system/jetfan.service \
    || { echo "failed to install jetfan.service"; exit 1; }

systemctl daemon-reload
systemctl enable --now jetfan.service \
    || { echo "FAILED: could not enable jetfan.service"; exit 1; }
sleep 8
state=$(systemctl is-active jetfan.service 2>/dev/null)
echo "service: $state"
[ "$state" = "active" ] || { echo "FAILED: jetfan.service is not active"; exit 1; }
echo "target_pwm now: $(cat /sys/devices/pwm-fan/target_pwm 2>/dev/null)  (temps below 47C -> idle 0 is correct)"
echo "FAN_DONE"
