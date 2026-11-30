#!/usr/bin/env bash
# secret-gate.sh — value scanner for a public repo (public by default, private by rule).
# Scans tracked files (or args) for credential-shaped VALUES and machine identifiers.
# Mechanism words (service.env, token, api key...) are fine; actual secrets, IPs,
# hostnames, long hex are not.
# Site-specific identifiers belong in UNTRACKED scripts/secret-gate.local (gitignore it):
#   one ERE pattern per line — the gate must never publish what it guards.
# Exemption: a line ending with 'secret-gate:ok (<reason>)' is skipped.
# Self-test after editing patterns: put a canary value in a temp file, run the
# gate on it, expect a HIT (0 hits may mean broken escaping, not a clean repo).
set -uo pipefail
PATTS=(
  'sha256:[0-9a-f]{12,}'
  '\b[0-9a-f]{40,}\b'
  '-----BEGIN [A-Z ]*PRIVATE KEY-----'
  '\b(ghp|github_pat|glpat|xox[abpsr]|sk-[A-Za-z0-9_-]{16,}|AKIA[0-9A-Z]{16})[0-9A-Za-z_-]*'
  '\b(10|172\.(1[6-9]|2[0-9]|3[01])|192\.168)\.([0-9]{1,3}\.){1,2}[0-9]{1,3}\b'
  '\b100\.([6-9][0-9]|1[0-1][0-9]|12[0-7])\.([0-9]{1,3}\.[0-9]{1,3})\b'
  '\bfd[0-9a-f]{2}:[0-9a-f:]+\b'
  '/home/[a-z0-9_-]+/'
  '\b[a-z0-9-]+\.tail[0-9a-f]+\.ts\.net\b'
  '\b(password|passwd|secret|apikey|api_key|token)[^=\n]{0,40}=\s*\S{8,}'
)
# Well-known documentation example addresses are values nobody's running:
SKIP='*10.0.2.2*|*127.0.0.1*|*0.0.0.0*|*255.255*'
if [ -f scripts/secret-gate.local ]; then
  while IFS= read -r lp; do [ -n "$lp" ] && PATTS+=("$lp"); done < scripts/secret-gate.local
fi
status=0
files=${@:-$(git ls-files)}
H="${HOME%/}"
for f in $files; do
  case "$f" in scripts/secret-gate.sh) continue;; esac
  [ -f "$f" ] || continue
  # fixed-string pass: the ACTUAL home of this machine, whatever its
  # layout (/var/home, /Users/..., /export/home...). Script text that
  # references "$HOME/..." literally never matches — only expanded paths do.
  if [ -n "$H" ]; then
    while IFS= read -r line; do
      content=${line#*:}
      case "$content" in *'secret-gate:ok'*) continue;; esac
      echo "HIT $f: fixed-string [\$HOME]"
      echo "     ${content:0:100}"
      status=1
    done < <(grep -Fn "$H" "$f" 2>/dev/null)
  fi
  for pat in "${PATTS[@]}"; do
    while IFS= read -r line; do
      content=${line#*:}; content=${content#*:}
      case "$content" in *'secret-gate:ok'*) continue;; esac
      case "$content" in $SKIP) continue;; esac
      echo "HIT $f: pattern [$pat]"
      echo "     ${content:0:100}"
      status=1
    done < <(grep -nP "$pat" "$f" 2>/dev/null)
  done
done
if [ $status -eq 0 ]; then echo "secret-gate: PASS ($(echo "$files" | wc -w) files)"; fi
exit $status
