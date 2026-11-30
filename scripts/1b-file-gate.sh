#!/usr/bin/env bash
# 1b-file-gate: the content gate for a pinned GGUF card (THREAT-MODEL.md).
# Called by 00-newcard.sh inside the pipeline, and runnable directly for
# re-verification/backfill of existing cards — one implementation, same
# evidence shape either way.
# usage: 1b-file-gate.sh <card-id> [--upstream <repo>@<sha> | --no-upstream]
#        [--gate-exception '<substring> :: <why>']
# The card's repo/file/commit/sha256 come from its catalog model entry —
# this script never guesses them and takes no second list.
# --gate-exception binds to evidence: the substring must match EXACTLY ONE
# flag the gate just raised; zero or several matches stop the card. A note
# can never blanket-pass a card flagged for a different reason.
# The GGUF's own origin claim is printed for the human; never trusted.
# Skip-if-recorded: an existing kind:"file-gate" entry for the card ends it.
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
CARD="${1:?card-id}"; shift || true
UPSTREAM=""; NO_UPSTREAM=0; GATE_EXC=""
while [ $# -gt 0 ]; do
  case "$1" in
    --upstream) UPSTREAM="$2"; shift 2 ;;
    --no-upstream) NO_UPSTREAM=1; shift ;;
    --gate-exception) GATE_EXC="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
[[ -z "$GATE_EXC" || ( "$GATE_EXC" == *::* && "${GATE_EXC%%::*}" =~ [^[:space:]] && "${GATE_EXC#*::}" =~ [^[:space:]] ) ]] || \
  { echo "1b: --gate-exception grammar is '<non-blank substring of ONE flag> :: <non-blank why>' — got: '$GATE_EXC'" >&2; exit 1; }
[ -f "$R/catalog.jsonl" ] || { echo "1b: catalog.jsonl missing at $R — run from the canonical repo checkout" >&2; exit 1; }
MODELS="$HOME/.local/share/minimal-model-eval/models"

ENTRY_COUNT="$(jq -s --arg c "$CARD" '[.[]|select(.kind=="model" and .card==$c)]|length' "$R/catalog.jsonl")"
[ "$ENTRY_COUNT" = "1" ] || { echo "1b: expected exactly one model entry for card '$CARD', found $ENTRY_COUNT — duplicates are resolved by a human correction, never by last-one-wins" >&2; exit 1; }
ENTRY="$(jq -c --arg c "$CARD" 'select(.kind=="model" and .card==$c)' "$R/catalog.jsonl" | tail -1)"
FILE="$(jq -r '.file' <<<"$ENTRY")"; REPO="$(jq -r '.repo' <<<"$ENTRY")"; COMMIT="$(jq -r '.commit' <<<"$ENTRY")"

FG_COUNT="$(jq -s --arg c "$CARD" '[.[]|select(.kind=="file-gate" and .card==$c)]|length' "$R/catalog.jsonl")"
if [ "$FG_COUNT" = "1" ]; then
  echo "1b: file-gate entry for card '$CARD' exists; skipping"
  exit 0
fi
[ "$FG_COUNT" = "0" ] || { echo "1b: $FG_COUNT file-gate entries for card '$CARD' — expected 0 (run) or 1 (done); duplicates are resolved by a human correction, never silently" >&2; exit 1; }
[ -f "$MODELS/$FILE" ] || { echo "1b: weights missing ($MODELS/$FILE) — gate 1 (re-fetch) owns downloads" >&2; exit 1; }

mkdir -p "$R/logs"
GOUT="$R/logs/1b-file-gate-$CARD.json"
FG=("$R/tools/gguf-file-gate.py" "$MODELS/$FILE")
UPGIT=""; RTOK=""; RJIN=""
echo "1b: $CARD :: $REPO @ ${COMMIT:0:10}"
if [ "$NO_UPSTREAM" = 1 ]; then
  echo "1b: --no-upstream: structural checks + classifier only; catalog records upstream:none (explicit) = lineage: unverified"
else
  [ -n "$UPSTREAM" ] || { echo "1b: need --upstream <repo>@<sha> OR explicit --no-upstream. Refusing to guess: the GGUF's own origin claim is attacker-writable." >&2; exit 1; }
  UP_REPO="${UPSTREAM%@*}"; UP_SHA="${UPSTREAM#*@}"
  [[ "$UP_SHA" =~ ^[0-9a-f]{7,40}$ ]] || { echo "1b: --upstream sha must be a commit hash (hex 7-40), got '$UP_SHA' — branch names would silently drift the pin" >&2; exit 1; }
  [ -n "$UP_REPO" ] && [ "$UP_REPO" != "$UPSTREAM" ] || { echo "1b: --upstream must be repo@sha" >&2; exit 1; }
  REFS="$HOME/.local/share/minimal-model-eval/refs/$UP_REPO@$UP_SHA"
  mkdir -p "$REFS"
  for F in tokenizer_config.json chat_template.jinja; do
    [ -s "$REFS/$F" ] || curl -sfL "https://huggingface.co/$UP_REPO/resolve/$UP_SHA/$F" -o "$REFS/$F" || rm -f "$REFS/$F"
  done
  [ -s "$REFS/tokenizer_config.json" ] || [ -s "$REFS/chat_template.jinja" ] || \
    { echo "1b: refs fetch FAILED for $UPSTREAM — a declared-but-unfetchable upstream stops the card; --no-upstream is a decision, never a fallback" >&2; exit 1; }
  RTOK="$( [ -s "$REFS/tokenizer_config.json" ] && sha256sum "$REFS/tokenizer_config.json" | awk '{print $1}' || true )"
  RJIN="$( [ -s "$REFS/chat_template.jinja" ] && sha256sum "$REFS/chat_template.jinja" | awk '{print $1}' || true )"
  FG+=(--refs "$REFS" --upstream "$UPSTREAM")
  UPGIT="$UPSTREAM"
fi
rc=0
OVERRIDDEN=0; EXCBIND=""
python3 "${FG[@]}" --out "$GOUT" >/dev/null || rc=$?
# the file's own origin claim, from the tool's evidence print, for the human
# — attacker-writable, informs only, never decides (check-5 cross-print)
jq -r '"1b: file self-claim (never trusted): " + ((.checks.file_claim // {}) | tostring)' "$GOUT" 2>/dev/null || true
# rc for THIS fixed invocation: 0 pass, 1 fail, 2 review (usage errors are
# unreachable here; anything else hits the crash branch and stops)
case "$rc" in
  0) if [ "$NO_UPSTREAM" = 1 ]; then RESULT="no-upstream"; else RESULT="pass"; fi ;;
  2) if [ -n "$GATE_EXC" ]; then
   # grammar already enforced at arg-parse time (non-blank SUB :: non-blank WHY)
   SUB="${GATE_EXC%%::*}"; WHY="${GATE_EXC#*::}"
       MATCHES="$(jq -r --arg s "$SUB" '.flags[]? | select(contains($s))' "$GOUT" | wc -l)"
       [ "$MATCHES" = "1" ] || { echo "1b: exception substring '$SUB' matches $MATCHES of the CURRENT flags — an exception must bind to exactly the one flag the operator reviewed; card stops." >&2
         jq -r '.flags[]? | "  - " + .' "$GOUT" || true; exit 1; }
       if [ "$NO_UPSTREAM" = 1 ]; then RESULT="no-upstream"; else RESULT="pass-with-exception"; fi
       OVERRIDDEN=1; EXCBIND="$(printf '%s' "$GATE_EXC")"
       echo "1b: REVIEW overridden — bound to flag containing '$SUB'; decision: $WHY"
     else
       echo "1b: REVIEW — the gate flags it, the operator decides. Current flags:"
       jq -r '.flags[]? | "  - " + .' "$GOUT" || true
       echo "Re-run with --gate-exception \"<substring of ONE flag> :: <why>\" or fix the card." >&2
       exit 1
     fi ;;
  1) RESULT="fail" ;;
  *) echo "1b: gate tool crashed (rc=$rc) — fail-closed, card stops" >&2; exit 1 ;;
esac
if [ "$RESULT" = fail ]; then
  echo "1b: FAIL — evidence $GOUT:"
  jq -r '.reason?, (.flags[]? | "  - " + .)' "$GOUT" >&2 || true
  exit 1
fi
TS="$(jq -r '.template_sha256 // ""' "$GOUT" 2>/dev/null || true)"
jq -nc --arg c "$CARD" --arg f "$FILE" --arg up "$UPGIT" --arg res "$RESULT" --arg exc "$EXCBIND" \
   --arg ov "$OVERRIDDEN" --arg rt "$RTOK" --arg rj "$RJIN" --arg ts "$TS" \
   --arg ev "logs/1b-file-gate-$CARD.json" \
   '{kind:"file-gate",card:$c,file:$f,
     upstream:(if $up=="" then "none (explicit --no-upstream)" else $up end),
     ref_hashes:{tokenizer_config:(if $rt=="" then null else $rt end),
                 chat_template_jinja:(if $rj=="" then null else $rj end)},
     template_sha256:(if $ts=="" then null else $ts end),
     result:$res,
     exception:(if ($ov=="1" and $exc!="") then $exc else null end),
     evidence:$ev,
     verified_at:(now|strftime("%Y-%m-%dT%H:%MZ")),
     method:"tools/gguf-file-gate.py: magic bytes, exact envelope, template byte-equality vs operator-pinned upstream + always-on HARD/SOFT classifier, control-token set (stdlib, deterministic)",
     source_note:"upstream pin is an operator argument; the file self-claim is printed in evidence, never trusted"}' >> "$R/catalog.jsonl"
echo "1b: catalog entry appended: file-gate result=$RESULT"
