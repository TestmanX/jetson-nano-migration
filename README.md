# Jetson Nano: Ubuntu 18.04 → 22.04 migration kit

Turn a stock Jetson Nano 4 GB (t210, JetPack 4.6.1 `jetson-nano-jp461` SD image,
Ubuntu 18.04) into a **headless Ubuntu 22.04.5** server that keeps the NVIDIA
GPU stack usable well past its official end-of-life:

- Ubuntu **22.04.5 LTS** (Jammy), `multi-user.target`, no desktop
- **CUDA 10.2** / cuDNN / TensorRT / VPI / OpenCV 4.1.1 preserved (L4T kernel)
- **Vulkan 1.2** (Tegra GPU compute)
- **gcc 8.5.0** at `/usr/local/gcc-8.5` (CUDA 10.2 requires gcc ≤ 8)
- **llama.cpp b5050** built with CUDA for Maxwell (`sm_53`), serving
  Gemma 3 1B Q4_K_M on `127.0.0.1:8080` (OpenAI-compatible API)
- **Fan controller** with hysteresis on `/sys/devices/pwm-fan` (`jetfan.service`)
- **Docker** working on the 4.9 Tegra kernel (cgroup v1 + `iptables-legacy`)
- **Automatic security updates** (`unattended-upgrades`) and optional Ubuntu Pro/ESM

> **New here?** This README is the quick start. [`TUTORIAL.md`](TUTORIAL.md) is the
> full field-tested guide: why the migration is a resumable runner, verification
> commands, and a failure catalogue of every bug that stopped a real run.

## Requirements

- Jetson Nano **4 GB** Developer Kit (t210), 5 V / 4 A supply via DC jack, **J48 jumper fitted**
- 32 GB+ SD card (a USB SSD for root is better if you have one); the verified run used
  ~22 GB of 115 GB
- Stock **`jetson-nano-jp461-sd-card-image`** (Ubuntu 18.04.6) flashed and booted once
  with a monitor + keyboard to complete OEM setup and create your user
- Wired Ethernet (Wi-Fi works, but a cable is safer for two dist-upgrades)
- A Linux or macOS host with `bash`, `ssh`, `rsync` (the deploy script runs from there)
- Optional: an Ubuntu Pro token (free personal subscription covers 5 machines; needed
  for `esm-apps` security updates)

**Time and risk:** ~7–12 hours and up to five automatic reboots (six at most). Two
dist-upgrades write several GB to the SD card. A broken bootloader can only be fixed by
reflashing — nothing here can repair U-Boot. Prefer a good card or USB SSD.

## Quick start

```bash
git clone <your-fork-url> jetson-nano-migration
cd jetson-nano-migration
./00-deploy.sh <board-ip> <user>
```

`00-deploy.sh` prompts once for the SSH password and once for the remote `sudo`
password. It rsyncs the kit to `/tmp/jet-mig`, installs `/opt/jetson-migrate`,
enables `jetson-migrate.service` and starts it **detached** — SSH drops and reboots do
not stop it. Equivalently:

```bash
JETSON_IP=<board-ip> JETSON_USER=<user> ./00-deploy.sh
```

The board reboots itself after the focal prep/hop, the jammy prep/hop, and the Docker
prep; the runner resumes from `/var/lib/jetson-migrate/` each time.

### Optional: Ubuntu Pro / ESM before starting

If you have a Pro token, stage it before the `esm` phase. It is read once, attached,
and shredded on success; it is never stored in this repo:

```bash
ssh <user>@<board-ip> 'sudo sh -c "install -m 0600 /dev/stdin /etc/jetson-pro-token"' <<< "<token>"
```

If you skip this, attach later with `sudo pro attach <token>`.

## What runs (17 phases)

| Phase | What it does | Typical |
|---|---|---|
| `preflight` | checks aarch64, `nvidia-l4t-core`, `nvcc`, ≥15 GB free, DNS | seconds |
| `strip` | removes the desktop stack; sets `multi-user.target` | ~20 min |
| `hop20prep` | holds L4T/OpenCV pkgs, pins held updates, disables third-party apt sources, `dist-upgrade`, `Prompt=lts` | ~10 min + reboot |
| `hop20` | `do-release-upgrade` 18.04 → 20.04 | 1–2 h + reboot |
| `strip2` | repeats the desktop strip on focal (fixes broken deps first) | ~10–20 min |
| `hop22prep` | brings focal fully current so nothing is upgradable | 30–60 min + reboot if needed |
| `hop22` | `do-release-upgrade` 20.04 → 22.04 | 1.5–3 h + reboot |
| `finish` | purges leftover desktop/snapd/lightdm packages and the display-manager alias | ~20 min |
| `fan` | installs and starts the fan controller **before** the long builds | seconds |
| `gcc85` | builds gcc 8.5.0 from source (resumable, OOM back-off) | 30 min–5 h |
| `llama` | builds llama.cpp b5050 with CUDA 10.2 patches | 1.5–2 h |
| `serve` | downloads the GGUF model, starts `llama-server`, verifies a completion | ~10 min |
| `docker` | installs Docker, sets cgroup v1 cmdline flag, dedupes cmdline, `iptables-legacy` | minutes + reboot |
| `docker_ok` | proves the cgroup flag survived U-Boot and `hello-world` runs | seconds |
| `esm` | `unattended-upgrades`, optional Pro attach, leftover cleanup | minutes |
| `vulkan` | installs `vulkan-tools` / `libvulkan1`, verifies the Tegra GPU | seconds–minutes |
| `headless` | asserts the board boots with no display or removable-device dependency | seconds |

The runner is deliberately **phased and idempotent**: each phase is version-gated and
writes a `.done` marker under `/var/lib/jetson-migrate/`. A failure writes `FAILED`,
stops transient build units, disables the unit, and never reboots in a loop.

## Monitoring

```bash
ssh <user>@<board-ip> 'tail -f /var/log/jetson-migrate.log'   # phase transitions
ssh <user>@<board-ip> 'ls /var/lib/jetson-migrate/'           # *.done, FAILED, COMPLETE
```

Per-phase logs on the board:

| Log | Phase |
|---|---|
| `/var/log/jetson-20-upgrade.log` | focal prep + hop |
| `/var/log/jetson-22-upgrade.log` | jammy prep + hop |
| `/var/log/jetson-jammy-finish.log` | desktop/snap cleanup |
| `/var/log/gcc85-build.log` | gcc 8.5 build |
| `/var/log/llamacpp-build.log` | llama.cpp build |
| `/var/log/llama-verify2.log` | model download + server health/completion |
| `/var/log/jetson-esm.log` | unattended-upgrades / Ubuntu Pro |
| `/var/log/jetson-vulkan.log` | Vulkan install + verification |

Most phase scripts append to their logfile and print nothing to stdout — always check
the logs above when debugging.

Before starting or resuming, inspect what would run **without changing anything**:

```bash
ssh <user>@<board-ip> 'sudo bash /opt/jetson-migrate/run.sh --dry-run'
```

(The runner lives on the board as `/opt/jetson-migrate/run.sh`; the source is
`00-runner.sh` here.)

## After the migration

The runner finishes with the `headless` checks and writes
`/var/lib/jetson-migrate/COMPLETE`, then disables itself. Verify:

```bash
ssh <user>@<board-ip>
. /etc/os-release && echo "$PRETTY_NAME"      # Ubuntu 22.04.5 LTS
uname -r                                         # 4.9.253-tegra
/usr/local/cuda/bin/nvcc --version | tail -1     # cuda_10.2_r440
/usr/local/gcc-8.5/bin/gcc-8 --version | head -1 # gcc 8.5.0
vulkaninfo --summary 2>/dev/null | grep -m1 apiVersion  # 1.2.x
curl -s localhost:8080/health                    # llama-server {"status":"ok"}
systemctl is-active ssh docker llama-cpp jetfan unattended-upgrades
sudo bash /opt/jetson-migrate/scripts/14-headless-check.sh   # HEADLESS_CHECK fail=0
```

Two optional post-steps:

```bash
# Docker without sudo (log out/in afterwards)
sudo usermod -aG docker <user>

# If no token was staged before the esm phase:
sudo pro attach <token>
sudo apt-get update && sudo apt-get -y upgrade
```

`llama-server` has **no authentication** and binds `127.0.0.1:8080` only. From another
machine, use an SSH tunnel:

```bash
ssh -L 8080:127.0.0.1:8080 <user>@<board-ip>
# then talk to http://127.0.0.1:8080/v1/chat/completions from your machine
```

The default model is Gemma 3 1B Q4_K_M (`/opt/models/gemma3-1b-it-Q4_K_M.gguf`).
To use another GGUF, update the model path in `/etc/systemd/system/llama-cpp.service`
and `systemctl daemon-reload && systemctl restart llama-cpp`.

## Recovery

If a phase fails, the runner writes `/var/lib/jetson-migrate/FAILED` and disables
itself. Read the reason, fix the cause, then resume:

```bash
ssh <user>@<board-ip>
cat /var/lib/jetson-migrate/FAILED
tail -40 /var/log/<the phase log>
sudo rm -f /var/lib/jetson-migrate/FAILED
sudo systemctl reset-failed jetson-migrate.service
sudo systemctl enable --now jetson-migrate.service
```

Completed phases are skipped. If the board was rebooted manually mid-phase, a zero-byte
`FAILED` and a disabled unit can be left behind — the same sequence resumes it.

If SSH stops answering during the multi-hop reboots: the board's IP is DHCP and may
change; host keys change after every reflash (`ssh-keygen -R <board-ip>` or use a
temporary `UserKnownHostsFile`). Port 22 may be closed or accept TCP with no banner for
minutes while it reboots. Wait; power-cycle only if it stays down for more than ~10
minutes — the runner resumes from the last `.done` marker on boot.

If a hop leaves the board unbootable, the only recovery is a reflash. Nothing here can
repair U-Boot; the kit refuses to touch `extlinux.conf` if the cmdline estimate would
approach the ~714-byte U-Boot truncation point.

See [`TUTORIAL.md`](TUTORIAL.md) for the full failure catalogue and invariants.

## Repository layout

Scripts are numbered in execution order; `04-strip-desktop.sh` is a thin wrapper around
`01-strip-desktop.sh`, so the strip logic has one implementation. Shared logic lives in
`lib-*.sh` and must not be duplicated into phase scripts.

```
00-deploy.sh          host-side deploy (rsync + install + start)
00-runner.sh          orchestrator (installed as /opt/jetson-migrate/run.sh)
01..14-*.sh           numbered phase scripts (see phase table)
gcc85-build.sh        gcc 8.5 build (invoked by runner as transient unit)
lib-pin-held.sh       pin held packages (apt preferences: stanzas only, no comments)
lib-apt-sources.sh    back up/disable third-party apt sources before a hop
lib-hop.sh            do-release-upgrade retry loop
lib-retry.sh          bounded retries for apt/Pro calls
jetfan.sh/.service    fan controller and unit (installed verbatim by 10-fan-setup.sh)
llama-cpp.service     llama-server unit
jetson-migrate.service oneshot wrapper for the runner
lint.sh               bash -n + shellcheck when installed
.github/workflows/lint.yml   CI lint
TUTORIAL.md           full guide + failure catalogue
```

## Lint / CI

```bash
./lint.sh    # bash -n on every script, plus shellcheck -S error if installed
```

CI (`.github/workflows/lint.yml`) installs shellcheck and runs the same script.

## License

MIT — see [`LICENSE`](LICENSE).

This kit builds on other projects and documentation (llama.cpp, the
CUDA 10.2 Jetson build recipe from `kreier/llama.cpp-jetson`, NVIDIA Jetson
Linux docs, Khronos Vulkan docs, Ubuntu/Canonical); see
[`ACKNOWLEDGMENTS.md`](ACKNOWLEDGMENTS.md). Those works keep their own
licenses. If you reuse this kit, keep the MIT copyright notice and the
acknowledgements.
