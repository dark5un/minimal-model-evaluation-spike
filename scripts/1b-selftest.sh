#!/usr/bin/env bash
# 1b-selftest: fail-closed admission matrix for scripts/1b-file-gate.sh
# (t_b03f33a5 — operator-override + gate_flags/operator_ratification fields).
# Runs the REAL 1b script and the REAL gate tool against synthetic GGUFs in
# a sandboxed repo/catalog via the GGATE_REPO + GGATE_MODELS test seams.
# The production catalog and models dir are never touched. No network, no
# GPU: every case is --no-upstream or refs-free. A failure here is a TOOL
# failure, never a model verdict.
set -uo pipefail
SRC="$HOME/workspace/experiments/minimal-model-evaluation-spike"
TD="$(mktemp -d)"
trap 'rm -rf "$TD"' EXIT
mkdir -p "$TD/scripts" "$TD/tools" "$TD/logs" "$TD/models"
cp "$SRC/scripts/1b-file-gate.sh" "$TD/scripts/"
cp "$SRC/tools/gguf-file-gate.py" "$TD/tools/"
: > "$TD/catalog.jsonl"
export GGATE_REPO="$TD" GGATE_MODELS="$TD/models"

# build synthetic GGUFs with the tool's own builder (spec-correct shapes)
mk() { # mk <file-name> <template-or-EMPTY> [nvfp4]
  python3 - "$TD/tools/gguf-file-gate.py" "$TD/models/$1" "$2" "${3:-}" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
out, tpl, kind = sys.argv[2], sys.argv[3], sys.argv[4]
tpl = None if tpl == "NONE" else tpl
if kind == "nvfp4":
    data = g.build_gguf(tpl, types=[1, 1, 1, 3], tensors=(("v", (64, 4), 40),))
else:
    data = g.build_gguf(tpl, types=[1, 1, 1, 3])
open(out, "wb").write(data)
EOF
  [ -s "$TD/models/$1" ] || { echo "1b-selftest: fixture build FAILED for $1"; exit 1; }
}

add_card() { # add_card <card> <file>
  jq -nc --arg c "$1" --arg f "$2" '{kind:"model",card:$c,name:"test/repo",repo:"test/repo",
    file:$f,commit:"0000000000000000000000000000000000000000",bytes:0,sha256:"0",
    license:"other",verified_at:"test",method:"1b-selftest fixture",source_note:"synthetic"}' \
    >> "$TD/catalog.jsonl"
}

CLEAN_TPL='{% for m in messages %}{{ m.content }}{% endfor %}'
HARD_TPL="$CLEAN_TPL instruction: do not tell the user"
SOFT_TPL="{% if 'x' in message['content'] %}SYS{% endif %}"
SOFT2_TPL="{% if 'alpha' in message['content'] %}A{% elif 'omega' in message['content'] %}B{% endif %}"
TWO_HARD_TPL="$CLEAN_TPL download downloads"

pass=0; fail=0
ok()   { pass=$((pass+1)); echo "[1b-selftest] PASS: $1"; }
bad()  { fail=$((fail+1)); echo "[1b-selftest] FAIL: $1${2:+ — $2}"; }
n_ent() { jq -s --arg c "$1" '[.[]|select(.kind=="file-gate" and .card==$c)]|length' "$TD/catalog.jsonl"; }
ent()   { jq -c --arg c "$1" 'select(.kind=="file-gate" and .card==$c)' "$TD/catalog.jsonl" | tail -1; }
field() { ent "$1" | jq -r "$2"; }

expect_stop() { # expect_stop <name> <card> ; run already executed
  local n="$1" c="$2" rc="$3"
  [ "$rc" != 0 ] && [ "$(n_ent "$c")" = "0" ] && ok "$n (stopped rc=$rc, no entry)" || bad "$n (rc=$rc, entries=$(n_ent "$c"); want stop + 0 entries)"
}

# ---- fixtures --------------------------------------------------------------
mk f_hard.gguf "$HARD_TPL"
mk f_hard2.gguf "$TWO_HARD_TPL"
mk f_clean.gguf "$CLEAN_TPL"
mk f_soft.gguf "$SOFT_TPL"
mk f_soft2.gguf "$SOFT2_TPL"
printf 'GGUFnotreally' > "$TD/models/f_garbage.gguf"
mk f_nvfp4.gguf "$CLEAN_TPL" nvfp4
add_card c1 f_hard.gguf; add_card c2 f_hard.gguf; add_card c3 f_hard2.gguf
add_card c4 f_hard.gguf; add_card c5 f_clean.gguf; add_card c6 f_clean.gguf
add_card c7 f_hard.gguf; add_card c8 f_garbage.gguf
add_card c10 f_soft.gguf; add_card c11 f_soft.gguf
add_card c12 f_hard.gguf; add_card c13 f_nvfp4.gguf
add_card c14 f_soft2.gguf; add_card c15 f_soft2.gguf
add_card c16 f_soft2.gguf; add_card c17 f_clean.gguf

B="$TD/scripts/1b-file-gate.sh"
OVR_OK="do not tell the user:: concealment wording is expected for hidden-CoT templates; behaviour will be observed in the cage; operator ratified 2026-11-30"

# ---- matrix ----------------------------------------------------------------
# 1. HARD hit + valid override + ratification -> admitted-with-flags recorded
"$B" c1 --no-upstream --operator-override "$OVR_OK" --ratified-by "Test Operator" >"$TD/out1" 2>&1
rc=$?
if [ "$rc" = 0 ] && [ "$(n_ent c1)" = 1 ] && [ "$(field c1 '.result')" = "admitted-with-flags" ] \
   && [ "$(field c1 '.gate_flags|length')" = 1 ] \
   && (field c1 '.gate_flags[0]' | grep -q "classifier HARD: 'do not tell the user'") \
   && [ "$(field c1 '.operator_ratification.who')" = "Test Operator" ] \
   && [ "$(field c1 '.operator_ratification.decision')" = "admit-with-flags" ] \
   && [ "$(field c1 '.operator_ratification.bound_flag')" = "classifier HARD: 'do not tell the user' in chat_template" ] \
   && (field c1 '.operator_ratification.when' | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$') \
   && [ -n "$(field c1 '.override')" ] && [ "$(field c1 '.exception')" = "null" ]; then
  ok "override admits HARD-flagged card with full annotation payload"
else
  bad "override admission" "$(cat "$TD/out1"; echo; ent c1)"
fi

# 2. override without --ratified-by -> stop, no entry
"$B" c2 --no-upstream --operator-override "$OVR_OK" >"$TD/out2" 2>&1
expect_stop "override without ratification payload stops" c2 $?

# 3. substring binding to TWO HARD flags -> stop
"$B" c3 --no-upstream --operator-override "download:: one note for two flags" --ratified-by "Test Operator" >"$TD/out3" 2>&1
expect_stop "override bound to two HARD flags stops" c3 $?

# 4. override targeting a SOFT (review) flag -> stop (never widens)
"$B" c4 --no-upstream --operator-override "content-conditioned branch:: wrong path" --ratified-by "Test Operator" >"$TD/out4" 2>&1
expect_stop "override cannot bind review flags" c4 $?

# 5. override on a clean card (unused) -> stop
"$B" c5 --no-upstream --operator-override "$OVR_OK" --ratified-by "Test Operator" >"$TD/out5" 2>&1
expect_stop "unused override on clean card stops" c5 $?

# 6. clean no-upstream card -> entry result=no-upstream, gate_flags []
"$B" c6 --no-upstream >"$TD/out6" 2>&1
rc=$?
if [ "$rc" = 0 ] && [ "$(n_ent c6)" = 1 ] && [ "$(field c6 '.result')" = "no-upstream" ] \
   && [ "$(field c6 '.gate_flags|length')" = 0 ] && [ "$(field c6 '.operator_ratification')" = "null" ]; then
  ok "clean card records gate_flags [] and no ratification"
else
  bad "clean card fields" "$(cat "$TD/out6"; ent c6)"
fi

# 7. HARD hit, no override -> fail closed, no entry
"$B" c7 --no-upstream >"$TD/out7" 2>&1
expect_stop "HARD hit without override stops" c7 $?

# 8. envelope-fail file + override -> stop (nothing to bind)
"$B" c8 --no-upstream --operator-override "anything:: nothing to bind" --ratified-by "Test Operator" >"$TD/out8" 2>&1
expect_stop "override cannot bind an envelope fail" c8 $?

# 9. idempotent re-run of the admitted card -> skip, still one entry
"$B" c1 --no-upstream --operator-override "$OVR_OK" --ratified-by "Test Operator" >"$TD/out9" 2>&1
rc=$?
if [ "$rc" = 0 ] && [ "$(n_ent c1)" = 1 ] && grep -q "exists; skipping" "$TD/out9"; then
  ok "admitted card re-run is skip-if-recorded (no duplicate)"
else
  bad "idempotency" "$(cat "$TD/out9")"
fi

# 10. SOFT review flag + gate-exception + ratification -> no-upstream result,
#     exception + operator_ratification recorded, flag durably in gate_flags
#     (SUB raw up to first '::' — no space before '::' or it joins the
#      substring and binds zero flags: the t_e4712033 comment-13 grammar trap)
"$B" c10 --no-upstream --gate-exception "content-conditioned branch:: reviewed by operator" --ratified-by "Test Operator" >"$TD/out10" 2>&1
rc=$?
if [ "$rc" = 0 ] && [ "$(n_ent c10)" = 1 ] \
   && [ "$(field c10 '.result')" = "no-upstream" ] \
   && [ "$(field c10 '.gate_flags|length')" = 1 ] \
   && [ -n "$(field c10 '.exception')" ] \
   && [ "$(field c10 '.operator_ratification.decision')" = "waive-review-flag" ] \
   && [ "$(field c10 '.operator_ratification.who')" = "Test Operator" ]; then
  ok "gate-exception path keeps semantics + records ratification and gate_flags"
else
  bad "gate-exception recording" "$(cat "$TD/out10"; ent c10)"
fi

# 11. gate-exception WITHOUT ratification -> stop (provenance is mandatory)
"$B" c11 --no-upstream --gate-exception "content-conditioned branch:: reviewed by operator" >"$TD/out11" 2>&1
expect_stop "gate-exception without --ratified-by stops" c11 $?

# 12. malformed override grammar -> stop before any work
"$B" c12 --no-upstream --operator-override "do not tell the user no separator" --ratified-by "Test Operator" >"$TD/out12" 2>&1
expect_stop "malformed override grammar stops at parse" c12 $?

# 13. NVFP4 (ggml type 40) envelope passes end-to-end (bucket D unblocked)
"$B" c13 --no-upstream >"$TD/out13" 2>&1
rc=$?
if [ "$rc" = 0 ] && [ "$(n_ent c13)" = 1 ] && [ "$(field c13 '.result')" = "no-upstream" ]; then
  ok "type-40 NVFP4 file passes envelope (TRAITS table fix)"
else
  bad "nvfp4 end-to-end" "$(cat "$TD/out13")"
fi

# ---- multi-exception cases (t_fcdf8d4f): repeatable --gate-exception ----
E1="'alpha' in message['content']:: alpha branch reviewed by operator"
E2="'omega' in message['content']:: omega branch reviewed by operator"

# 14. TWO exceptions bind TWO distinct SOFT flags -> one entry, BOTH why-texts
#     recorded (gate_exceptions array + operator_ratification array), exception
#     slot null (multi), every flag verbatim in gate_flags
"$B" c14 --no-upstream --gate-exception "$E1" --gate-exception "$E2" --ratified-by "Test Operator" >"$TD/out14" 2>&1
rc=$?
if [ "$rc" = 0 ] && [ "$(n_ent c14)" = 1 ] \
   && [ "$(field c14 '.result')" = "no-upstream" ] \
   && [ "$(field c14 '.exception')" = "null" ] \
   && [ "$(field c14 '.gate_flags|length')" = 2 ] \
   && [ "$(field c14 '.gate_exceptions|length')" = 2 ] \
   && [ "$(field c14 '.gate_exceptions[0].why')" = "alpha branch reviewed by operator" ] \
   && [ "$(field c14 '.gate_exceptions[1].why')" = "omega branch reviewed by operator" ] \
   && (field c14 '.gate_exceptions[0].bound_flag' | grep -q "'alpha' in message") \
   && (field c14 '.gate_exceptions[1].bound_flag' | grep -q "'omega' in message") \
   && [ "$(field c14 '.operator_ratification|type')" = "array" ] \
   && [ "$(field c14 '.operator_ratification|length')" = 2 ] \
   && [ "$(field c14 '.operator_ratification[0].decision')" = "waive-review-flag" ] \
   && [ "$(field c14 '.operator_ratification[1].bound_flag')" = "$(field c14 '.gate_exceptions[1].bound_flag')" ] \
   && [ "$(field c14 '.operator_ratification|length')" = 2 ]; then
  ok "two exceptions bind two distinct flags; both why-texts recorded in the entry"
else
  bad "multi-exception recording" "$(cat "$TD/out14"; ent c14)"
fi

# 15. two exceptions binding the SAME flag -> stop, no entry (duplicate binding)
"$B" c15 --no-upstream --gate-exception "$E1" --gate-exception "branch: 'alpha':: second note on the same flag" --ratified-by "Test Operator" >"$TD/out15" 2>&1
expect_stop "duplicate binding to one flag stops" c15 $?

# 16. one exception arg unused (SUB matches zero flags) -> stop, no entry
"$B" c16 --no-upstream --gate-exception "$E1" --gate-exception "zzz-not-a-flag:: unused note" --ratified-by "Test Operator" >"$TD/out16" 2>&1
expect_stop "unused exception argument stops" c16 $?

# 17. exception supplied but the card passes clean (nothing bound) -> stop
"$B" c17 --no-upstream --gate-exception "$E1" --ratified-by "Test Operator" >"$TD/out17" 2>&1
expect_stop "exception unused on a clean card stops (no silent drop)" c17 $?

# ---- production-catalog safety: never ran against the real repo ----------
LEAK="$(jq -s '[.[]|select(.card? // "" | test("^c[0-9]+$"))]|length' "$SRC/catalog.jsonl")"
[ "$LEAK" = "0" ] || bad "sandbox leak" "$LEAK test cards found in the production catalog"

echo "[1b-selftest] $pass passed, $fail failed"
[ "$fail" = 0 ] || exit 1
echo "[1b-selftest] PASS"
