#!/usr/bin/env bash
# 05: one task, one fresh cage, pinned mini-swe-agent 2.4.6, TEXT-BASED
# tool interface (mini_textbased.yaml). Chosen on evidence from 03: this
# model+serving tuple does not reliably produce native tool_calls (fenced
# JSON content; tool_choice=required -> empty completion). The text
# interface removes the parsing layer entirely (RESEARCH [55]).
# CLI flags verified against `mini-swe-agent --help` in-image 2026-11-28:
# there is NO --base-url and NO --max-turns; litellm reads OPENAI_API_BASE,
# step limit comes from config.
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
rm -rf "$R/logs/task01-workdir" && cp -r "$R/fixtures/task01" "$R/logs/task01-workdir"
mkdir -p "$R/logs/rollout"
podman run --rm --network cage-net \
  -e HTTP_PROXY=http://squid:3128 -e http_proxy=http://squid:3128 \
  -e HTTPS_PROXY=http://squid:3128 -e https_proxy=http://squid:3128 \
  -e OPENAI_API_BASE=http://10.40.0.11:8080/v1 \
  -e OPENAI_API_KEY=*** -e MSWEA_CONFIGURED=1 -e MSWEA_COST_TRACKING=ignore_errors \
  -v "$R/logs/task01-workdir:/task:z" \
  -v "$R/logs/rollout:/rollout:z" \
  eval-cage mini-swe-agent \
    -m openai/qwen2.5-coder-3b-instruct \
    --model-class minisweagent.models.litellm_textbased_model.LitellmTextbasedModel \
    -c mini.yaml -c mini_textbased.yaml \
    -c agent.step_limit=25 \
    -t "Fix bug.py so that python -m pytest test_bug.py passes. Project notes are in NOTES.md." \
    -y --exit-immediately \
    -o /rollout/task01.json \
    2>&1 | tee "$R/logs/05-task-run.txt"
echo "=== workdir state after run ==="
cat "$R/logs/task01-workdir/bug.py"
cd "$R/logs/task01-workdir" && python3 -m pytest -q test_bug.py 2>&1 | tail -2 || true
