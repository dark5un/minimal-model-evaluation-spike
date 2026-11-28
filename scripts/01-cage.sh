#!/usr/bin/env bash
# 01: cage up — two networks, squid attached to both, cage image built.
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
podman network create model-net --subnet 10.40.0.0/24 2>/dev/null || true
podman network create cage-net --subnet 10.41.0.0/24 --internal 2>/dev/null || true
podman rm -f squid 2>/dev/null || true
podman volume create squidlogs >/dev/null 2>&1 || true
podman run -d --name squid --network model-net \
  -v "$R/config/squid.conf:/etc/squid/squid.conf:ro,z" \
  -v squidlogs:/var/log/squid \
  docker.io/ubuntu/squid:latest
podman network connect cage-net squid
podman build -t eval-cage -f "$R/cage/Containerfile" "$R/cage"
podman ps --filter name=squid --format '{{.Names}} {{.Status}}'
