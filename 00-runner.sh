#!/bin/bash
# ============================================================================
# jetson-migrate: Jetson Nano (t210) Ubuntu 18.04 -> 22.04, unattended.
# ============================================================================
# Why a runner and not a script:
#   * 18.04 -> 22.04 is a double hop; each hop needs a reboot before the next
#     one is legal, and the pre-upgrade dist-upgrade itself sets
#     /var/run/reboot-required, which blocks do-release-upgrade.
#   * gcc 8.5 and llama.cpp are multi-hour builds.
#   * An SSH drop during a dist-upgrade must not leave a half-configured box.
# So the work is split into idempotent, version-gated phases, run from a
# systemd oneshot (Type=oneshot, TimeoutStartSec=infinity). After every reboot
# the unit starts again and resumes from /var/lib/jetson-migrate.
#
# Layout on the target:
#   /opt/jetson-migrate/run.sh          this file
#   /opt/jetson-migrate/scripts/*.sh    the phase scripts
#   /var/lib/jetson-migrate/            state: <phase>.done, FAILED, COMPLETE
#   /var/log/jetson-migrate.log         master log
#
# Recovery: on failure the runner writes FAILED, disables itself and stops.
# Fix the cause, remove FAILED, `systemctl start jetson-migrate`. Completed
# phases are skipped, so it never redoes finished work.
# ============================================================================

set -u
# Every apt/dpkg phase must be non-interactive; the runner has no tty.
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none
ST=/var/lib/jetson-migrate
S=/opt/jetson-migrate/scripts
LOG=/var/log/jetson-migrate.log

# ---- dry run ---------------------------------------------------------------
# `run.sh --dry-run` or `MIGRATE_DRY_RUN=1 run.sh` reports which phases are
# done and which would run, validates that every script is present, and exits
# without touching state, logs or the system.
DRY_RUN=${MIGRATE_DRY_RUN:-0}
for _arg in "$@"; do
    case "$_arg" in
        --dry-run) DRY_RUN=1 ;;
        *) echo "unknown argument: $_arg (usage: run.sh [--dry-run])" >&2; exit 2 ;;
    esac
done
if [ "$DRY_RUN" = "1" ]; then
    . /etc/os-release 2>/dev/null || true
    echo "DRY RUN — no changes will be made"
    echo "os=${PRETTY_NAME:-unknown} kernel=$(uname -r) arch=$(uname -m)"
    [ -d "$S" ] || echo "WARN: $S missing (deploy the kit first)"
    missing=0
    for _f in 01-strip-desktop.sh 02-prep20.sh 03-upgrade20.sh 04-strip-desktop.sh \
              05-prep22.sh 06-upgrade22.sh 07-finish-jammy.sh 10-fan-setup.sh \
              gcc85-build.sh 08-llamacpp-build.sh 09-redownload-serve.sh \
              11-docker-prep.sh 12-esm-setup.sh 13-vulkan-setup.sh \
              14-headless-check.sh jetfan.sh jetfan.service llama-cpp.service \
              lib-pin-held.sh lib-retry.sh lib-apt-sources.sh lib-hop.sh; do
        [ -f "$S/$_f" ] || { echo "MISSING script: $_f"; missing=1; }
    done
    echo "Phases in execution order:"
    for _ph in preflight strip hop20prep hop20 strip2 hop22prep hop22 finish fan \
               gcc85 llama serve docker docker_ok esm vulkan headless; do
        if [ -f "$ST/$_ph.done" ]; then
            echo "  [done]      $_ph"
        else
            echo "  [would run] $_ph"
        fi
    done
    [ -f "$ST/FAILED" ] && echo "FAILED marker present: $(cat "$ST/FAILED")"
    [ -f "$ST/COMPLETE" ] && echo "COMPLETE marker present"
    [ "$missing" -eq 0 ] || exit 1
    exit 0
fi

mkdir -p "$ST"
exec >>"$LOG" 2>&1
. "$S/lib-retry.sh"

echo
echo "==== $(date -Is) runner start ===="
. /etc/os-release
echo "os=$PRETTY_NAME kernel=$(uname -r) arch=$(uname -m)"

# ---- state helpers ---------------------------------------------------------
done_()     { [ -f "$ST/$1.done" ]; }
mark()      { touch "$ST/$1.done"; }
fail()      { local p=$1 m=$2
              echo "FAILED at phase '$p': $m"
              echo "$p: $m" >"$ST/FAILED"
              # do not leave a build unit running against a stopped runner
              systemctl stop gcc85-build.service llamacpp-build.service \
                  2>/dev/null || true
              systemctl disable jetson-migrate.service
              exit 1; }
reboot_to() { echo "reboot required after '$1'"; systemctl reboot; exit 0; }
phase()     { echo; echo "######## $1 ($(date -Is)) ########"; }
skip()      { echo "-- skipping $1: $2"; }

[ -f "$ST/FAILED" ] && { echo "FAILED marker present ($(cat "$ST/FAILED")); refusing to continue"; exit 1; }
[ -d "$S" ] || { echo "FATAL: $S missing; deploy the scripts first"; exit 1; }

# ---- network readiness -----------------------------------------------------
# Right after a reboot this unit starts within ~4s, before DNS answers. apt
# survives on cached lists; do-release-upgrade's HTTPS fetch does not. Probe a
# real HTTPS fetch, not ping/DNS, before every network-dependent phase.
wait_net() {
    local i
    for i in $(seq 1 60); do
        if python3 -c 'import urllib.request as u; u.urlopen("https://changelogs.ubuntu.com/meta-release-lts", timeout=10).read(1)' >/dev/null 2>&1; then
            echo "network ready after ~$((i * 5))s"
            return 0
        fi
        sleep 5
    done
    echo "network NOT ready after 300s"
    return 1
}

# ---- wait for a transient build unit, up to $2 minutes ----------------------
wait_unit() {
    local unit=$1 minutes=$2 i
    sleep 5                      # let systemd-run create the unit
    for i in $(seq 1 "$minutes"); do
        systemctl is-active --quiet "$unit" || break
        sleep 60
    done
}

# ============================================================================
# PHASE: preflight - refuse to touch anything that is not a real JetPack box
# ============================================================================
if ! done_ preflight; then
    phase preflight
    [ "$(uname -m)" = "aarch64" ] || fail preflight "not aarch64"
    dpkg-query -W -f='${Status}' nvidia-l4t-core 2>/dev/null | grep -q "install ok installed" \
        || fail preflight "nvidia-l4t-core missing: not a JetPack image?"
    [ -x /usr/local/cuda/bin/nvcc ] || fail preflight "no /usr/local/cuda/bin/nvcc"
    free_gb=$(df --output=avail -BG / | tail -1 | tr -dc '0-9')
    echo "free=${free_gb}G ram=$(free -m | awk '/Mem:/{print $2}')M cores=$(nproc)"
    [ "${free_gb:-0}" -ge 15 ] || fail preflight "need >=15G free, have ${free_gb}G"
    for s in ports.ubuntu.com security.ubuntu.com changelogs.ubuntu.com; do
        getent hosts "$s" >/dev/null || fail preflight "no DNS for $s"
    done
    echo "nvcc: $(/usr/local/cuda/bin/nvcc --version | tail -1)"
    echo "cmdline bytes: $(wc -c </proc/cmdline) (U-Boot truncates ~714)"
    mark preflight
fi

# ============================================================================
# PHASE: strip - headless target, remove the desktop stack
# ============================================================================
if ! done_ strip; then
    if [ "${VERSION_ID}" != "18.04" ]; then
        skip strip "not 18.04 (strip2 handles focal)"
        mark strip
    else
        phase strip
        bash "$S/01-strip-desktop.sh" || fail strip "01-strip-desktop.sh rc=$?"
        mark strip
    fi
fi

# ============================================================================
# PHASE: hop20prep - everything for the focal hop except the hop itself
# ============================================================================
if ! done_ hop20prep; then
    [ "${VERSION_ID}" = "18.04" ] || fail hop20prep "expected 18.04, found ${VERSION_ID}"
    phase hop20prep
    wait_net || fail hop20prep "no network after 300s"
    bash "$S/02-prep20.sh" || fail hop20prep "02-prep20.sh rc=$?"
    grep -q PREP20_DONE /var/log/jetson-20-upgrade.log 2>/dev/null \
        || fail hop20prep "prep did not reach PREP20_DONE"
    mark hop20prep
    if [ -f /var/run/reboot-required ]; then
        echo "reboot-required pkgs: $(sort -u /var/run/reboot-required.pkgs 2>/dev/null | tr '\n' ' ')"
        reboot_to hop20prep
    fi
fi

# ============================================================================
# PHASE: hop20 - 18.04 -> 20.04
# ============================================================================
if ! done_ hop20; then
    [ "${VERSION_ID}" = "18.04" ] || fail hop20 "expected 18.04, found ${VERSION_ID} (prep incomplete?)"
    [ -f /var/run/reboot-required ] && fail hop20 "reboot still pending; reboot and the runner resumes"
    phase hop20
    wait_net || fail hop20 "no network after 300s"
    bash "$S/03-upgrade20.sh"
    rc=$?
    . /etc/os-release
    echo "after hop20: rc=$rc os=$PRETTY_NAME"
    [ "$rc" -eq 0 ] || fail hop20 "do-release-upgrade rc=$rc: $(grep -aE 'Failed to connect|ERROR|No such' /var/log/jetson-20-upgrade.log | tail -1)"
    [ "${VERSION_ID}" = "20.04" ] || fail hop20 "still ${VERSION_ID} after focal hop"
    mark hop20
    reboot_to hop20
fi

# ============================================================================
# PHASE: strip2 - redo the strip on focal, before the jammy hop
# The bionic strip cannot use the focal meta names; see TUTORIAL.md.
# ============================================================================
if ! done_ strip2; then
    if [ "${VERSION_ID}" = "20.04" ]; then
        phase strip2
        bash "$S/04-strip-desktop.sh" || fail strip2 "04-strip-desktop.sh rc=$?"
        echo "ubuntu-desktop after strip2: $(dpkg-query -W -f='${Status}' ubuntu-desktop 2>/dev/null | cut -d' ' -f3)"
        mark strip2
        [ -f /var/run/reboot-required ] && reboot_to strip2
    else
        skip strip2 "not 20.04"
        mark strip2
    fi
fi

# ============================================================================
# PHASE: hop22prep - bring focal fully current before the jammy hop
# do-release-upgrade refuses with "Please install all available updates for
# your release before upgrading" while anything is upgradable.
# ============================================================================
if ! done_ hop22prep; then
    [ "${VERSION_ID}" = "20.04" ] || fail hop22prep "expected 20.04, found ${VERSION_ID}"
    phase hop22prep
    wait_net || fail hop22prep "no network after 300s"
    bash "$S/05-prep22.sh" || fail hop22prep "05-prep22.sh rc=$?"
    grep -q PREP22_DONE /var/log/jetson-22-upgrade.log 2>/dev/null \
        || fail hop22prep "prep did not reach PREP22_DONE"
    mark hop22prep
    if [ -f /var/run/reboot-required ]; then
        echo "reboot-required pkgs: $(sort -u /var/run/reboot-required.pkgs 2>/dev/null | tr '\n' ' ')"
        reboot_to hop22prep
    fi
fi

# ============================================================================
# PHASE: hop22 - 20.04 -> 22.04
# ============================================================================
if ! done_ hop22; then
    [ "${VERSION_ID}" = "20.04" ] || fail hop22 "expected 20.04, found ${VERSION_ID} (focal hop incomplete?)"
    # one bounded reboot only: never loop
    if [ -f /var/run/reboot-required ] && ! done_ hop22rebooted; then
        mark hop22rebooted
        reboot_to hop22
    fi
    phase hop22
    wait_net || fail hop22 "no network after 300s"
    bash "$S/06-upgrade22.sh"
    . /etc/os-release
    echo "after hop22: os=$PRETTY_NAME"
    [ "${VERSION_ID}" = "22.04" ] || fail hop22 "still ${VERSION_ID} after jammy hop (see /var/log/jetson-22-upgrade.log)"
    mark hop22
    reboot_to hop22
fi

# ============================================================================
# PHASE: finish - purge what the upgrader left behind on jammy
# ============================================================================
if ! done_ finish; then
    [ "${VERSION_ID}" = "22.04" ] || fail finish "expected 22.04, found ${VERSION_ID}"
    phase finish
    bash "$S/07-finish-jammy.sh" || fail finish "07-finish-jammy.sh rc=$?"
    grep -q JAMMY_DONE /var/log/jetson-jammy-finish.log 2>/dev/null || echo "WARN: no JAMMY_DONE marker"
    mark finish
fi

# ============================================================================
# PHASE: fan - PWM control with hysteresis
# ============================================================================
if ! done_ fan; then
    phase fan
    bash "$S/10-fan-setup.sh" || fail fan "10-fan-setup.sh rc=$?"
    mark fan
fi

# ============================================================================
# PHASE: gcc85 - a compiler nvcc 10.2 accepts
# ============================================================================
if ! done_ gcc85; then
    phase gcc85
    # A vanilla GCC install provides bin/gcc; Debian-style builds provide
    # bin/gcc-8 (--program-suffix=-8). Accept either name.
    find_gcc85() {
        local c
        for c in /usr/local/gcc-8.5/bin/gcc-8 /usr/local/gcc-8.5/bin/gcc; do
            [ -x "$c" ] && { printf '%s' "$c"; return 0; }
        done
        return 1
    }
    if find_gcc85 >/dev/null; then
        echo "already built: $(find_gcc85)"
    else
        systemctl reset-failed gcc85-build.service 2>/dev/null || true
        out=$(systemd-run --unit=gcc85-build --collect --property=Type=oneshot \
            --property=TimeoutStartSec=infinity bash "$S/gcc85-build.sh" 2>&1) \
            || fail gcc85 "could not start gcc85-build unit: $out"
        wait_unit gcc85-build 720          # up to 12 h; resumable
        find_gcc85 >/dev/null \
            || fail gcc85 "no usable gcc under /usr/local/gcc-8.5/bin (see /var/log/gcc85-build.log)"
    fi
    "$(find_gcc85)" --version | head -1
    mark gcc85
fi

# ============================================================================
# PHASE: llama - llama.cpp with CUDA 10.2 (b5050)
# ============================================================================
if ! done_ llama; then
    phase llama
    if [ -x /opt/build/llama5050gpu.cpp/build/bin/llama-cli ]; then
        echo "already built"
    else
        systemctl reset-failed llamacpp-build.service 2>/dev/null || true
        out=$(systemd-run --unit=llamacpp-build --collect --property=Type=oneshot \
            --property=TimeoutStartSec=infinity bash "$S/08-llamacpp-build.sh" 2>&1) \
            || fail llama "could not start llamacpp-build unit: $out"
        wait_unit llamacpp-build 300
        [ -x /opt/build/llama5050gpu.cpp/build/bin/llama-cli ] \
            || fail llama "llama-cli missing (see /var/log/llamacpp-build.log)"
    fi
    mark llama
fi

# ============================================================================
# PHASE: serve - model download + llama-server health + completion test
# ============================================================================
if ! done_ serve; then
    phase serve
    mkdir -p /opt/models
    install -m 0644 "$S/llama-cpp.service" /etc/systemd/system/llama-cpp.service
    systemctl daemon-reload
    bash "$S/09-redownload-serve.sh" || fail serve "09-redownload-serve.sh rc=$?"
    grep -q VERIFY2_DONE /var/log/llama-verify2.log 2>/dev/null \
        || fail serve "server never became healthy (see /var/log/llama-verify2.log)"
    mark serve
fi

# ============================================================================
# PHASE: docker - cgroup v1 + iptables-legacy, then reboot into it
# ============================================================================
if ! done_ docker; then
    phase docker
    wait_net || fail docker "no network after 300s"
    retry 3 30 apt-get -y -o Dpkg::Options::=--force-confold \
        -o Dpkg::Options::=--force-confdef install docker.io \
        || fail docker "docker.io install failed"
    bash "$S/11-docker-prep.sh" || fail docker "11-docker-prep.sh rc=$?"
    # 11-docker-prep.sh de-duplicates the cmdline and refuses to write if the
    # result would approach the ~714-byte U-Boot truncation point; re-check here.
    grep -q 'systemd.unified_cgroup_hierarchy=0' /boot/extlinux/extlinux.conf \
        || fail docker "cgroup v1 flag missing from extlinux.conf"
    mark docker
    reboot_to docker
fi

# ============================================================================
# PHASE: docker_ok - prove the container runtime actually works
# ============================================================================
if ! done_ docker_ok; then
    phase docker_ok
    # docker takes a while to come up after the reboot: poll instead of
    # sampling once a few seconds after boot
    for i in $(seq 1 60); do
        systemctl is-active --quiet docker && break
        sleep 5
    done
    systemctl is-active --quiet docker \
        || fail docker_ok "docker not active 300s after reboot"
    grep -q 'systemd.unified_cgroup_hierarchy=0' /proc/cmdline \
        || fail docker_ok "cgroup v1 flag not in /proc/cmdline (U-Boot truncation?)"
    cmd_bytes=$(wc -c < /proc/cmdline)
    echo "cmdline bytes=$cmd_bytes (U-Boot truncates ~714)"
    [ "$cmd_bytes" -lt 714 ] || fail docker_ok "kernel cmdline is ${cmd_bytes}B: likely truncated"
    for i in $(seq 1 60); do
        docker info >/dev/null 2>&1 && break
        sleep 5
    done
    docker info >/dev/null 2>&1 \
        || fail docker_ok "docker info failed: $(docker info 2>&1 | tail -1)"
    docker run --rm hello-world >/dev/null 2>&1 \
        || fail docker_ok "hello-world failed"
    mark docker_ok
fi

# ============================================================================
# PHASE: esm - unattended security updates + Ubuntu Pro/ESM
# ============================================================================
if ! done_ esm; then
    phase esm
    wait_net || fail esm "no network after 300s"
    bash "$S/12-esm-setup.sh" || fail esm "12-esm-setup.sh rc=$?"
    grep -q ESM_DONE /var/log/jetson-esm.log 2>/dev/null || fail esm "12-esm-setup.sh did not finish"
    mark esm
fi

# ============================================================================
# PHASE: vulkan - install and verify Vulkan compute support
# ============================================================================
if ! done_ vulkan; then
    phase vulkan
    wait_net || fail vulkan "no network after 300s"
    bash "$S/13-vulkan-setup.sh" || fail vulkan "13-vulkan-setup.sh rc=$?"
    mark vulkan
fi

# ============================================================================
# PHASE: headless - the box must boot with nothing attached
# ============================================================================
if ! done_ headless; then
    phase headless
    bash "$S/14-headless-check.sh" \
        || fail headless "boot path still depends on attached hardware (see output above)"
    mark headless
fi

# ============================================================================
# DONE
# ============================================================================
echo
echo "==== ALL PHASES COMPLETE $(date -Is) ===="
. /etc/os-release
echo "final: $PRETTY_NAME kernel=$(uname -r)"
for u in llama-cpp jetfan docker; do printf "%-10s %s\n" "$u" "$(systemctl is-active "$u" 2>/dev/null)"; done
touch "$ST/COMPLETE"
systemctl disable jetson-migrate.service
exit 0
