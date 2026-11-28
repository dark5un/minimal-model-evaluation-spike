#!/usr/bin/env bash
# Tool 3: candidates/<name>.json -> exact runner commands (spike's
# 00-newcard.sh is the per-card pipeline). Emits only; runs nothing.
# Interface stays an explicit operator flag (batch-1 rule: preflight
# evidence first, no silent choice).
# Usage: gen-commands.sh candidates/batch1.json [--interface text]
set -euo pipefail
F="$1"; IFACE="--interface text"
[ "${2:-}" = "--interface-preflight" ] && IFACE=""   # omit flag -> 00 runs preflight and stops
jq -r --arg ifc "$IFACE" '
  .cards[] | select(.file != null and .commit != null)
  | "scripts/00-newcard.sh \(.card) \(.repo) \(.file) \(.commit) \($ifc)"
' "$F" | sed 's/ *$//'
