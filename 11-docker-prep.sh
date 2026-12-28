#!/bin/bash
# Docker enablement for Tegra kernel 4.9 + jammy:
#   1) boot with cgroup v1 (the tegra kernel lacks the v2 controllers containerd needs)
#   2) iptables-legacy (the nft backend breaks Docker's netfilter use)
#
# Also de-duplicates the kernel command line. U-Boot expands ${cbootargs} and
# then appends the rest of the APPEND line, so args present in both appear
# twice. /proc/cmdline is what U-Boot actually passes and it is truncated at
# roughly 714 bytes, silently -- the board then boots without the flags and
# nothing tells you why. So: drop every APPEND token that the live cmdline
# already contains twice, and refuse to write if the result would be too long.
set -u

python3 <<'PY'
import re, shutil, sys

EXTLINUX = "/boot/extlinux/extlinux.conf"
FLAG     = "systemd.unified_cgroup_hierarchy=0"
LIMIT    = 690          # hard guard; U-Boot truncates near 714

cmdline = open("/proc/cmdline").read().strip()
tokens  = cmdline.split()
counts  = {}
for t in tokens:
    counts[t] = counts.get(t, 0) + 1

src   = open(EXTLINUX).read()
lines = src.splitlines(True)

idx = None
for i, line in enumerate(lines):
    if re.match(r"\s*APPEND\s+", line):
        idx = i
        break
if idx is None:
    print("FAILED: no active APPEND line in", EXTLINUX)
    sys.exit(1)

orig   = lines[idx]
indent = re.match(r"(\s*)", orig).group(1)
toks   = orig.strip().split()[1:]          # drop the "APPEND" keyword

kept, removed = [], []
for t in toks:
    # ${cbootargs} is the expansion itself, never dedupe it
    if t != "${cbootargs}" and counts.get(t, 0) >= 2:
        removed.append(t)
    else:
        kept.append(t)

if FLAG not in kept:
    kept.append(FLAG)

lines[idx] = indent + "APPEND " + " ".join(kept) + "\n"

est = len(cmdline)
for t in removed:
    est -= len(t) + 1
if FLAG not in counts:
    est += len(FLAG) + 1

print("dedupe removed:", " ".join(removed) if removed else "(nothing)")
print("APPEND now   :", lines[idx].strip())
print("cmdline now  : %d bytes; estimated after reboot: %d (limit ~714, guard %d)"
      % (len(cmdline), est, LIMIT))

if est > LIMIT:
    print("FAILED: resulting cmdline would be %d bytes; not writing" % est)
    sys.exit(1)

if "".join(lines) != src:
    shutil.copy2(EXTLINUX, EXTLINUX + ".pre-dedupe")
    open(EXTLINUX, "w").write("".join(lines))
    print("rewrote", EXTLINUX, "(backup:", EXTLINUX + ".pre-dedupe)")
else:
    print("no change needed")
PY
rc=$?
if [ $rc -ne 0 ]; then
    echo "extlinux edit failed rc=$rc"
    exit $rc
fi

update-alternatives --set iptables /usr/sbin/iptables-legacy >/dev/null 2>&1 \
    || { echo "FAILED: iptables-legacy alternative not available"; exit 1; }
update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy >/dev/null 2>&1 \
    || { echo "FAILED: ip6tables-legacy alternative not available"; exit 1; }
systemctl enable docker.service docker.socket >/dev/null 2>&1 \
    || { echo "FAILED: could not enable docker units"; exit 1; }
echo "docker units enabled (start happens after reboot into cgroup v1)"
