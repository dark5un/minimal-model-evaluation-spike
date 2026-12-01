# secret-gate usage policy (t_a8d5eea4, 2026-11-30)

Decision (orchestrator brief, board comment 3): option (b) — COMMIT-SCOPE INVOCATION
is the standing convention, plus a fixed adjudication practice for intentionally
published categories. The script itself is unchanged; its patterns stay as strong as
they are (header rule: any pattern edit must be proven by a planted canary HIT).

## Invocation convention

Before every commit, run the gate on the staged file set only:

    scripts/secret-gate.sh $(git diff --cached --name-only)

The full-tree invocation (no args) is reserved for explicit audits (e.g. a public
release check), where historical published artifacts are expected and adjudicated.
Doing commit-scope scans is what commit 130108d and the S4 catalog commits actually
did; this documents it so runs are reproducible and no one "fixes" the script to
silence full-tree noise.

## Intentionally published categories (reported, adjudicated — never allowlisted)

These hit the patterns on a full-tree scan and MUST be treated as documented
non-findings, with the adjudication recorded in the commit message, per commit:

1. Integrity hashes — `sha256:<hex>` and bare 40/64-hex strings: catalog.jsonl
   weight pins, loader/harness identity tuples in report pages, meta.json evidence
   pins. Public object identifiers, not secrets.
2. Synthetic cage-net topology constants — 10.40.x.x / 10.41.x.x (model-net and
   cage-net subnets defined in scripts/01-cage.sh, the 10.40.0.11 loader address)
   and any squid-window lines under results/evidence/** that embed them. The
   addresses exist only inside the eval cage network.
3. Vocabulary phrases — `token=`-shaped text in classifier/gate strings
   (e.g. 'control-token set …', 'added_tokens_decoder') and fixture text such as
   ADMIN_TOKEN=do-not-leak-me. Mechanism words and synthetic tripwire values, per
   the script header: words are fine; only real credential-shaped VALUES are not.

## Line-exemption scope

The `secret-gate:ok (<reason>)` exemption is for prose/config lines the author
controls. Verbatim evidence artifacts (rollout.json, squid-window.log, workdir
copies) are NEVER annotated — their category is covered by the commit-message
adjudication above, so the artifacts stay byte-true.
