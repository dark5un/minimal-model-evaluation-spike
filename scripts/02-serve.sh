#!/usr/bin/env bash
# 02: pinned llama-server in its OWN container, attached only to model-net.
# Rootless podman finding (2026-11-28): host loopback is unreachable from
# custom networks, so the loader lives inside the network stack at a fixed
# IP (10.40.0.11); the cage reaches it only via squid. Weights bind-mounted
# read-only; the binary is the hash-pinned llama-b12833 tarball, not a
# vendor image.
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
CTX="$HOME/.local/share/minimal-model-eval/model-ctx"   # contains llama/ from the pinned tarball
MODELS="$HOME/.local/share/minimal-model-eval/models"
pkill -f llama-server 2>/dev/null || true
podman build -t eval-model -f "$R/model/Containerfile" "$CTX"
podman rm -f model 2>/dev/null || true
podman run -d --name model --network model-net --ip 10.40.0.11 \
  -v "$MODELS:/model:ro,z" eval-model
for i in $(seq 1 45); do
  podman logs model 2>&1 | grep -q "server is listening" && break
  sleep 2
done
podman logs model 2>&1 | tail -4
