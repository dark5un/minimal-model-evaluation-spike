#!/usr/bin/env bash
# 02: pinned llama-server in its OWN container, attached only to model-net.
# Rootless podman finding (2026-11-28): host loopback is unreachable from
# custom networks, so the loader lives inside the network stack at a fixed
# IP (10.40.0.11); the cage reaches it only via squid. Weights bind-mounted
# read-only; the binary is the hash-pinned llama-b12833 tarball, not a
# vendor image.
# Per-card knobs (defaults keep the 3B card reproducible):
#   GGUF=<file under models/>  MODEL_ID=<served alias, -a/--alias verified
#   against llama-server --help in-image b12833>
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
CTX="$HOME/.local/share/minimal-model-eval/model-ctx"   # contains llama/ from the pinned tarball
MODELS="$HOME/.local/share/minimal-model-eval/models"
GGUF="${GGUF:-qwen2.5-coder-3b-instruct-q4_k_m.gguf}"
MODEL_ID="${MODEL_ID:-qwen2.5-coder-3b-instruct}"
[ -f "$MODELS/$GGUF" ] || { echo "weights missing: $MODELS/$GGUF" >&2; exit 1; }
pkill -f llama-server 2>/dev/null || true
podman build -t eval-model -f "$R/model/Containerfile" "$CTX"
podman rm -f model 2>/dev/null || true
podman run -d --name model --network model-net --ip 10.40.0.11 \
  -v "$MODELS:/model:ro,z" eval-model \
  --model "/model/$GGUF" --alias "$MODEL_ID" \
  --host 10.40.0.11 --port 8080 -c 16384 -t 16 --no-webui
for i in $(seq 1 45); do
  podman logs model 2>&1 | grep -q "server is listening" && break
  sleep 2
done
# serve evidence: per-card log (named by the served alias = card token for
# new cards). Recreating the container loses podman logs, so capture now.
podman logs model > "$R/logs/llama-server-${MODEL_ID}.log" 2>&1
podman logs model 2>&1 | tail -4
