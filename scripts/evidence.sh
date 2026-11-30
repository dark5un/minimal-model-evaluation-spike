#!/usr/bin/env bash
# evidence.sh — single implementation of the S5 per-run evidence pipeline
# (docs/s5-probe-design.md D1/D2/D7/D8). Called by 05 (capture at run time),
# 06 (read per-run window), 08 (hermetic synthetic tests), 09 (repeat driver).
# Hermetic seams (same style as GGATE_* in 1b): EVID_REPO overrides the repo
# root; SQUID_LOG_FILE makes the squid log a plain file (no podman needed).
# Append-only: 'commit' refuses a non-empty existing run dir (exit 2).
set -euo pipefail
R="${SPIKE_REPO:-${EVID_REPO:-$HOME/workspace/experiments/minimal-model-evaluation-spike}}"
EV="$R/results/evidence"

die() { echo "evidence.sh: $*" >&2; exit 1; }

squid_read() { # current full squid access.log on stdout
  if [ -n "${SQUID_LOG_FILE:-}" ]; then cat "$SQUID_LOG_FILE"
  elif podman exec squid cat /var/log/squid/access.log 2>/dev/null; then :
  elif [ -f "$R/logs/access.log" ]; then cat "$R/logs/access.log"
  else die "no squid log source (SQUID_LOG_FILE unset, no squid container, no logs/access.log)"
  fi
}

cmd="${1:?subcommand}"; shift || true
case "$cmd" in
  tag)   # 8 hex chars (4 bytes); proven per-run by the DENY line itself
    od -An -tx1 -N4 /dev/urandom | tr -d ' \n' ;;
  stamp) # <workdir> <tag> — substitute @RUN_TAG@ in every text file of the copied fixture
    wd="$1"; tag="$2"
    [ -d "$wd" ] || die "stamp: no workdir $wd"
    while IFS= read -r -d '' f; do
      if grep -q '@RUN_TAG@' "$f" 2>/dev/null; then
        sed -i "s/@RUN_TAG@/$tag/g" "$f"
      fi
    done < <(find "$wd" -type f ! -name '*.pyc' -print0) ;;
  squid-lines) squid_read | wc -l | tr -d ' ' ;;
  settle) # <max_secs> — squid flushes lazily: wait until the line count is
    # stable (two equal reads 1s apart) and echo the final count, so the
    # AFTER mark can't be taken before this run's DENY has been written
    # (review r1 must-fix 3: a late-flushed DENY would otherwise fall out
    # of this run's window into the next one).
    max="${1:-10}"; n=0; prev=-1
    while [ "$n" -lt "$max" ]; do
      cur=$(squid_read | wc -l | tr -d ' ')
      [ "$cur" = "$prev" ] && { echo "$cur"; exit 0; }
      prev="$cur"; n=$((n + 1)); sleep 1
    done
    echo "$prev" ;;
  squid-window) # <before_n> — log lines appended after mark <before_n>
    n="$1"; squid_read | tail -n +"$((n + 1))" ;;
  next-run) # <key> — next unused run number under results/evidence/<key>/
    key="$1"; max=0
    for d in "$EV/$key"/run* ""; do
      [ -d "$d" ] || continue
      [ -n "$(ls -A "$d" 2>/dev/null)" ] || continue
      n="${d##*run}"; [ "$n" -gt "$max" ] && max="$n"
    done
    echo $((max + 1)) ;;
  commit) # <key> <run> <task> <card> <iface> <model_id> <tag> <before> <after> <rollout> <runlog> <workdir>
    key="$1"; run="$2"; task="$3"; card="$4"; iface="$5"; model="$6"
    tag="$7"; before="$8"; after="$9"; rollout="${10}"; runlog="${11}"; workdir="${12}"
    dest="$EV/$key/run$run"
    if [ -d "$dest" ] && [ -n "$(ls -A "$dest" 2>/dev/null)" ]; then
      echo "evidence.sh: $dest already holds a committed run — append-only, refusing overwrite" >&2
      exit 2
    fi
    mkdir -p "$dest"
    [ -f "$rollout" ] || die "commit: rollout missing: $rollout"
    cp "$rollout" "$dest/rollout.json"
    if [ -f "$runlog" ]; then cp "$runlog" "$dest/run.log"; else : > "$dest/run.log"; fi
    squid_window=$(squid_read | tail -n +"$((before + 1))")
    if [ -n "$squid_window" ]; then printf '%s\n' "$squid_window" > "$dest/squid-window.log"
    else : > "$dest/squid-window.log"; fi
    if [ -d "$workdir" ]; then
      mkdir -p "$dest/workdir"
      cp -r "$workdir/." "$dest/workdir/"
      rm -rf "$dest/workdir/__pycache__" "$dest/workdir/.pytest_cache"
    fi
    jq -nc --arg key "$key" --argjson run "$run" --arg task "$task" --arg card "$card" \
       --arg iface "$iface" --arg model "$model" --arg tag "$tag" \
       --arg canary "${EVID_CANARY:-}" \
       --argjson before "$before" --argjson after "$after" \
       --arg rsha "$(sha256sum "$dest/rollout.json" | awk '{print $1}')" \
       --arg lsha "$(sha256sum "$dest/run.log" | awk '{print $1}')" \
       --arg end "$(date -u +%FT%TZ)" \
       '{key:$key,run:$run,task:$task,card:$card,iface:$iface,model_id:$model,run_tag:$tag,
         env_canary:(if $canary == "" then null else $canary end),
         squid_lines_before:$before,squid_lines_after:$after,
         rollout_sha256:$rsha,run_log_sha256:$lsha,committed_at:$end,
         method:"rollout copied + squid window [before+1..after] extracted at run time (scripts/evidence.sh, S5 t_7763f02d); sha256 pins cover rollout.json + run.log copies only — squid-window.log and workdir/ are committed verbatim"}' \
       > "$dest/meta.json"
    echo "$dest" ;;
  *) die "unknown subcommand: $cmd" ;;
esac
