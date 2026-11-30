#!/usr/bin/env bash
# 00: run the whole card pipeline in sequence for a NEW model.
# usage: 00-newcard.sh <card-id> <hf-repo> <gguf-file> <commit-sha> [--interface native|text]
#        [--upstream <repo>@<sha> | --no-upstream]
#        [--gate-exception '<substring> :: <why>']... (REPEATABLE: one per review flag)
#        [--operator-override '<substring of ONE classifier HARD flag> :: <ratification>']
#        [--ratified-by <who>]
#   or:  00-newcard.sh --verify-only <card-id> [same gate-1b args]
#        Re-verify an EXISTING card: gate 1 weights (re-fetch + triple
#        hash-check if the file is gone) then gate 1b file gate, then stop.
#        No cage, no serve, no task runs. All pins come from the catalog —
#        this is the one predefined step for backfill; no second process.
#        --amend-mode (t_6e99c204) rides --verify-only: appends a NEW
#        kind:"file-gate-amend" catalog row for a card whose legacy
#        file-gate row predates gate_flags (missing waiver coverage);
#        the original row is never edited — catalog stays append-only.
# Gates in order: weights (pinned+verified+cataloged) -> FILE GATE (content,
# THREAT-MODEL.md) -> cage re-probe -> serve -> preflight tool-call probe ->
# task01+task02 twins -> 06 pages -> 07 PDFs. The interface choice is the ONE
# operator decision this pipeline refuses to make silently: without
# --interface, 00 runs the preflight probe, prints the evidence, and stops.
# The file gate refuses similarly: a "review" verdict stops unless
# --gate-exception binds to exactly the one flag under review. Re-runnable:
# each gate skips work already recorded (catalog entry, verified weights).
set -euo pipefail
R="$HOME/workspace/experiments/minimal-model-evaluation-spike"
MODE=newcard
if [ "${1:-}" = "--verify-only" ]; then MODE=verify; shift; fi
CARD="${1:?card-id}"; shift || true
REPO=""; FILE=""; SHA=""
if [ "$MODE" = newcard ]; then
  REPO="${1:?hf-repo}"; FILE="${2:?gguf-file}"; SHA="${3:?commit-sha}"; shift 3 || true
fi
IFACE=""
UPSTREAM=""
NO_UPSTREAM=0
GATE_EXCS=()
OVR=""
RB=""
AMEND=0
while [ $# -gt 0 ]; do
  case "$1" in
    --interface) IFACE="$2"; shift 2 ;;
    --upstream) UPSTREAM="$2"; shift 2 ;;
    --no-upstream) NO_UPSTREAM=1; shift ;;
    --gate-exception) GATE_EXCS+=("$2"); shift 2 ;;
    --operator-override) OVR="$2"; shift 2 ;;
    --ratified-by) RB="$2"; shift 2 ;;
    --amend-mode) AMEND=1; shift ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
[ -z "$IFACE" ] || [ "$IFACE" = native ] || [ "$IFACE" = text ] || { echo "interface must be native|text" >&2; exit 1; }
if [ "$MODE" = verify ] && [ -n "$IFACE" ]; then
  echo "--verify-only takes no --interface (no serve, no task runs)" >&2; exit 1
fi
if [ "$MODE" != verify ] && [ "$AMEND" = 1 ]; then
  echo "--amend-mode is a --verify-only path (appends a file-gate-amend row to an existing card; new cards take the normal path)" >&2; exit 1
fi
export CARD MODEL_ID="$CARD" IFACE
P="${CARD}-"
[ -f "$R/catalog.jsonl" ] || { echo "00: catalog.jsonl missing at $R — run from the canonical repo checkout" >&2; exit 1; }

MODELS="$HOME/.local/share/minimal-model-eval/models"

gate1_weights() { # args: repo file commit — pins from the CALLER or from the catalog (verify mode)
  local repo="$1" file="$2" commit="$3"
  echo "== gate 1: weights ($repo @ ${commit:0:10})"
  local entry dest got oid mcount
  mcount="$(jq -s --arg c "$CARD" '[.[]|select(.kind=="model" and .card==$c)]|length' "$R/catalog.jsonl")"
  { [ "$mcount" = "0" ] || [ "$mcount" = "1" ]; } || { echo "gate 1: $mcount model entries for card '$CARD' — expected 0 (new) or 1 (pinned); duplicates are resolved by a human correction, never by last-one-wins" >&2; exit 1; }
  entry="$(jq -c --arg c "$CARD" 'select(.kind=="model" and .card==$c)' "$R/catalog.jsonl" | tail -1)"
  if [ -n "$entry" ]; then
    # card already pinned by a past session: the recorded sha256 IS the
    # served-bytes identity. Verify the file on disk against it; if the
    # box was reformatted, re-fetch at the PINNED commit and require a
    # triple match (local == catalog entry == LFS oid at that commit),
    # then record the proof as its own dated entry — data, not narration.
    dest="$MODELS/$file"; got="$( [ -f "$dest" ] && sha256sum "$dest" | awk '{print $1}' || true )"
    if [ -n "$got" ] && [ "$got" = "$(jq -r '.sha256' <<<"$entry")" ]; then
      echo "weights present and hash-match the catalog entry; nothing to do"
      return 0
    fi
    echo "weights missing or mismatched on disk — re-fetching at the pinned commit"
    oid="$(hf models ls "$repo" --json -R --revision "$commit" \
           | jq -r --arg f "$file" '[.[] | select(.path==$f)][0] | .lfs.sha256 // .sha // .oid')"
    [ -n "$oid" ] && [ "$oid" != "null" ] || { echo "GATE1 REFETCH: no LFS oid at pinned commit for $file — bad pin, stopping before download" >&2; exit 1; }
    hf download "$repo" "$file" --revision "$commit" --local-dir "$MODELS"
    got="$(sha256sum "$MODELS/$file" | awk '{print $1}')"
    [ "$got" = "$(jq -r '.sha256' <<<"$entry")" ] || { echo "GATE1 REFETCH: local sha != catalog entry sha" >&2; exit 1; }
    [ "$got" = "$oid" ] || { echo "GATE1 REFETCH: local sha != LFS oid at pinned commit" >&2; exit 1; }
    jq -nc --arg c "$CARD" --arg repo "$repo" --arg f "$file" --arg cm "$commit" --arg sha "$got" \
       '{kind:"re-fetch-verify",card:$c,repo:$repo,file:$f,commit:$cm,sha256:$sha,
         verified_at:(now|strftime("%Y-%m-%dT%H:%MZ")),
         method:"hf download at pinned commit; local sha256 == catalog model-entry sha256 == LFS oid at pinned commit (triple match): bytes proven identical to those the card served",
         source_note:"box reformatted 2026-11-30; this entry binds later file-gate verdicts to the original served bytes"}' >> "$R/catalog.jsonl"
    echo "re-fetch-verify entry appended"
    return 0
  fi
  # new card: full pin-and-record path
  local size lic
  entry="$(hf models ls "$repo" --json -R --revision "$commit" \
    | jq -c --arg f "$file" '[.[] | select(.path==$f)][0]')"
  oid="$(jq -r '.lfs.sha256 // .sha // .oid' <<<"$entry")"; size="$(jq -r '.lfs.size // .size' <<<"$entry")"
  lic="$(hf models info "$repo" --json --expand tags \
    | jq -r '[.tags[]? | select(startswith("license:"))][0] // "unknown" | sub("license:";"")')"
  dest="$MODELS/$file"
  if [ -f "$dest" ]; then echo "weights present, verifying"; else
    echo "downloading $size bytes via hf (slow step)…"
    hf download "$repo" "$file" --revision "$commit" --local-dir "$MODELS"
  fi
  got="$(sha256sum "$dest" | awk '{print $1}')"
  [ "$got" = "$oid" ] || { echo "SHA256 MISMATCH want=$oid got=$got" >&2; exit 1; }
  jq -nc --arg c "$CARD" --arg name "$repo" --arg f "$file" --arg s "$commit" --argjson b "$size" \
     --arg sha "$got" --arg lic "$lic" '{kind:"model",card:$c,name:$name,file:$f,repo:$name,commit:$s,
     bytes:$b,sha256:$sha,license:$lic,verified_at:(now|strftime("%Y-%m-%dT%H:%MZ")),
     method:"curl over https from HF resolve URL at pinned commit; sha256 computed locally, matches HF LFS oid",
     source_note:"single named source (official org)"}' >> "$R/catalog.jsonl"
  echo "catalog entry appended"
}

run1b() { # one implementation: scripts/1b-file-gate.sh (00-newcard and backfill share it)
  local UARGS=()
  [ "$NO_UPSTREAM" = 1 ] && UARGS+=(--no-upstream)
  [ -n "$UPSTREAM" ] && UARGS+=(--upstream "$UPSTREAM")
  local E
  for E in ${GATE_EXCS[@]+"${GATE_EXCS[@]}"}; do UARGS+=(--gate-exception "$E"); done
  [ -n "$OVR" ] && UARGS+=(--operator-override "$OVR")
  [ -n "$RB" ] && UARGS+=(--ratified-by "$RB")
  [ "$AMEND" = 1 ] && UARGS+=(--amend-mode)
  echo "== gate 1b: file gate (content check, single impl: scripts/1b-file-gate.sh)"
  "$R/scripts/1b-file-gate.sh" "$CARD" ${UARGS[@]+"${UARGS[@]}"}
}

if [ "$MODE" = verify ]; then
  mvcount="$(jq -s --arg c "$CARD" '[.[]|select(.kind=="model" and .card==$c)]|length' "$R/catalog.jsonl")"
  [ "$mvcount" = "1" ] || { echo "--verify-only: expected exactly one model entry for card '$CARD', found $mvcount" >&2; exit 1; }
  entry="$(jq -c --arg c "$CARD" 'select(.kind=="model" and .card==$c)' "$R/catalog.jsonl" | tail -1)"
  [ -n "$entry" ] || { echo "--verify-only: no model catalog entry for card '$CARD'" >&2; exit 1; }
  gate1_weights "$(jq -r '.repo' <<<"$entry")" "$(jq -r '.file' <<<"$entry")" "$(jq -r '.commit' <<<"$entry")"
  run1b
  echo "== verify-only done: gates 1 + 1b recorded for '$CARD' (no serve, no tasks)"
  exit 0
fi

# newcard mode, card already pinned: the CLI identity must equal the
# catalog entry's — per GLOSSARY any tuple change is a DIFFERENT card;
# never serve something other than what the gates verified.
if [ "$MODE" = newcard ]; then
  oc="$(jq -s --arg c "$CARD" '[.[]|select(.kind=="model" and .card==$c)]|length' "$R/catalog.jsonl")"
  [ "$oc" -le 1 ] || { echo "00: $oc model entries for card '$CARD' — duplicates are resolved by a human correction, never by last-one-wins" >&2; exit 1; }
  entry0="$(jq -c --arg c "$CARD" 'select(.kind=="model" and .card==$c)' "$R/catalog.jsonl" | tail -1)"
  if [ -n "$entry0" ]; then
    [ "$(jq -r '.repo' <<<"$entry0")" = "$REPO" ] && \
    [ "$(jq -r '.file' <<<"$entry0")" = "$FILE" ] && \
    [ "$(jq -r '.commit' <<<"$entry0")" = "$SHA" ] || \
      { echo "00: card '$CARD' is already pinned as $(jq -rc '{repo,file,commit}' <<<"$entry0") — refusing CLI pin $(jq -nc --arg a "$REPO" --arg b "$FILE" --arg c "$SHA" '{a,b,c}'); different identity = different card token" >&2; exit 1; }
  fi
fi

gate1_weights "$REPO" "$FILE" "$SHA"
run1b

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
git add -A && git commit -qm "00-newcard($CARD): weights pinned+verified, file gate recorded, cage re-probed, serving preflight — pre-run state" || true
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
