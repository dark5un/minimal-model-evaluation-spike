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
# --amend-mode (t_6e99c204): APPEND-ONLY amendment of legacy file-gate rows
# that predate the gate_flags field (the muse/sharp-spark/spark shape: their
# second REVIEW flag lives only in the evidence JSON). Requirements, all
# fail-closed: exactly one file-gate entry for the card and NO amendment row
# yet (amendments emit once; duplicate stops); at least one --gate-exception
# and never an --operator-override; every exception must bind a CURRENT flag
# that the original row did NOT already waive, and every currently-unwaived
# flag must get exactly one binding (no partial amendments). The re-run must
# match the original row's identity — same upstream pin, same template_sha256,
# same ref_hashes — or it stops (drift since the original run belongs to a
# human, not an amendment). On success a NEW kind:"file-gate-amend" row is
# appended carrying gate_flags (ALL flags verbatim), already_waived (the
# original exception inputs), gate_exceptions + operator_ratification for the
# newly-bound flags, and amends:{line, line_sha256, result, evidence} linking
# the amended row; the original line is never edited. Skip-if-recorded still
# forbids a second kind:"file-gate" entry on the normal path.
# The GGUF's own origin claim is printed for the human; never trusted.
# Skip-if-recorded: an existing kind:"file-gate" entry for the card ends it.
set -euo pipefail
# GGATE_REPO/GGATE_MODELS are test seams used by scripts/1b-selftest.sh to
# point the gate at a sandboxed catalog + model dir; unset, behaviour is
# exactly the canonical repo. Never repoint them for production runs.
R="${GGATE_REPO:-$HOME/workspace/experiments/minimal-model-evaluation-spike}"
CARD="${1:?card-id}"; shift || true
UPSTREAM=""; NO_UPSTREAM=0; GATE_EXCS=(); OVR=""; RB=""; AMEND=0
while [ $# -gt 0 ]; do
  case "$1" in
    --upstream) UPSTREAM="$2"; shift 2 ;;
    --no-upstream) NO_UPSTREAM=1; shift ;;
    --gate-exception) GATE_EXCS+=("$2"); shift 2 ;;
    --operator-override) OVR="$2"; shift 2 ;;
    --ratified-by) RB="$2"; shift 2 ;;
    --amend-mode) AMEND=1; shift ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
if [ "$AMEND" = 1 ] && [ -n "$OVR" ]; then
  echo "1b: --amend-mode and --operator-override do not combine — amendments bind missing REVIEW-flag waivers only; HARD admissions go through the override path (fail-closed)" >&2
  exit 1
fi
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
AM_COUNT="$(jq -s --arg c "$CARD" '[.[]|select(.kind=="file-gate-amend" and .card==$c)]|length' "$R/catalog.jsonl")"
if [ "$AMEND" = 1 ]; then
  # amend path relaxes skip-if-recorded for the RE-RUN only; a legacy row
  # missing gate_flags becomes amendable, duplicates still stop everything.
  [ "$FG_COUNT" = "1" ] || { echo "1b: --amend-mode needs exactly one file-gate entry for card '$CARD' (found $FG_COUNT) — first-time cards take the normal path; duplicates are resolved by a human correction, never by an amendment" >&2; exit 1; }
  [ "$AM_COUNT" = "0" ] || { echo "1b: file-gate-amend entry for card '$CARD' already exists; amendments emit once (fail-closed; catalog stays append-only)" >&2; exit 1; }
  [ "${#GATE_EXCS[@]}" -gt 0 ] || { echo "1b: --amend-mode needs at least one --gate-exception — an amendment carrying no new waiver text records nothing; card stops (fail-closed)" >&2; exit 1; }
  FG_LINE="$(jq -s --arg c "$CARD" 'to_entries|map(select(.value.kind=="file-gate" and .value.card==$c))|.[0].key+1' "$R/catalog.jsonl")"
  FG_RAW="$(sed -n "${FG_LINE}p" "$R/catalog.jsonl")"
  # the amended row must be exactly one parseable JSON object (the jq -s
  # above proves that already); if sed ever hands back something that does
  # not re-parse, stop fail-closed rather than amend a malformed row.
  printf '%s\n' "$FG_RAW" | jq -e . >/dev/null 2>&1 || { echo "1b: file-gate line $FG_LINE for '$CARD' is not a single parseable JSON object — catalog shape drifted; stopping for a human correction" >&2; exit 1; }
  FG_LINE_SHA="$(printf '%s' "$FG_RAW" | sha256sum | awk '{print $1}')"
  ORIG_UPSTREAM="$(jq -r '.upstream // ""' <<<"$FG_RAW")"
  ORIG_TS="$(jq -r '.template_sha256 // ""' <<<"$FG_RAW")"
  ORIG_RT="$(jq -r '.ref_hashes.tokenizer_config // ""' <<<"$FG_RAW")"
  ORIG_RJ="$(jq -r '.ref_hashes.chat_template_jinja // ""' <<<"$FG_RAW")"
  ORIG_RESULT="$(jq -r '.result // ""' <<<"$FG_RAW")"
  ALREADY_EXC="$(jq -c '[(.exception // empty)] + ((.gate_exceptions // []) | map(.input))' <<<"$FG_RAW")"
else
  if [ "$FG_COUNT" = "1" ]; then
    echo "1b: file-gate entry for card '$CARD' exists; skipping"
    exit 0
  fi
fi
[ "$FG_COUNT" -le 1 ] || { echo "1b: $FG_COUNT file-gate entries for card '$CARD' — expected 0 (run) or 1 (done); duplicates are resolved by a human correction, never silently" >&2; exit 1; }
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
[ "$AMEND" = 1 ] && FG_ARGS+=(--amend-mode)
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
if [ "$AMEND" = 1 ]; then
  # ---- amendment specifics: identity cross-check + waiver-set arithmetic.
  # Every failure stops the card with NO row written (append-only, fail-closed).
  CUR_FLAGS="$(jq -c '.flags // []' "$GOUT")"
  EXP_UP="$UPGIT"; [ -z "$EXP_UP" ] && EXP_UP="none (explicit --no-upstream)"
  [ "$ORIG_UPSTREAM" = "$EXP_UP" ] || \
    { echo "1b: amend identity mismatch — original row upstream '$ORIG_UPSTREAM', this run '$EXP_UP'; drift since the recorded run belongs to a human correction, not an amendment (fail-closed)" >&2; exit 1; }
  TS_CUR="$(jq -r '.template_sha256 // ""' "$GOUT")"
  [ "$ORIG_TS" = "$TS_CUR" ] || \
    { echo "1b: amend identity mismatch — original row template_sha256 '$ORIG_TS', this run '$TS_CUR' (fail-closed)" >&2; exit 1; }
  [ "$ORIG_RT" = "$RTOK" ] && [ "$ORIG_RJ" = "$RJIN" ] || \
    { echo "1b: amend identity mismatch — ref hashes differ from the original row (tok '$ORIG_RT'->'$RTOK', jinja '$ORIG_RJ'->'$RJIN') (fail-closed)" >&2; exit 1; }
  # already waived by the ORIGINAL row: each stored exception input's SUB
  # (text before the first '::', same binding grammar) matched against the
  # CURRENT flag set.
  WAIVED="$(jq -cn --argjson flags "$CUR_FLAGS" --argjson inputs "$ALREADY_EXC" \
    '[ $inputs[]
       | (if test("::") then .[0:(index("::"))] else . end) as $sub
       | $flags[]
       | select((index($sub) // -1) >= 0) ] | unique')"
  # newly bound by THIS run (all applicable: the NBAD check above already
  # stopped the card if any binding was inert).
  BOUND="$(jq -c '[.gate_exceptions[] | select(.applicable == true) | .matched_flag] | unique' "$GOUT")"
  REWAIVE="$(jq -cn --argjson b "$BOUND" --argjson w "$WAIVED" \
    '[ $b[] as $x | select(($w | index($x)) != null) | $x ]')"
  MISSING="$(jq -cn --argjson f "$CUR_FLAGS" --argjson w "$WAIVED" \
    '[ $f[] as $x | select(($w | index($x)) == null) | $x ]')"
  NOTBOUND="$(jq -cn --argjson m "$MISSING" --argjson b "$BOUND" \
    '[ $m[] as $x | select(($b | index($x)) == null) | $x ]')"
  [ "$REWAIVE" = "[]" ] || \
    { echo "1b: amendment binding re-waives a flag the original entry already waived — amendments cover ONLY flags missing from that row (fail-closed):" >&2
      jq -r 'unique | .[] | "  - " + .' <<<"$REWAIVE"; exit 1; }
  [ "$NOTBOUND" = "[]" ] || \
    { echo "1b: amendment incomplete — every currently-unwaived flag must get exactly one exception binding (no partial amendments, fail-closed). Missing and unbound:" >&2
      jq -r 'unique | .[] | "  - " + .' <<<"$NOTBOUND"; exit 1; }
  jq -nc --arg c "$CARD" --arg f "$FILE" --arg up "$EXP_UP" \
     --argjson line "$FG_LINE" --arg lsha "$FG_LINE_SHA" --arg ores "$ORIG_RESULT" \
     --argjson flags "$CUR_FLAGS" --argjson already "$ALREADY_EXC" \
     --argjson gex "$EXCJSON" --argjson rat "$RAT" \
     --arg orel "logs/1b-file-gate-$CARD.json" \
     '{kind:"file-gate-amend",card:$c,file:$f,upstream:$up,
       amends:{line:$line,line_sha256:$lsha,result:$ores,evidence:$orel},
       reason:"the original file-gate row predates the gate_flags field: the review flags raised in that run live only in the evidence JSON, not on the row; this amendment puts every flag verbatim on the catalog and binds the operator waiver for each previously-unrecorded flag",
       gate_flags:$flags,
       already_waived:$already,
       gate_exceptions:$gex,
       operator_ratification:$rat,
       evidence:$orel,
       verified_at:(now|strftime("%Y-%m-%dT%H:%MZ")),
       method:("append-only amendment of catalog line "+($line|tostring)+" (line sha256 "+$lsha+"): tools/gguf-file-gate.py --amend-mode re-ran every check against the same pinned weights and cached refs; identity fields (upstream pin, template_sha256, ref_hashes) cross-checked equal to the original entry; the original line was never edited"),
       source_note:"amendments are new lines only — the catalog stays append-only; verdict semantics unchanged: a gate row records ADMISSION, never a pass/fail verdict; every flag stays verbatim in gate_flags to be quoted beside observed behaviour in the cage reports"}' >> "$R/catalog.jsonl"
  echo "1b: catalog AMENDMENT appended: file-gate-amend for '$CARD' (amends line $FG_LINE, sha256 ${FG_LINE_SHA:0:16}…); original row byte-identical"
  exit 0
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
