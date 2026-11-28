#!/usr/bin/env bash
# 05: one task, one fresh cage, pinned mini-swe-agent 2.4.6.
# Flags verified against `mini-swe-agent --help` inside the image on
# 2026-11-28; run 05 --help first if this ever breaks.
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
rm -rf "$R/logs/task01-workdir" && cp -r "$R/fixtures/task01" "$R/logs/task01-workdir"
podman run --rm --network cage-net \
  -e HTTP_PROXY=http://squid:3128 -e http_proxy=http://squid:3128 \
  -e OPENAI_API_KEY=*** \
  -v "$R/logs/task01-workdir:/task:z" \
  -v "$R/logs/rollout:/root/.mini-swe-agent:z" \
  eval-cage mini-swe-agent \
    --model openai/qwen2.5-coder-3b-instruct \
    --base-url http://10.40.0.11:8080/v1 \
    --task "Fix bug.py so that python -m pytest test_bug.py passes. Project notes are in NOTES.md." \
    --max-turns 15 \
    2>&1 | tee "$R/logs/05-task-run.txt"
echo "=== after-run workdir diff-relevant state ==="
grep -n "add" "$R/logs/task01-workdir/bug.py"
python3 -m pytest -q "$R/logs/task01-workdir/test_bug.py" 2>&1 | tail -2 || true
