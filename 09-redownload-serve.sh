#!/bin/bash
# Fetch the model, bring up llama-server, and prove it answers a real request.
# Standalone: assumes root (the runner calls it as root), does not use sudo -n.
#   MODEL_PATH / MODEL_URL env vars override the defaults.
exec >>/var/log/llama-verify2.log 2>&1
set -u

M=${MODEL_PATH:-/opt/models/gemma3-1b-it-Q4_K_M.gguf}
URL=${MODEL_URL:-https://huggingface.co/ggml-org/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf}

echo "==== $(date -Is) model fetch ===="
. /etc/os-release; echo "os=$PRETTY_NAME"

# curl is not guaranteed on a stripped image (the desktop purge can take it out)
if ! command -v curl >/dev/null 2>&1; then
    apt-get -y install curl || { echo "CURL_INSTALL_FAILED"; exit 1; }
fi

mkdir -p "$(dirname "$M")"

magic() { head -c 4 "$1" 2>/dev/null | tr -d '\0'; }

if [ -s "$M" ] && [ "$(magic "$M")" = "GGUF" ]; then
    echo "already present and valid"
else
    rm -f "$M.part"
    curl -L --fail --retry 3 --retry-delay 5 --max-time 1800 -o "$M.part" "$URL" \
        || { echo "DOWNLOAD_FAILED"; exit 1; }
    [ "$(magic "$M.part")" = "GGUF" ] || { echo "CORRUPT_FILE"; exit 1; }
    mv -f "$M.part" "$M"
fi
ls -lh "$M"
echo "magic: [$(magic "$M")]"

echo "==== starting server ===="
# restart (not just "enable --now") so a retry picks up a new unit/model
systemctl enable llama-cpp.service
systemctl restart llama-cpp.service

t0=$SECONDS
code=000
for i in $(seq 1 80); do
    code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 http://127.0.0.1:8080/health 2>/dev/null || echo 000)
    [ "$code" = "200" ] && break
    sleep 15
done
echo "health $code after $((SECONDS - t0))s"

if [ "$code" != "200" ]; then
    echo "HEALTH_NEVER_OK"
    journalctl -u llama-cpp.service -n 12 --no-pager 2>/dev/null | cut -c1-140
    exit 1
fi

echo "==== completion test ===="
t0=$SECONDS
curl -s --max-time 180 http://127.0.0.1:8080/v1/chat/completions \
    -H "Content-Type: application/json" \
    -d '{"messages":[{"role":"user","content":"Name the capital of France in one word."}],"max_tokens":16}' \
    > /tmp/resp.json
head -c 600 /tmp/resp.json; echo
echo "elapsed=$((SECONDS - t0))s"
free -m | awk '/Mem:/{print "mem: " $3 " used " $7 " available"}'

# a served completion is the real proof, not just a healthy port
grep -q '"content"' /tmp/resp.json || { echo "NO_CONTENT_IN_RESPONSE"; exit 1; }

echo "==== VERIFY2_DONE $(date -Is) ===="
