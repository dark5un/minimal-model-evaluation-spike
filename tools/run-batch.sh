#!/usr/bin/env bash
# Batch runner: one command line from candidates/<name>.commands.txt per
# card, sequentially. Resumable: 00-newcard skips gates already recorded
# (catalog entry, existing weights, existing artifacts), so re-running
# this script after a failure continues where it stopped. Stops on the
# first failure with a pointer to the log. 00-newcard commits each card
# itself; nothing to do here. Disk holds the full batch (3.6T free);
# prune ~/.local/share/minimal-model-eval/models afterwards if needed.
set -u
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CMDS="$R/${1:-candidates/batch1.commands.txt}"
[ -f "$CMDS" ] || { echo "no command file: $CMDS" >&2; exit 1; }
NAME="$(basename "$CMDS" .commands.txt)"
LOG="$R/logs/$NAME-run.log"
cd "$R"
podman ps --format '{{.Names}}' | grep -qx squid || scripts/01-cage.sh
# harness plumbing check before any GPU time (08; deterministic model, no LLM)
if ! scripts/08-harness-selftest.sh >> "logs/$(basename "$0" .sh)-selftest.log" 2>&1; then
  echo "ABORT: 08-harness-selftest FAILED — plumbing problem, not a model issue; see logs/*selftest.log" | tee -a "logs/$(basename "$CMDS" .commands.txt)-run.log"
  exit 1
fi
total=$(grep -c . "$CMDS"); n=0
while IFS= read -r cmd; do
  n=$((n+1)); card="${cmd#scripts/00-newcard.sh }"; card="${card%% *}"
  echo "[$(date -u +%FT%TZ)] ($n/$total) START $card" | tee -a "$LOG"
  if bash -c "$cmd" >> "$LOG" 2>&1; then
    echo "[$(date -u +%FT%TZ)] ($n/$total) OK $card" | tee -a "$LOG"
  else
    echo "[$(date -u +%FT%TZ)] ($n/$total) FAILED $card — full output in $LOG; fix cause, rerun this script to resume" | tee -a "$LOG"
    exit 1
  fi
done < "$CMDS"
echo "[$(date -u +%FT%TZ)] batch complete: $n/$total" | tee -a "$LOG"
