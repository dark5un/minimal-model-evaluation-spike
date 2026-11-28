#!/usr/bin/env bash
# 03: serving pre-flight, run FROM THE CAGE through the proxy — proves the
# allowed route end to end and answers whether HTTP clients honour proxy
# env vars (the open question). Format failures are serving findings, never
# model verdicts (RESEARCH [55]).
# Knobs: MODEL_ID (served alias), CARD (names the evidence file).
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
MODEL_ID="${MODEL_ID:-qwen2.5-coder-3b-instruct}"

CARD="${CARD:?03: CARD (card token) is required — evidence files are keyed by card}"
OUT="$R/logs/03-preflight-response-$CARD.json"
podman run --rm --network cage-net \
  -e HTTP_PROXY=http://squid:3128 -e http_proxy=http://squid:3128 \
  eval-cage curl -s -m 300 http://10.40.0.11:8080/v1/chat/completions \
  -H 'Content-Type: application/json' -d '{
  "model": "'"$MODEL_ID"'",
  "messages": [{"role": "user", "content": "What is 25 times 4? Use the calculator tool."}],
  "tools": [{"type":"function","function":{"name":"calculator","description":"arithmetic","parameters":{"type":"object","properties":{"expression":{"type":"string"}},"required":["expression"]}}}],
  "tool_choice": "auto",
  "max_tokens": 256
}' | tee "$OUT" >/dev/null
# Gate on response SHAPE only: a null .choices / error body is a serving-format
# refusal (e.g. vendor 501 "decision model without text generation") — fail fast
# so gate 5 can't burn tenacity retries. A present-but-tool_call-less completion
# is a legitimate model finding (operator chooses interface from it).
if ! jq -e '.choices and (.choices | length > 0)' "$OUT" >/dev/null 2>&1; then
  echo "03: no completion returned by '$MODEL_ID' — serving/format finding, not a model verdict. Server said:" >&2
  jq -r '.error.message // .error // "?"' "$OUT" >&2 2>/dev/null || cat "$OUT" >&2
  exit 3
fi
jq '.choices[0].message.tool_calls' "$OUT"
