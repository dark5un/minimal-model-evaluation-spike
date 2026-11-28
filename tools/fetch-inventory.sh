#!/usr/bin/env bash
# Tool 1: inventory snapshot of the text-capable HF population (metadata
# only — never weights). Full re-fetch every run; history = dated files;
# "new since last week" = offline diff. Authenticated via the cached hf
# token. Query surface verified live 2026-11-28 (hf models ls --json
# --expand; CLI paginates the cursor itself).
# Usage: fetch-inventory.sh [limit]   (default 1000000 = everything)
set -euo pipefail
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEEK="$(date -u +%G-W%V)"
OUT="$R/inventory/inventory-$WEEK.jsonl"
TMP="$OUT.tmp.$$"
LIMIT="${1:-1000000}"
mkdir -p "$R/inventory"
: > "$TMP"
# Both tags: the audit families include multimodal MoEs (Inkling,
# Muse-Glimmer, ThinkingCap) that sit on image-text-to-text.
for TAG in text-generation image-text-to-text; do
  echo "fetching $TAG ..." >&2
  hf models ls --pipeline-tag "$TAG" --json --limit "$LIMIT" \
    --expand createdAt,lastModified,downloads,likes,tags,gated,author \
    | jq -c --arg t "$TAG" '.[] | {id, author, createdAt, lastModified, downloads, likes, gated, tags, pipeline_tag: $t}' \
    >> "$TMP"
  sleep 2
done
# Gate G1
COUNT=$(wc -l < "$TMP")
[ "$COUNT" -ge 1000 ] || { echo "G1 FAIL: only $COUNT rows" >&2; rm -f "$TMP"; exit 1; }
tail -1 "$TMP" | jq -e . >/dev/null 2>&1 || { echo "G1 FAIL: last line not JSON" >&2; rm -f "$TMP"; exit 1; }
PREV=$(ls -1 "$R"/inventory/inventory-*.jsonl 2>/dev/null | tail -1 || true)
if [ -n "$PREV" ]; then
  P=$(wc -l < "$PREV")
  [ "$COUNT" -ge $((P*8/10)) ] && [ "$COUNT" -le $((P*12/10)) ] \
    || { echo "G1 FAIL: $COUNT rows vs previous $P ($PREV)" >&2; rm -f "$TMP"; exit 1; }
fi
mv "$TMP" "$OUT"
echo "${OUT#$R/}: $COUNT rows"
