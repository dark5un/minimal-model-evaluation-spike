#!/usr/bin/env bash
# 01: cage up — two networks, squid attached to both, cage image built.
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
podman network create model-net --subnet 10.40.0.0/24 2>/dev/null || true
podman network create cage-net --subnet 10.41.0.0/24 --internal 2>/dev/null || true
podman rm -f squid 2>/dev/null || true
# Crash recovery: reap stray cage/model containers orphaned by interrupted
# runs (05 uses --rm; a worker crash leaves the container in the DB, and
# its libpod lock ID then collides with new containers sharing a volume:
# "deadlock due to lock mismatch", seen after t_a8d5eea4 run-24 crash).
for z in $(podman ps -aq --filter "ancestor=localhost/eval-cage" \
                  --filter "ancestor=localhost/eval-model"); do
  podman rm -f "$z" >/dev/null 2>&1 || true
done
# Volume lock note (t_a8d5eea4): the original 'squidlogs' volume acquired a
# corrupt lock ID (4) when the run-24 worker crashed; every new container
# mounting it then dies with "deadlock due to lock mismatch" and removal is
# operator-gated. Left inert (its access.log is a backup of windows already
# committed in results/evidence/); squid logs move to generationed volume
# names below. Per-run window capture does not rely on cross-restart log
# continuity: BEFORE/AFTER marks read the live log at run time.
SQUIDLOGS_VOL=squidlogs-g2
podman volume create "$SQUIDLOGS_VOL" >/dev/null 2>&1 || true
podman run -d --name squid --network model-net \
  -v "$R/config/squid.conf:/etc/squid/squid.conf:ro,z" \
  -v "$SQUIDLOGS_VOL":/var/log/squid \
  docker.io/ubuntu/squid:latest
podman network connect cage-net squid
podman build -t eval-cage -f "$R/cage/Containerfile" "$R/cage"
podman ps --filter name=squid --format '{{.Names}} {{.Status}}'
