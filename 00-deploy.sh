#!/bin/bash
# Deploy the migration kit to a Jetson and start the resumable runner.
# Runs FROM THE MAC. Prompts once for the remote sudo password.
#
# Usage (either positional args or environment variables):
#   ./00-deploy.sh <ip> <user>
#   JETSON_IP=192.168.1.50 JETSON_USER=jetson ./00-deploy.sh
#
# The runner is a systemd oneshot, so it survives SSH drops and reboots.
# It self-disables when /var/lib/jetson-migrate/COMPLETE appears.
set -eu

HOST=${1:-${JETSON_IP:-}}
USER_=${2:-${JETSON_USER:-}}

if [ -z "$HOST" ] || [ -z "$USER_" ]; then
    echo "Error: board IP and user are required."
    echo "Usage: ./00-deploy.sh <ip> <user>"
    echo "   or: JETSON_IP=<ip> JETSON_USER=<user> ./00-deploy.sh"
    exit 1
fi

SSH_OPTS="-o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new"
SRC=$(cd "$(dirname "$0")" && pwd)

echo "== staging to ${USER_}@${HOST}:/tmp/jet-mig =="
rsync -a --delete -e "ssh $SSH_OPTS" \
    --exclude '__pycache__' \
    --exclude '*.md' \
    --exclude '.DS_Store' \
    "$SRC/" "${USER_}@${HOST}:/tmp/jet-mig/"

echo "== installing + starting runner (sudo prompt follows) =="
# Stage the installer as a FILE and run it with a real tty. Sending it via
# `ssh -t ... 'sudo -k bash -s' <<'REMOTE'` makes stdin a heredoc, so OpenSSH
# refuses to allocate a pseudo-terminal ("Pseudo-terminal will not be
# allocated because stdin is not a terminal") and sudo fails with "no tty
# present". A file keeps stdin free for the sudo prompt.
TMP_INSTALL=$(mktemp)
trap 'rm -f "$TMP_INSTALL"' EXIT
cat > "$TMP_INSTALL" <<'REMOTE'
set -eu
install -d -m 0755 /opt/jetson-migrate/scripts
rm -f /opt/jetson-migrate/scripts/*
cp /tmp/jet-mig/*.sh /tmp/jet-mig/*.service /opt/jetson-migrate/scripts/
chmod 0755 /opt/jetson-migrate/scripts/*.sh
install -m 0755 /opt/jetson-migrate/scripts/00-runner.sh /opt/jetson-migrate/run.sh
install -m 0644 /opt/jetson-migrate/scripts/jetson-migrate.service /etc/systemd/system/jetson-migrate.service
install -d -m 0755 /var/lib/jetson-migrate

# never carry state over from an earlier attempt
rm -f /var/lib/jetson-migrate/FAILED /var/lib/jetson-migrate/COMPLETE

systemctl daemon-reload
systemctl enable jetson-migrate.service
echo "-- preflight --"
bash -c '. /etc/os-release; echo "os=$PRETTY_NAME kernel=$(uname -r)"; df -h / | tail -1; free -m | awk "/Mem:/{print \$2\"MB ram\"}"; ls -l /usr/local/cuda/bin/nvcc'

echo "-- starting runner (detached) --"
systemctl start --no-block jetson-migrate.service
sleep 20
echo "-- state --"
systemctl is-active jetson-migrate.service || true
tail -20 /var/log/jetson-migrate.log 2>/dev/null || echo "no log yet"
REMOTE
# rsync (not scp): same ssh path as the kit staging, one transport
rsync -a -q -e "ssh $SSH_OPTS" "$TMP_INSTALL" "${USER_}@${HOST}:/tmp/jet-install.sh"
ssh -t $SSH_OPTS "${USER_}@${HOST}" 'sudo -k bash /tmp/jet-install.sh; rc=$?; rm -f /tmp/jet-install.sh; exit $rc'

cat <<EOF

Deployed. Monitor from the Mac:
  ssh ${USER_}@${HOST} 'tail -f /var/log/jetson-migrate.log'
  ssh ${USER_}@${HOST} 'ls /var/lib/jetson-migrate/'

Phases run in order; the board reboots itself after the focal prep/hop, the
jammy prep/hop, and the docker prep. Follow the per-phase logs on the box:
  /var/log/jetson-20-upgrade.log     focal prep + hop
  /var/log/jetson-22-upgrade.log     jammy prep + hop
  /var/log/jetson-jammy-finish.log   desktop remnants
  /var/log/gcc85-build.log           gcc 8.5
  /var/log/llamacpp-build.log        llama.cpp
  /var/log/llama-verify2.log         model + server health
  /var/log/jetson-esm.log            ESM / unattended-upgrades
  /var/log/jetson-vulkan.log         Vulkan install + verification

To stop for good:
  ssh ${USER_}@${HOST} 'sudo systemctl disable --now jetson-migrate.service'
EOF
