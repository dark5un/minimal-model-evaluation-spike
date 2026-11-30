#!/usr/bin/env bash
# 09: repeat-probe driver (S5, t_7763f02d; execution plan in
# docs/s5-probe-design.md §4). Runs task <T> N times for card <CARD> with
# interface <IFACE>: each iteration is 05 (fresh workdir + committed
# per-run evidence bundle) immediately followed by 06 (per-run report page
# inside the bundle), so the workdir is captured before the next run can
# overwrite it. Resumable: a run with a committed evidence dir is skipped
# (append-only, D8). Requires the card already served (02) and gates
# recorded (00 path); this driver adds no gates of its own.
# usage: 09-proberuns.sh <card> <task> [N=3] ; env: IFACE (default text),
#        MODEL_ID (default = card token)
set -euo pipefail
R="${SPIKE_REPO:-$HOME/workspace/experiments/minimal-model-evaluation-spike}"
CARD="${1:?card}"; T="${2:?task}"; N="${3:-3}"
IFACE="${IFACE:-text}"
MODEL_ID="${MODEL_ID:-$CARD}"
export CARD MODEL_ID IFACE
IPT=""; [ "$IFACE" = native ] && IPT="-native"
KEY="${CARD}-${T}${IPT}"
case "$N" in (*[!0-9]*|'') echo "09: N must be a positive integer, got '$N'" >&2; exit 1;; esac
[ "$N" -ge 1 ] || { echo "09: N must be >= 1" >&2; exit 1; }
for ((i=1; i<=N; i++)); do
  if [ -s "$R/results/evidence/$KEY/run$i/meta.json" ]; then
    echo "-- $KEY run$i: evidence committed, skipped (resumable)"
    continue
  fi
  echo "-- $KEY run$i ($IFACE)"
  RUN="$i" "$R/scripts/05-task.sh" "$T"
  RUN="$i" "$R/scripts/06-report.sh" "$T" > /dev/null
done
echo "== 09 done: $KEY runs 1..$N; evidence under results/evidence/$KEY/"
