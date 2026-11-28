#!/usr/bin/env bash
# 03: serving pre-flight (host side). Format failures are serving findings,
# never model verdicts (RESEARCH [55]).
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
curl -s http://10.40.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "model": "qwen2.5-coder-3b-instruct",
  "messages": [{"role": "user", "content": "What is 25 times 4? Use the calculator tool."}],
  "tools": [{"type":"function","function":{"name":"calculator","description":" arithmetic","parameters":{"type":"object","properties":{"expression":{"type":"string"}},"required":["expression"]}}}],
  "tool_choice": "auto",
  "max_tokens": 256
}' | tee "$R/logs/03-preflight-response.json" | jq '.choices[0].message.tool_calls'
