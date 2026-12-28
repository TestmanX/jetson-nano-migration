# Ubuntu 22.04 on a Jetson Nano (t210), unattended and reproducible

A field-tested guide to taking a stock `jetson-nano-jp461-sd-card-image`
(Ubuntu 18.04) to **Ubuntu 22.04.5 headless**, with the GPU stack intact,
llama.cpp serving a model on the Tegra GPU, a working fan controller, Docker,
and automatic security updates.

Everything here was executed on real hardware. The failure catalogue in
[§6](#6-failure-catalogue) is not hypothetical — each entry is a bug that
stopped the run at least once, and each fix is encoded in the scripts.

**What you end up with**

| Component | State |
|---|---|
| OS | Ubuntu 22.04.5 LTS, `multi-user.target`, no desktop |
| GPU | CUDA 10.2 / cuDNN / TensorRT from L4T, kernel `4.9.253-tegra` (jp461 / L4T R32.6.1 base), Vulkan 1.2 |
| LLM | llama.cpp b5050, `llama-server` on `127.0.0.1:8080`, Gemma3 1B Q4_K_M (~6 tok/s) |
| Fan | PWM with 47/52/57/63 °C thresholds and hysteresis |
| Docker | enabled, cgroup v1, `iptables-legacy` |
| Security | `unattended-upgrades` + Ubuntu Pro ESM (`esm-apps`, `esm-infra`) |
| Uptime | boots with **no monitor and no USB device** attached |

---

## 1. Read this before you start

**t210 is end-of-life.** JetPack 4.6.1 is the last release for the Nano, and
L4T R32.7.x is the last kernel line for the chip (`4.9.337-tegra`). The
`jp461` image this kit starts from ships `4.9.253-tegra` (L4T R32.6.1) and the
verified run ended on that kernel. Ubuntu 22.04 is the last
documented stable stop for this hardware — desktop 22.04 breaks on the 4.9
kernel (xorg 21.1 incompatibility), which is why this guide is **headless only**.

**One-time display requirement.** The `jp461` SD image runs OEM setup on first
boot, so you need a monitor and keyboard **once** to create the user. After
that the board is fully headless; nothing in this guide requires a display.

**Time and risk.** 7–12 hours, five automatic reboots in the verified run
(six at most if `strip2` also triggers a reboot). The migration writes
several GB across two dist-upgrades. If the bootloader ends up broken, the only
recovery is a reflash — nothing in these scripts can repair U-Boot. Prefer a
good SD card, or move root to a USB SSD.

**Prerequisites**

- Jetson Nano 4GB (t210), 5 V/4 A supply via the DC jack, **J48 jumper fitted**
- SD card 32 GB+ (the run used 12 GB of 115 GB)
- Wired Ethernet (Wi-Fi works but a cable makes the dist-upgrades far safer)
- Ubuntu Pro token (optional, free for 5 machines — needed for `esm-apps`)

---

## 2. Why a runner instead of a script

A single `bash migrate.sh` cannot survive this job, for four reasons:

1. **Double hop.** 18.04 → 20.04 → 22.04. You cannot skip a release.
2. **The reboot rule.** Each hop needs a reboot before the next is legal.
   Worse, the *pre-upgrade* `dist-upgrade` itself sets
   `/var/run/reboot-required`, and `do-release-upgrade` refuses to run while
   that file exists. Prep and hop must be separate phases with a reboot between.
3. **Multi-hour builds.** gcc 8.5 and llama.cpp take 2–5 h each on four A57
   cores. An SSH drop must not kill them.
4. **No reboot loops.** A failed hop must stop and leave you a shell, not
   reboot forever.

So: idempotent, version-gated phases executed by a systemd oneshot
(`Type=oneshot`, `TimeoutStartSec=infinity`). After every reboot the unit runs
again and resumes from `/var/lib/jetson-migrate`.

```
/var/lib/jetson-migrate/
├── preflight.done  strip.done  hop20prep.done  hop20.done
├── strip2.done  hop22prep.done  hop22.done  finish.done  fan.done
├── gcc85.done  llama.done  serve.done  docker.done  docker_ok.done
├── esm.done  vulkan.done  headless.done
├── COMPLETE            ← present => service disables itself
└── FAILED              ← present => runner refuses to continue
```

### Phases

| Phase | Gate / work | Typical |
|---|---|---|
| `preflight` | aarch64, `nvidia-l4t-core`, `nvcc`, ≥15 G free, DNS | seconds |
| `strip` | 18.04 → remove the desktop stack | ~20 min |
| `hop20prep` | 18.04 → holds, disable third-party sources, `dist-upgrade`, `Prompt=lts` | ~10 min + **reboot** |
| `hop20` | 18.04 → 20.04 | 1–2 h + **reboot** |
| `strip2` | 20.04 → redo the strip (bionic meta names differ from focal's) | ~10–20 min |
| `hop22prep` | 20.04 → `dist-upgrade` until nothing is upgradable, `Prompt=lts` | 30–60 min + **reboot** if needed |
| `hop22` | 20.04 → 22.04 | 1.5–3 h + **reboot** |
| `finish` | 22.04 → purge upgrader remnants | ~20 min |
| `fan` | PWM controller — runs **before the builds**, so gcc/llama never run uncooled | seconds |
| `gcc85` | 22.04 → compiler for nvcc 10.2 | 30 min–5 h (30 min observed with `--disable-bootstrap`) |
| `llama` | 22.04 → llama.cpp + CUDA | 1.5–2 h |
| `serve` | model fetch + health + completion test | ~10 min |
| `docker` | install, cgroup v1, `iptables-legacy` | minutes + **reboot** |
| `docker_ok` | `hello-world` passes | seconds |
| `esm` | auto-updates + Pro attach | minutes |
| `vulkan` | install `vulkan-tools` + `libvulkan1`, verify Tegra GPU | seconds–minutes |
| `headless` | **must pass** no display/device dependency | seconds |

---

## 3. Deploy

```bash
git clone <your-fork-url> jetson-nano-migration
cd jetson-nano-migration
./00-deploy.sh <board-ip> <user>
```

The script rsyncs the kit to `/tmp/jet-mig`, installs it under
`/opt/jetson-migrate/`, enables `jetson-migrate.service` and starts it
detached. It prompts once for the remote `sudo` password.

Optional Ubuntu Pro (needed to close the Universe CVE backlog on 22.04):

```bash
ssh <user>@<board> 'sudo install -m 0600 /dev/stdin /etc/jetson-pro-token' <<< "<token>"
```

The token is read only by `esm` and shredded after a successful attach.

---

## 4. Watch it

```bash
ssh <user>@<board> 'tail -f /var/log/jetson-migrate.log'   # phase transitions
ssh <user>@<board> 'ls /var/lib/jetson-migrate/'           # markers
```

Per-phase logs:

| Log | Phase |
|---|---|
| `/var/log/jetson-20-upgrade.log` | focal prep **and** hop |
| `/var/log/jetson-22-upgrade.log` | jammy hop |
| `/var/log/jetson-jammy-finish.log` | desktop remnants |
| `/var/log/gcc85-build.log` | gcc 8.5 (resumable, retries on OOM) |
| `/var/log/llamacpp-build.log` | llama.cpp |
| `/var/log/llama-verify2.log` | model + server health |
| `/var/log/jetson-esm.log` | security updates / ESM |
| `/var/log/jetson-vulkan.log` | Vulkan install + verification |

Expect 2–5 minutes of **silence** per phase while apt is reading the database.
Silence is not a hang. A real hang looks like a marker that has not moved in
20+ minutes *and* no growth in the phase log.

---

## 5. Verify

```bash
# the automated guarantee, also run as the final phase
sudo bash /opt/jetson-migrate/scripts/14-headless-check.sh

# state
. /etc/os-release && echo $PRETTY_NAME        # Ubuntu 22.04.5 LTS
uname -r                                     # 4.9.253-tegra (jp461)
systemctl is-system-running                  # running

# GPU stack survived
/usr/local/cuda/bin/nvcc --version | tail -1
ls /usr/lib/aarch64-linux-gnu/libcudnn* 2>/dev/null | head -2

# LLM (loopback only; tunnel from the Mac:  ssh -L 8080:127.0.0.1:8080 <user>@<board-ip>)
curl -s localhost:8080/health
curl -s localhost:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Capital of France?"}],"max_tokens":16}'

# fan + docker + security
systemctl is-active jetfan docker
sudo docker run --rm hello-world
pro status --format=json | head -20
apt list --upgradable 2>/dev/null | tail -n +2 | wc -l   # expect 0
```

---

## 6. Failure catalogue

Every entry below stopped a real run. The fix is in the scripts; this table is
for when it happens to you anyway.

| Symptom | Cause | Fix |
|---|---|---|
| `You have not rebooted after updating a package which requires a reboot` | the pre-upgrade `dist-upgrade` sets `/var/run/reboot-required`; `do-release-upgrade` refuses while it exists | prep and hop are separate phases with a reboot between (`hop20prep`) |
| `Failed to connect to https://changelogs.ubuntu.com/meta-release-lts` | runner starts ~4 s after boot, before DNS answers; `apt` survives on cached lists, the HTTPS fetch does not | `wait_net()` probes a real HTTPS fetch for up to 5 min before every network phase |
| `E: Unable to locate package ubuntu-desktop-minimal` then `rc=100` | that meta does not exist on bionic; **apt aborts the entire transaction** if any named package is missing, so nothing is removed and the desktop rides into 22.04 | filter the list to installed packages only; re-run the strip on focal (`strip2`) |
| boot hangs after editing `extlinux.conf` | U-Boot silently truncates the kernel `APPEND` line near **714 bytes** | byte guard before the docker phase; keep `APPEND` lean, do not duplicate the cmdline |
| `docker info` fails after jammy | the 4.9 Tegra kernel lacks the cgroup v2 controllers `containerd` needs; nftables backend also breaks Docker's netfilter use | `systemd.unified_cgroup_hierarchy=0` in `APPEND` + `iptables-legacy`/`ip6tables-legacy` |
| `nvcc` rejects the system compiler | CUDA 10.2 supports gcc ≤ 8; jammy ships gcc 11/12 | build gcc 8.5.0 from source (`--disable-bootstrap`, `--disable-libsanitizer`, `-j` back-off on OOM) |
| llama.cpp CUDA build fails on `cuda_bf16.h` / `__builtin_assume` | CUDA 10.2 predates both | stub `cuda_bf16.h`→fp16 and comment out `__builtin_assume` (see `08-llamacpp-build.sh`) |
| `main: command not found` in llama.cpp | binaries were renamed: `main` → `llama-cli`, and the server is `llama-server` | use `build/bin/llama-cli` / `llama-server`; build flag is `-DGGML_CUDA=ON` |
| fan never spins, or spins constantly | the Nano's fan is not a generic `pwm0`; `PMIC-Die` reads a constant ~50 °C | write `/sys/devices/pwm-fan/target_pwm`; sample `CPU-therm`/`GPU-therm`/`thermal-fan-est` and exclude `PMIC-Die` |
| redeploy "succeeds" but the runner still says FAILED | `/tmp` is tmpfs; a reboot wipes the deploy helper and state staged there | keep the kit in `/opt/jetson-migrate`, state in `/var/lib`, logs in `/var/log` |
| `curl: command not found` mid-run | the desktop purge removes it | `09-redownload-serve.sh` installs curl defensively |
| `pro attach` fails | token pasted into a script, or network hiccup | token lives in `/etc/jetson-pro-token` (0600), removed only after success |
| `Please install all available updates` even though `dist-upgrade` reports "0 upgraded, 0 to remove" | the only candidate left is a **held** package (`libopencv-dev` 4.1.1 vs focal 4.2.0); `python-apt`'s `is_upgradable()` ignores hold, so the upgrader blocks forever | pin the installed version (`Pin: version <installed>`, priority 1001) — done generically for every held package by `lib-pin-held.sh`, sourced from both `02-prep20.sh` and `05-prep22.sh` |
| `Please install all available updates for your release before upgrading` | focal had 458 pending updates; `do-release-upgrade` refuses while anything is upgradable (and also while `reboot-required` exists) | separate `hop22prep` phase: `dist-upgrade`, then reboot if needed (`05-prep22.sh`) |
| `E: Unmet dependencies` on **every** apt command after the hop | bionic ships `chromium-browser` as a snap transitional stub; focal's `chromium-browser-l10n` then requires `>= 1:85.0.4183.83-0ubuntu0.20.04.3` while the bionic stub is installed, leaving the pair unpacked-but-unconfigured (`iU`) and poisoning every later transaction | purge `chromium-browser` **and** `chromium-browser-l10n` together, then `apt-get -f install` (encoded in `01-strip-desktop.sh`) |
| `docker not active after reboot` | `docker.service` needs tens of seconds after boot; a single `systemctl is-active` sample right after the reboot always loses the race | poll `is-active` and `docker info` for up to 300 s before declaring failure |
| `snapd` / `lightdm` still installed after the strip (and `display-manager.service` alias back) | the upgrader reinstalls the snap stack and a display manager on jammy, and `lightdm` postinst recreates the DM alias | purge `firefox lightdm lightdm-gtk-greeter snapd` in the **post-hop** phase and delete `/etc/systemd/system/display-manager.service` |
| `mmvq.cu: error: function call must have a constant value in a constant expression` after "fixing" `common.cuh` | a blanket `s/constexpr __device__/__device__/g` on `common.cuh` strips `constexpr` from helpers that kernels use inside `constexpr` expressions (`calc_nwarps`, `get_device_table_id`, warp-size) | patch only the offending symbol (`kvalues_iq4nl`) and `git checkout --` that file first to undo any earlier blanket edit |
| `fattn-wmma-f16.cu: function call must have a constant value…` (55 errors) | the WMMA FlashAttention TU is Volta-only and cannot compile under CUDA 10.2 for Maxwell (cc 5.0) | move `fattn-wmma-f16.cu` aside and neutralise its call site in `fattn.cu`; unreachable at runtime since `fp16_mma_available(cc 5.3)` is false |
| `bin/gcc-8: No such file or directory` after a **successful** GCC build | vanilla GCC installs `$prefix/bin/{gcc,g++,cpp}`; the `-8` suffix only exists with `--program-suffix=-8`. The script also printed `GCC85_DONE` *after* the sanity check failed, so the runner had to catch it | install `gcc-8`/`g++-8`/`cpp-8` symlinks after `make install`, accept either name when probing, and make the sanity check `exit 1` instead of just printing |
| `E: Invalid record in the preferences file …, no Package header` and then **every** apt command fails | apt's *preferences* format has no comment syntax; a `//` or `#` header line makes the file unparsable, and apt refuses all work while it exists | write stanzas only (`Package:`/`Pin:`/`Pin-Priority:`), then verify with `apt-cache policy` and delete the file if it does not parse |
| `apt_pkg.Error: W:Ignoring file '….list.pre22' … invalid filename` | backups of `sources.list.d` entries were written **next to** the originals; apt and python-apt only accept names ending `.list` or `.sources`, and `do-release-upgrade` aborts with an exception rather than a warning | keep backups in `/var/backups/jetson-sources/`, never inside `sources.list.d` |
| `apt-get remove` refuses with "held broken packages" | L4T/OpenCV packages are intentionally held | expected; `apt-mark showhold` explains it |
| `fan` phase hangs at `systemctl enable --now jetfan.service` (job `waiting`, `jetfan` inactive) | `jetfan.service` was `After=multi-user.target` while the runner is itself `WantedBy=multi-user.target` → systemd job ordering deadlock | `After=local-fs.target` in `jetfan.service`; if already stuck, `systemctl stop jetfan`, remove `FAILED`, `systemctl start jetson-migrate` (fan phase reruns) |
| one package stays upgradable after Pro attach (`gcc-10-base`, `libgcc1` from focal) | a focal leftover `libgcc1` pins `gcc-10-base` to a `~20.04` version | `12-esm-setup.sh` purges `libgcc1` automatically **only when** the simulated removal plan is that single package, then installs `gcc-10-base` and runs `autoremove`; any wider plan is reported and left to a human |

### Recovering from a FAILED phase

```bash
sudo bash /opt/jetson-migrate/run.sh --dry-run   # see done / remaining phases, check scripts
cat /var/lib/jetson-migrate/FAILED          # which phase, why
tail -40 /var/log/<the phase log>           # what actually happened
# fix the cause, then:
sudo rm /var/lib/jetson-migrate/FAILED
sudo systemctl start jetson-migrate.service
```

Completed phases are skipped. To abandon entirely:

```bash
sudo systemctl disable --now jetson-migrate.service
```

---

## 7. Why the invariants matter

- **NVIDIA/L4T sources stay disabled** after the hop. Re-enabling them invites
  bionic debs onto jammy. CUDA 10.2 survives because it is pre-installed under
  `/usr/local/cuda`, not from apt.
- **`nvidia-l4t-*` and `libopencv*` are held** so the upgrader cannot prune the
  GPU stack. `libopencv-dev` is additionally pinned to 4.1.1 by
  `/etc/apt/preferences.d/pin-jetson-holds` (generated in the prep phases) to
  avoid Ubuntu's 4.2 replacing NVIDIA's headers.
- **A held package still counts as upgradable to the upgrader.** `apt-mark hold`
  stops `dist-upgrade` from touching it, but `python-apt`'s `is_upgradable()`
  ignores hold, and `do-release-upgrade` refuses while *any* package has a
  newer candidate — held or not. A hold alone is therefore not enough: the prep
  phases also pin the installed version (`Pin: version <installed>`,
  priority 1001), so the candidate *becomes* the installed version and the
  package stops being upgradable. Without this, `libopencv-dev` (NVIDIA 4.1.1
  vs Ubuntu 4.2.0) blocks the jammy hop permanently.
- **A zero from a broken tool is not a zero.** While an unparsable preferences
  file existed, `apt list --upgradable | wc -l` printed nothing and the guard
  read it as "0 pending", so prep reported success while doing nothing at all.
  Any guard built on a pipeline must first prove the tool still works
  (`apt-cache policy >/dev/null`) and must check the exit status of the
  commands it depends on.
- **`/proc/cmdline` stays under ~700 bytes.** U-Boot truncates silently; the
  board then boots without your flags and nothing tells you why.
- **`PMIC-Die` is never used for fan control** — it reports a constant ~50 °C
  and would hold the fan at a fixed duty cycle.
- **Nothing may depend on attached hardware.** `/etc/fstab` mounts only `/`,
  swap is `zram`, and `llama-cpp.service` uses `After=network.target` rather
  than `network-online.target` (which stalls boot ~2 min without a cable).
- **The LLM server has no authentication**, so `llama-cpp.service` binds
  `127.0.0.1:8080` only. Reach it from another machine with an SSH tunnel
  (`ssh -L 8080:127.0.0.1:8080 <user>@<board-ip>`), not by exposing it on the LAN.

---

## 8. Limitations

- **t210 is EOL.** No newer kernel, no JetPack 5, no livepatch. 22.04 is the end.
- **SD card wear.** This workload writes a lot. A USB SSD for `/var` or the
  whole root is the sensible next step; the guide does not cover it.
- **Offline `fsck` is manual.** You cannot fsck the root filesystem of a
  running system, and the initrd mounts root before systemd. Pull the card.
- **~6 tok/s** for Gemma3 1B Q4_K_M on the 128-core Maxwell GPU. Small models
  only; this is not a general-purpose inference box.
- **First boot needs a display**, once, for OEM setup. Everything after is headless.

---

## 9. File map

Numbered in runner order:

```
00-runner.sh            orchestrator (installed as /opt/jetson-migrate/run.sh)
00-deploy.sh            Mac-side rsync + unit install + start
01-strip-desktop.sh     headless strip before the focal hop (idempotent)
02-prep20.sh            focal prep: holds, sources, dist-upgrade, Prompt=lts
03-upgrade20.sh         18.04 -> 20.04 hop, with retry
04-strip-desktop.sh     thin wrapper: re-runs 01-strip-desktop.sh on focal
05-prep22.sh            jammy prep: dist-upgrade, Prompt=lts
lib-pin-held.sh         shared helper: pin held packages (used by 02 and 05)
lib-apt-sources.sh      shared helper: back up/disable third-party apt sources (02, 06)
lib-hop.sh              shared helper: do-release-upgrade retry loop (03, 06)
06-upgrade22.sh         20.04 -> 22.04 hop, with retry
07-finish-jammy.sh      purge upgrader remnants (desktop, snapd, lightdm, DM alias)
gcc85-build.sh          gcc 8.5.0, resumable, OOM back-off
08-llamacpp-build.sh    llama.cpp b5050 + CUDA 10.2 patches
09-redownload-serve.sh  model fetch + server health + completion test
10-fan-setup.sh         installs jetfan.sh + jetfan.service
11-docker-prep.sh       cgroup v1 + cmdline dedupe + iptables-legacy
12-esm-setup.sh         unattended-upgrades + Pro/ESM
13-vulkan-setup.sh      vulkan-tools/libvulkan1 + Tegra GPU verification
14-headless-check.sh    no-display / no-device assertions
jetfan.sh               fan controller v3.2 (installed verbatim by 10-fan-setup.sh)
jetfan.service          fan unit
jetson-migrate.service  oneshot wrapper for the runner
llama-cpp.service       llama-server unit
```

Removed earlier experiments (b5488 detour, WMMA/constexpr fix scripts, old fan
attempts) are folded into the scripts above and no longer shipped; their
lessons remain in the failure catalogue.
