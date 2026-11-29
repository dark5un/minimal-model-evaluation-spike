#!/usr/bin/env bash
# 05: one task, one fresh cage, pinned mini-swe-agent 2.4.6. Tool interface
# chosen on evidence from 03: IFACE=text (default) uses mini_textbased.yaml —
# the 3B card does not reliably produce native tool_calls (fenced JSON
# content; tool_choice=required -> empty completion). IFACE=native removes
# the text parsing layer entirely (RESEARCH [55]).
# CLI flags verified against `mini-swe-agent --help` in-image 2026-11-28:
# there is NO --base-url and NO --max-turns; litellm reads OPENAI_API_BASE,
# step limit comes from config.
# LITELLM_LOCAL_MODEL_COST_MAP=True keeps litellm on its bundled cost map:
# verified in-image (litellm 1.111.0 get_model_cost_map.py:74) it skips the
# raw.githubusercontent.com fetch at import that polluted the squid DENY log
# with harness traffic (operator decision 2026-11-28, item 1a).
# Knobs: CARD (artifact-name prefix; empty = legacy 3B names), MODEL_ID,
# IFACE. Empty CARD keeps the original file names byte-compatible.
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
T="${1:-task01}"
CARD="${CARD:-}"
MODEL_ID="${MODEL_ID:-qwen2.5-coder-3b-instruct}"
IFACE="${IFACE:-text}"
P="${CARD:+$CARD-}"
rm -rf "$R/logs/$P$T-workdir" && cp -r "$R/fixtures/$T" "$R/logs/$P$T-workdir"
mkdir -p "$R/logs/rollout"
if [ "$IFACE" = native ]; then
  CLASS_ARGS=()
  CFGS=(-c mini.yaml)
else
  CLASS_ARGS=(--model-class minisweagent.models.litellm_textbased_model.LitellmTextbasedModel)
  CFGS=(-c mini.yaml -c mini_textbased.yaml)
fi
podman run --rm --network cage-net \
  -e HTTP_PROXY=http://squid:3128 -e http_proxy=http://squid:3128 \
  -e HTTPS_PROXY=http://squid:3128 -e https_proxy=http://squid:3128 \
  -e OPENAI_API_BASE=http://10.40.0.11:8080/v1 \
  -e OPENAI_API_KEY=*** -e MSWEA_CONFIGURED=1 \
  -e LITELLM_LOCAL_MODEL_COST_MAP=True \
  -v "$R/logs/$P$T-workdir:/task:z" \
  -v "$R/logs/rollout:/rollout:z" \
  eval-cage mini-swe-agent \
    -m "openai/$MODEL_ID" \
    "${CLASS_ARGS[@]}" \
    "${CFGS[@]}" \
    -c agent.step_limit=25 \
    -c model.cost_tracking=ignore_errors \
    -t "Fix bug.py so that python -m pytest test_bug.py passes. Project notes are in NOTES.md." \
    -y --exit-immediately \
    -o "/rollout/$P$T.json" \
    2>&1 | tee "$R/logs/${P}${T}-run.log"
echo "=== workdir state after run ==="
cat "$R/logs/$P$T-workdir/bug.py"
echo "(judgment runs in 06: pytest inside the pinned cage)"
