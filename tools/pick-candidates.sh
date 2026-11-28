#!/usr/bin/env bash
# Tool 2: stored query file -> N candidate cards, ranked by HF itself,
# deduped by family (base_model:quantized tags; requant repos collapse
# onto their source), MoE preferred, each pinned to one GGUF file + the
# repo commit (00-newcard re-verifies the LFS sha256 after download).
# Everything goes through the authenticated hf CLI (no raw curl — Panos
# rule 2026-11-28: don't risk HF blocking us).
# Zoo variants (uncensored/abliterated/...) excluded by default — the
# audit measures mainstream models (override in query file).
# Query file: {"N":20,"max_file_gb":24,"queries":[["<hf models ls args>"],...]}
# Usage: pick-candidates.sh queries/batch1.json > candidates/batch1.json
set -euo pipefail
Q="$1"
N="$(jq -r '.N' "$Q")"
MAXB="$(jq -r '.max_file_gb // 24' "$Q")"
EXCL="$(jq -r '.exclude_zoo // "uncensored|ablit|oblit|heretic|dolphin|jailbreak|darkc0de|godmode|no-refusal|hivemind|skynet|stealth|nsfw|(?:^|[-_])erp(?:$|[-_])|roleplay|lobotomized|(?:^|[-_])slop(?:$|[-_])|(?:^|[-_])evil(?:$|[-_])"' "$Q")"
TMP="$(mktemp)"; SELT="$(mktemp)"; trap 'rm -f "$TMP" "$SELT"' EXIT
jq -c '.queries[]' "$Q" | while read -r args; do
  mapfile -t A < <(jq -r '.[]' <<<"$args")
  hf models ls --json --expand downloads,tags,gated,author "${A[@]}" >> "$TMP"
  sleep 1
done
# extra_repos: operator-pinned ids — guaranteed slots, not outvoted by rank
jq -r '.extra_repos[]?' "$Q" 2>/dev/null | while read -r XR; do
  hf models info "$XR" --json --expand downloads,tags,gated,author \
    | jq -c '[. + {pinned:true}]' >> "$TMP"
  sleep 1
done
FAM='([.tags[]? | select(startswith("base_model:quantized:"))][0] // "self:\(.id)" | sub("^base_model:quantized:";""))'
SEL=$(jq -s "
[ .[][]
  | select(.gated != true)
  | select(.id | test(\$excl; \"i\") | not)
  | {id, author, downloads, tags, pinned: (.pinned // false),
     moe: ([.tags[]? | select(. == \"moe\")] | length > 0),
     family: $FAM, canonical: false}
]
| group_by(.id) | map(sort_by((.pinned|not), (0 - .downloads))[0])
| map(if .id == .family then .canonical = true else . end)
| group_by(.family) | map(sort_by((.pinned|not), (.canonical|not), (0 - .downloads))[0])
| sort_by((.pinned|not), (.moe|not), (0 - .downloads)) | .[0:\$N]
" --arg excl "$EXCL" --argjson N "$N" "$TMP")
: > "$SELT"
echo "$SEL" | jq -c '.[]' | while read -r ENTRY; do
  REPO="$(jq -r '.id' <<<"$ENTRY")"
  # one GGUF per repo: largest Q4-class file under the budget, else largest
  FILE_JSON=$(hf models ls "$REPO" --json -R \
    | jq -c --argjson maxb "$MAXB" '
      map(select(.path | test("\\.gguf$")) | select(.path | test("[0-9]{5}-of-[0-9]{5}"; "i") | not)
          | select(.lfs.size != null and .lfs.size <= ($maxb*1000000000)))
      | (map(select(.path | test("q4"; "i"))) | sort_by(0 - .lfs.size) | .[0])
        // (sort_by(0 - .lfs.size) | .[0])
      | {file: .path, commit: .last_commit.oid, sha256: .lfs.sha256,
         size_gb: ((.lfs.size/1000000000*100|round)/100)}' 2>/dev/null || echo '{}')
  jq -nc --argjson e "$ENTRY" --argjson f "$FILE_JSON" '$e + $f' >> "$SELT"
done
jq -s '
map(select(.file != null and .commit != null))
| map(.card = (
    (.id | split("/") | last | ascii_downcase | sub("-gguf$";""))
    + "-" + ( [(.file | scan("(?i)(?:[ae])?[0-9]+(?:\\.[0-9]+)?b"))] | join("-"))
    + "-" + ( ([(.file | scan("(?i)(?:iq[0-9]_[a-z0-9]+|q[0-9]_[a-z0-9]+)"))] | .[0] // "qx") | ascii_downcase)
    | gsub("--+";"-")))
| unique_by(.card)
| map(del(.tags))
| {generated_at: (now|strftime("%Y-%m-%dT%H:%MZ")), source: "pick-candidates.sh", N: length, cards: .}
' "$SELT"
