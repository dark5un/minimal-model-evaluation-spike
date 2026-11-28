#!/usr/bin/env bash
# 02: pinned llama-server, bound to the model-net bridge ONLY.
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
BIN="$HOME/.local/share/minimal-model-eval/bin/llama-b12833"
GGUF="$HOME/.local/share/minimal-model-eval/models/qwen2.5-coder-3b-instruct-q4_k_m.gguf"
pkill -f llama-server 2>/dev/null || true
"$BIN/bin/llama-server" -m "$GGUF" --host 10.40.0.1 --port 8080 \
  -c 16384 -t 16 --no-webui \
  > "$R/logs/llama-server.log" 2>&1 &
sleep 8
curl -sf http://10.40.0.1:8080/v1/models | tee "$R/logs/preflight-model-list.json"
