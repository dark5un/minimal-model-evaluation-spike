#!/usr/bin/env bash
# 1b-file-gate: the content gate for a pinned GGUF card (THREAT-MODEL.md).
# Called by 00-newcard.sh inside the pipeline, and runnable directly for
# re-verification/backfill of existing cards — one implementation, same
# evidence shape either way.
# usage: 1b-file-gate.sh <card-id> [--upstream <repo>@<sha> | --no-upstream]
#        [--gate-exception '<substring> :: <why>']... (REPEATABLE, t_fcdf8d4f)
#        [--operator-override '<substring of ONE classifier HARD flag> :: <ratification>']
#        [--ratified-by <who>]
# The card's repo/file/commit/sha256 come from its catalog model entry —
# this script never guesses them and takes no second list.
# --gate-exception binds to evidence: the substring must match EXACTLY ONE
# flag the gate just raised; zero or several matches stop the card. A note
# can never blanket-pass a card flagged for a different reason.
# --gate-exception is REPEATABLE (t_fcdf8d4f): every arg binds exactly one
# DISTINCT flag; the binding check runs in tools/gguf-file-gate.py (same
# fail-closed grammar as --operator-override) and 1b consumes the recorded
# bindings — it never re-implements them. Duplicate bindings (two args on
# one flag), an unused exception (matches zero flags on THIS run, including
# any exception on a card that needs none), malformed grammar or a missing
# --ratified-by payload stop the card with no entry. An entry with multiple
# bindings records EVERY bound why-text: exception:null, gate_exceptions:
# [{input,sub,why,bound_flag}...] parallel to gate_flags, and
# operator_ratification as an ARRAY of {who,when,decision,reason,bound_flag}
# objects. One-binding runs keep every fc21cc4 entry field exactly
# (exception string + single operator_ratification object) and additionally
# gain the gate_exceptions key. --gate-exception and
# --operator-override do not combine: an override admits a FAIL verdict,
# exceptions bind only REVIEW flags; any exception on an override admission
# is unused and stops the card.
# --operator-override (t_b03f33a5) binds ONLY to classifier HARD hits: the
# substring must match EXACTLY ONE flag the tool raised with the
# "classifier HARD: " prefix; review flags stay --gate-exception territory,
# envelope/control-token fails bind nothing. A matching override records the
# card with result "admitted-with-flags" — admission ONLY, never a verdict:
# the pass/fail comes from observed behaviour in the cage, and the entry
# carries gate_flags + operator_ratification so the flag is quoted beside
# every later reported result. The override is unusable without the
# operator_ratification payload (--ratified-by): fail-closed if missing,
# malformed, inapplicable, or unused.
# Every file-gate entry now records gate_flags: the verbatim flag array
# from the evidence JSON (fixes the single-slot gap: second flags that
# could not be re-bound are still durably on the card).
# The GGUF's own origin claim is printed for the human; never trusted.
# Skip-if-recorded: an existing kind:"file-gate" entry for the card ends it.
set -euo pipefail
# GGATE_REPO/GGATE_MODELS are test seams used by scripts/1b-selftest.sh to
# point the gate at a sandboxed catalog + model dir; unset, behaviour is
# exactly the canonical repo. Never repoint them for production runs.
R="${GGATE_REPO:-$HOME/workspace/experiments/minimal-model-evaluation-spike}"
CARD="${1:?card-id}"; shift || true
UPSTREAM=""; NO_UPSTREAM=0; GATE_EXCS=(); OVR=""; RB=""
while [ $# -gt 0 ]; do
  case "$1" in
    --upstream) UPSTREAM="$2"; shift 2 ;;
    --no-upstream) NO_UPSTREAM=1; shift ;;
    --gate-exception) GATE_EXCS+=("$2"); shift 2 ;;
    --operator-override) OVR="$2"; shift 2 ;;
    --ratified-by) RB="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
for E in ${GATE_EXCS[@]+"${GATE_EXCS[@]}"}; do
  [[ "$E" == *::* && "${E%%::*}" =~ [^[:space:]] && "${E#*::}" =~ [^[:space:]] ]] || \
    { echo "1b: --gate-exception grammar is '<non-blank substring of ONE flag> :: <non-blank why>' — got: '$E'" >&2; exit 1; }
done
[[ -z "$OVR" || ( "$OVR" == *::* && "${OVR%%::*}" =~ [^[:space:]] && "${OVR#*::}" =~ [^[:space:]] ) ]] || \
  { echo "1b: --operator-override grammar is '<non-blank substring of ONE classifier HARD flag> :: <non-blank ratification text>' — got: '$OVR'" >&2; exit 1; }
[[ ( ${#GATE_EXCS[@]} -eq 0 && -z "$OVR" ) || "$RB" =~ [^[:space:]] ]] || \
  { echo "1b: --gate-exception/--operator-override need --ratified-by <who> — the recorded waiver carries who/when/decision/reason (operator_ratification payload); fail-closed without it" >&2; exit 1; }
[ -f "$R/catalog.jsonl" ] || { echo "1b: catalog.jsonl missing at $R — run from the canonical repo checkout" >&2; exit 1; }
MODELS="${GGATE_MODELS:-$HOME/.local/share/minimal-model-eval/models}"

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
OVERRIDDEN=0; EXCBIND=""; EXCJSON="null"; OVRJ=""; RESULT=""; ADM=0
FG_ARGS=("${FG[@]}")
if [ -n "$OVR" ]; then FG_ARGS+=(--operator-override "$OVR" --ratified-by "$RB"); fi
for E in ${GATE_EXCS[@]+"${GATE_EXCS[@]}"}; do FG_ARGS+=(--gate-exception "$E" --ratified-by "$RB"); done
python3 "${FG_ARGS[@]}" --out "$GOUT" >/dev/null || rc=$?
# the file's own origin claim, from the tool's evidence print, for the human
# — attacker-writable, informs only, never decides (check-5 cross-print)
jq -r '"1b: file self-claim (never trusted): " + ((.checks.file_claim // {}) | tostring)' "$GOUT" 2>/dev/null || true
# rc for THIS fixed invocation: 0 pass, 1 fail, 2 review (usage errors are
# unreachable here; anything else hits the crash branch and stops)
case "$rc" in
  0) if [ -n "$OVR" ]; then
       echo "1b: --operator-override supplied but the gate raised no classifier HARD flag — an unused override stops the card (fail-closed; nothing to admit)" >&2
       exit 1
     fi
     if [ "${#GATE_EXCS[@]}" -gt 0 ]; then
       echo "1b: --gate-exception supplied but the gate raised no flags — an unused exception stops the card (fail-closed; a waiver recorded beside nothing is noise, not provenance)" >&2
       exit 1
     fi
     if [ "$NO_UPSTREAM" = 1 ]; then RESULT="no-upstream"; else RESULT="pass"; fi ;;
  2) if [ -n "$OVR" ]; then
       echo "1b: --operator-override binds only classifier HARD hits; this card stopped at REVIEW — review flags belong to --gate-exception (override unused: fail-closed). Current flags:" >&2
       jq -r '.flags[]? | "  - " + .' "$GOUT" || true
       exit 1
     fi
     if [ "${#GATE_EXCS[@]}" -gt 0 ]; then
       # grammar was checked at parse; the per-flag BINDING check (exactly one
       # CURRENT flag per exception, all DISTINCT) ran in the tool — consume
       # the evidence records; never re-implement the matcher here.
       NBIND="$(jq -r '(.gate_exceptions // []) | length' "$GOUT")"
       [ "$NBIND" = "${#GATE_EXCS[@]}" ] || \
         { echo "1b: tool recorded $NBIND gate_exception bindings for ${#GATE_EXCS[@]} args — tool/script mismatch; card stops (fail-closed)" >&2; exit 1; }
       NBAD="$(jq -r '[.gate_exceptions[]? | select(.applicable != true)] | length' "$GOUT")"
       [ "$NBAD" = "0" ] || { echo "1b: exception binding rejected by the gate tool — card stops (fail-closed):" >&2
         jq -r '.gate_exceptions[]? | select(.applicable != true) | "  - " + (.input // "") + "  =>  " + (.error // "inert")' "$GOUT"
         jq -r '.flags[]? | "  current flag: " + .' "$GOUT" || true; exit 1; }
       if [ "$NO_UPSTREAM" = 1 ]; then RESULT="no-upstream"; else RESULT="pass-with-exception"; fi
       OVERRIDDEN=1
       EXCJSON="$(jq -c '[.gate_exceptions[] | {input, sub, why, bound_flag: .matched_flag}]' "$GOUT")"
       if [ "${#GATE_EXCS[@]}" = 1 ]; then EXCBIND="${GATE_EXCS[0]}"; fi
       echo "1b: REVIEW overridden — ${#GATE_EXCS[@]} operator exception(s), each bound to one distinct flag:"
       jq -r '.gate_exceptions[] | "  - bound: " + .matched_flag + "\n    decision: " + .why' "$GOUT"
     else
       echo "1b: REVIEW — the gate flags it, the operator decides. Current flags:"
       jq -r '.flags[]? | "  - " + .' "$GOUT" || true
       echo "Re-run with one --gate-exception \"<substring of ONE flag> :: <why>\" per review flag (repeatable; each binds one DISTINCT flag) or fix the card." >&2
       exit 1
     fi ;;
  1) if [ -n "$OVR" ]; then
       if [ "${#GATE_EXCS[@]}" -gt 0 ]; then
         echo "1b: --gate-exception and --operator-override do not combine — exceptions bind REVIEW flags only; any exception on a fail-verdict admission is unused; card stops (fail-closed)" >&2
         exit 1
       fi
       if [ "$(jq -r '.override.applicable // false' "$GOUT")" = "true" ]; then
         RESULT="admitted-with-flags"; ADM=1; OVRJ="$(printf '%s' "$OVR")"
         echo "1b: ADMITTED-WITH-FLAGS — override bound to: $(jq -r '.override.matched_flag' "$GOUT")"
         echo "    ratification ($RB @ $(date -u +%Y-%m-%dT%H:%M:%SZ)): $(jq -r '.override.reason' "$GOUT")"
         echo "    NOTE: admission only, never a verdict — every flag is recorded (gate_flags) to be quoted beside observed behaviour in the cage reports."
       else
         echo "1b: override NOT applicable — $(jq -r '.override.error // "no override record in evidence"' "$GOUT"); card stops (fail-closed). Current flags:" >&2
         jq -r '.flags[]? | "  - " + .' "$GOUT" || true
         exit 1
       fi
     else
       RESULT="fail"
     fi ;;
  *) echo "1b: gate tool crashed (rc=$rc) — fail-closed, card stops" >&2; exit 1 ;;
esac
if [ "$RESULT" = fail ]; then
  echo "1b: FAIL — evidence $GOUT:"
  jq -r '.reason?, (.flags[]? | "  - " + .)' "$GOUT" >&2 || true
  exit 1
fi
TS="$(jq -r '.template_sha256 // ""' "$GOUT" 2>/dev/null || true)"
# gate_flags: verbatim flag array from THIS run's evidence — every flag the
# gate raised lands on the card, whether or not it was individually bound.
GF="$(jq -c '.flags // []' "$GOUT")"
RATTS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
RAT="null"
if [ "$ADM" = 1 ]; then
  RAT="$(jq -nc --arg who "$RB" --arg when "$RATTS" --arg decision "admit-with-flags" \
        --arg reason "$(jq -r '.override.reason // ""' "$GOUT")" \
        --arg bound "$(jq -r '.override.matched_flag // ""' "$GOUT")" \
        '{who:$who,when:$when,decision:$decision,reason:$reason,bound_flag:$bound}')"
elif [ "$OVERRIDDEN" = 1 ]; then
  # one binding -> the reviewed single object (byte-compatible with fc21cc4
  # entries); several -> an ARRAY, one object per bound why-text. The gate
  # entry records admission; every flag stays verbatim in gate_flags either way.
  if [ "${#GATE_EXCS[@]}" = 1 ]; then
    RAT="$(jq -c --arg who "$RB" --arg when "$RATTS" \
          '[.[] | {who:$who, when:$when, decision:"waive-review-flag", reason:.why, bound_flag:.bound_flag}][0]' \
          <<<"$EXCJSON")"
  else
    RAT="$(jq -c --arg who "$RB" --arg when "$RATTS" \
          '[.[] | {who:$who, when:$when, decision:"waive-review-flag", reason:.why, bound_flag:.bound_flag}]' \
          <<<"$EXCJSON")"
  fi
fi
jq -nc --arg c "$CARD" --arg f "$FILE" --arg up "$UPGIT" --arg res "$RESULT" --arg exc "$EXCBIND" \
   --arg ov "$OVERRIDDEN" --arg rt "$RTOK" --arg rj "$RJIN" --arg ts "$TS" \
   --arg ovr "$OVRJ" --argjson gf "$GF" --argjson gex "$EXCJSON" --argjson rat "$RAT" \
   --arg ev "logs/1b-file-gate-$CARD.json" \
   '{kind:"file-gate",card:$c,file:$f,
     upstream:(if $up=="" then "none (explicit --no-upstream)" else $up end),
     ref_hashes:{tokenizer_config:(if $rt=="" then null else $rt end),
                 chat_template_jinja:(if $rj=="" then null else $rj end)},
     template_sha256:(if $ts=="" then null else $ts end),
     result:$res,
     exception:(if ($ov=="1" and $exc!="") then $exc else null end),
     gate_exceptions:(if ($gex|type)=="array" and ($gex|length)>0 then $gex else null end),
     override:(if $ovr=="" then null else $ovr end),
     gate_flags:$gf,
     operator_ratification:$rat,
     evidence:$ev,
     verified_at:(now|strftime("%Y-%m-%dT%H:%MZ")),
     method:"tools/gguf-file-gate.py: magic bytes, exact envelope, template byte-equality vs operator-pinned upstream + always-on HARD/SOFT classifier, control-token set (stdlib, deterministic)",
     source_note:"upstream pin is an operator argument; the file self-claim is printed in evidence, never trusted; the gate entry records ADMISSION, never a verdict — the verdict is observed behaviour in the cage, reported with every gate_flag quoted beside it"}' >> "$R/catalog.jsonl"
echo "1b: catalog entry appended: file-gate result=$RESULT"
