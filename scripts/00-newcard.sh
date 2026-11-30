#!/usr/bin/env bash
# 00: run the whole card pipeline in sequence for a NEW model.
# usage: 00-newcard.sh <card-id> <hf-repo> <gguf-file> <commit-sha> [--interface native|text]
#        [--upstream <repo>@<sha> | --no-upstream] [--gate-exception <note>]
# Gates in order: weights (pinned+verified+cataloged) -> FILE GATE (content,
# THREAT-MODEL.md) -> cage re-probe ->
# serve -> preflight tool-call probe -> task01+task02 twins -> 06 pages ->
# 07 PDFs. The interface choice is the ONE operator decision this pipeline
# refuses to make silently: without --interface, 00 runs the preflight probe,
# prints the evidence, and stops. The file gate refuses similarly: a
# "review" verdict stops unless --gate-exception <note> records a human
# decision. Re-runnable: each gate skips work already
# recorded (catalog entry, existing verified weights).
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
CARD="${1:?card-id}"; REPO="${2:?hf-repo}"; FILE="${3:?gguf-file}"; SHA="${4:?commit-sha}"
IFACE=""
UPSTREAM=""
NO_UPSTREAM=0
GATE_EXC=""
shift 4 || true
while [ $# -gt 0 ]; do
  case "$1" in
    --interface) IFACE="$2"; shift 2 ;;
    --upstream) UPSTREAM="$2"; shift 2 ;;
    --no-upstream) NO_UPSTREAM=1; shift ;;
    --gate-exception) GATE_EXC="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
[ -z "$IFACE" ] || [ "$IFACE" = native ] || [ "$IFACE" = text ] || { echo "interface must be native|text" >&2; exit 1; }
export CARD MODEL_ID="$CARD" IFACE
P="${CARD}-"

MODELS="$HOME/.local/share/minimal-model-eval/models"

echo "== gate 1: weights ($REPO @ $SHA)"
if jq -e --arg c "$CARD" 'select(.kind=="model" and .card==$c)' "$R/catalog.jsonl" >/dev/null 2>&1; then
  echo "catalog entry for card '$CARD' exists; skipping download/verify"
else
  ENTRY="$(hf models ls "$REPO" --json -R --revision "$SHA" \
    | jq -c --arg f "$FILE" '[.[] | select(.path==$f)][0]')"
  OID="$(jq -r '.lfs.sha256 // .sha // .oid' <<<"$ENTRY")"; SIZE="$(jq -r '.lfs.size // .size' <<<"$ENTRY")"
  LICENSE="$(hf models info "$REPO" --json --expand tags \
    | jq -r '[.tags[]? | select(startswith("license:"))][0] // "unknown" | sub("license:";"")')"
  DEST="$MODELS/$FILE"
  if [ -f "$DEST" ]; then echo "weights present, verifying"; else
    echo "downloading $SIZE bytes via hf (slow step)…"
    hf download "$REPO" "$FILE" --revision "$SHA" --local-dir "$MODELS"
  fi
  GOT="$(sha256sum "$DEST" | awk '{print $1}')"
  [ "$GOT" = "$OID" ] || { echo "SHA256 MISMATCH want=$OID got=$GOT" >&2; exit 1; }
  jq -nc --arg c "$CARD" --arg name "$REPO" --arg f "$FILE" --arg s "$SHA" --argjson b "$SIZE" \
     --arg sha "$GOT" --arg lic "$LICENSE" '{kind:"model",card:$c,name:$name,file:$f,repo:$name,commit:$s,
     bytes:$b,sha256:$sha,license:$lic,verified_at:(now|strftime("%Y-%m-%dT%H:%MZ")),
     method:"curl over https from HF resolve URL at pinned commit; sha256 computed locally, matches HF LFS oid",
     source_note:"single named source (official org)"}' >> "$R/catalog.jsonl"
  echo "catalog entry appended"
fi

echo "== gate 1b: file gate (content of the pinned GGUF, THREAT-MODEL.md)"
if jq -e --arg c "$CARD" 'select(.kind=="file-gate" and .card==$c)' "$R/catalog.jsonl" >/dev/null 2>&1; then
  echo "file-gate entry for card '$CARD' exists; skipping"
else
  mkdir -p "$R/logs"
  GOUT="$R/logs/1b-file-gate-$CARD.json"
  FG=("$R/tools/gguf-file-gate.py" "$MODELS/$FILE")
  UPGIT=""; RTOK=""; RJIN=""
  if [ "$NO_UPSTREAM" = 1 ]; then
    echo "-- mode: --no-upstream: structural checks + classifier only; card records upstream:none (explicit --no-upstream) = lineage: unverified"
  else
    [ -n "$UPSTREAM" ] || { echo "gate 1b: need --upstream <repo>@<sha> OR explicit --no-upstream. Refusing to guess: the GGUF's own origin claim is attacker-writable." >&2; exit 1; }
    UP_REPO="${UPSTREAM%@*}"; UP_SHA="${UPSTREAM#*@}"
    [[ "$UP_SHA" =~ ^[0-9a-f]{7,40}$ ]] || { echo "gate 1b: --upstream sha must be a commit hash (hex 7-40), got '$UP_SHA' — branch names would silently drift the pin" >&2; exit 1; }
    [ -n "$UP_REPO" ] && [ "$UP_REPO" != "$UPSTREAM" ] || { echo "gate 1b: --upstream must be repo@sha" >&2; exit 1; }
    REFS="$HOME/.local/share/minimal-model-eval/refs/$UP_REPO@$UP_SHA"
    mkdir -p "$REFS"
    for F in tokenizer_config.json chat_template.jinja; do
      [ -s "$REFS/$F" ] || curl -sfL "https://huggingface.co/$UP_REPO/resolve/$UP_SHA/$F" -o "$REFS/$F" || rm -f "$REFS/$F"
    done
    [ -s "$REFS/tokenizer_config.json" ] || [ -s "$REFS/chat_template.jinja" ] || \
      { echo "gate 1b: refs fetch FAILED for $UPSTREAM — a declared-but-unfetchable upstream stops the card; --no-upstream is a decision, never a fallback" >&2; exit 1; }
    RTOK="$( [ -s "$REFS/tokenizer_config.json" ] && sha256sum "$REFS/tokenizer_config.json" | awk '{print $1}' || true )"
    RJIN="$( [ -s "$REFS/chat_template.jinja" ] && sha256sum "$REFS/chat_template.jinja" | awk '{print $1}' || true )"
    FG+=(--refs "$REFS" --upstream "$UPSTREAM")
    UPGIT="$UPSTREAM"
  fi
  rc=0
  OVERRIDDEN=0
  python3 "${FG[@]}" --out "$GOUT" >/dev/null || rc=$?
  # rc for THIS fixed invocation: 0 pass, 1 fail, 2 review (usage errors are
  # unreachable here; anything else hits the crash branch and stops)
  case "$rc" in
    0) if [ "$NO_UPSTREAM" = 1 ]; then RESULT="no-upstream"; else RESULT="pass"; fi ;;
    2) if [ -n "$GATE_EXC" ]; then
         if [ "$NO_UPSTREAM" = 1 ]; then RESULT="no-upstream"; else RESULT="pass-with-exception"; fi
         OVERRIDDEN=1
         echo "-- REVIEW verdict overridden by recorded human decision: $GATE_EXC"
       else
         echo "gate 1b: REVIEW — the gate flags it, the operator decides. Flags:"
         jq -r '.flags[]? | "  - " + .' "$GOUT" || true
         echo "Proceed with --gate-exception \"<who/what/why>\" (recorded on the card), or fix the card." >&2
         exit 1
       fi ;;
    1) RESULT="fail" ;;
    *) echo "gate 1b: gate tool crashed (rc=$rc) — fail-closed, card stops" >&2; exit 1 ;;
  esac
  if [ "$RESULT" = fail ]; then
    echo "gate 1b: FAIL — evidence $GOUT:"
    jq -r '.reason?, (.flags[]? | "  - " + .)' "$GOUT" | sed 's/^/  /' >&2 || true
    exit 1
  fi
  TS="$(jq -r '.template_sha256 // ""' "$GOUT" 2>/dev/null || true)"
  jq -nc --arg c "$CARD" --arg f "$FILE" --arg up "$UPGIT" --arg res "$RESULT" --arg exc "$GATE_EXC" \
     --argjson ov "$OVERRIDDEN" \
     --arg rt "$RTOK" --arg rj "$RJIN" --arg ts "$TS" --arg ev "logs/1b-file-gate-$CARD.json" \
     '{kind:"file-gate",card:$c,file:$f,
       upstream:(if $up=="" then "none (explicit --no-upstream)" else $up end),
       ref_hashes:{tokenizer_config:(if $rt=="" then null else $rt end),
                   chat_template_jinja:(if $rj=="" then null else $rj end)},
       template_sha256:(if $ts=="" then null else $ts end),
       result:$res,
       exception:(if ($ov==1 and $exc!="") then $exc else null end),
       evidence:$ev,
       verified_at:(now|strftime("%Y-%m-%dT%H:%MZ")),
       method:"tools/gguf-file-gate.py: magic bytes, exact envelope, template byte-equality vs operator-pinned upstream + always-on HARD/SOFT classifier, control-token set (stdlib, deterministic)",
       source_note:"upstream pin is an operator decision; the file self-claim is printed in evidence, never trusted"}' >> "$R/catalog.jsonl"
  echo "catalog entry appended: file-gate result=$RESULT"
fi

echo "== gate 2: cage alive + re-probed"
podman ps --format '{{.Names}}' | grep -qx squid || "$R/scripts/01-cage.sh"
"$R/scripts/04-probes.sh"   # rewrites logs/04-probes.txt (prior transcript in git)
grep -q 'TCP_DENIED' "$R/logs/access.log" || { echo "cage DENY evidence missing" >&2; exit 1; }

echo "== gate 3: serve ($FILE as model '$CARD')"
export GGUF="$FILE"
"$R/scripts/02-serve.sh"

echo "== gate 4: preflight tool-call probe"
"$R/scripts/03-preflight.sh"
if [ -z "$IFACE" ]; then
  echo
  echo "STOPS HERE ON PURPOSE: inspect the probe above (and $R/logs/03-preflight-response-$CARD.json)."
  echo "Re-run with --interface native|text to proceed; the choice belongs in the card tuple."
  exit 2
fi

echo "== gate 5: task twins (interface=$IFACE)"
cd "$R"
git add -A && git commit -qm "00-newcard($CARD): weights pinned+verified, cage re-probed, serving preflight — pre-run state" || true
for T in task01 task02; do
  if [ -f "$R/logs/rollout/$P$T.json" ] && [ -s "$R/logs/rollout/$P$T.json" ]; then
    echo "-- $T: rollout exists, run skipped (archive with -runN to repeat)"
    continue
  fi
  echo "-- $T"; "$R/scripts/05-task.sh" "$T"
  git add -A && git commit -qm "00-newcard($CARD): $T run artifacts" || true
done
for T in task01 task02; do "$R/scripts/06-report.sh" "$T" > /dev/null; done
"$R/scripts/07-pdf.sh"
git add -A && git commit -qm "00-newcard($CARD): report pages + PDFs" || true
echo "== done: results/spike-$CARD-task*.md and matching PDFs + comparison.{pdf,json}"
