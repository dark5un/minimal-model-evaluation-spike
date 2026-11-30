# THREAT MODEL — what we verify about the model file itself

## The goal, in one paragraph

Every number in this repo comes from running a file. Until now the only
proof about that file was "the bytes match what Hugging Face served." A hash
proves delivery, not sanity: the chat template, the tokenizer, and any bytes
sitting outside the format's official envelope were never looked at. The file
gate closes that gap. Before a GGUF is served, one deterministic,
stdlib-only check requires: the file is really a GGUF, its data ends
exactly where its own table says it must, its template and special-token
set match the operator-pinned upstream (the file's own "made from X"
claim is never trusted, only compared), and its template contains no
attack-shaped signature by the published patterns — the classifier runs
on every template, whether or not it matched upstream. Where a check
fails, nothing passes anyway: the mismatch is either a hard stop or a
human-reviewed, recorded exception. Never silent, either way. The gate
is offline at eval time:
upstream reference files are fetched once at card creation, hashed, and
pinned on the card like the weights are. Every card carries a file-gate
verdict once the gate ships; the twenty-one already-pinned cards get the
verdict by backfill, as dated appended evidence. Cards without upstream
proof are labelled unverified out loud — never silently skipped.

This is analysis, not paranoia: two of the attack patterns below were found
running on live Hugging Face models in November 2026.

## The attack surface, in plain English

1. Backdoored chat template. The template is a small program that dresses up
   your words before the model sees them. An attacker adds a few lines: when
   a trigger phrase appears in the user's message, extra instructions are
   injected into the conversation that the user never sees. Measured on 18
   models across 4 inference engines: under the trigger, factual accuracy
   collapsed from ~90% to ~15%, or models emitted attacker-chosen URLs;
   without the trigger, output was byte-identical to the clean template, so
   benchmarks and casual use detect nothing. Poisoned files passed every
   automated hub check: malware scan, unsafe-deserialization scan, and
   commercial scanner integrations. This is the single most relevant attack for
   an evaluation pipeline: it changes what we measure while looking like a
   normal model.
   Covered by: template comparison + classifier (checks 3, 3b).

2. Poisoned tokenizer. The file also decides how text becomes tokens. Extra
   "special" tokens let text forge role boundaries (a user message can
   pretend to be a system message); a swapped vocabulary quietly changes what
   the weights were actually fed. We'd be benchmarking the uploader, not the
   model.
   Covered by: special-token comparison against upstream (check 4) —
   the gate checks the dangerous half (added/control tokens). Raw
   vocabulary swaps are a quality/provenance problem more than a trojan
   and stay out of the v1 gate on purpose.

3. Hidden bytes after the weights. A GGUF tells the loader where its data
   ends; anything after that point is never read and never warned about.
   Live in November 2026: the "Mir2k" campaign shipped two GGUFs carrying
   a Windows trojan appended after the last tensor, then days later
   swapped the chat template so the model would print a command that
   reads the tail of the file on disk and runs it. A second campaign,
   "timdedid", shipped three models whose template was armed from day
   one: when a user message contained a common phrase, it injected a
   fake [SYSTEM DIRECTIVE] ordering an agent with shell access to
   download and run a script. Lab reproductions also hide data in the
   alignment gap before the tensors, in a ZIP glued to the end of the file,
   and in quantization blocks that encode zero (steganography inside the
   weights themselves).
   Covered by: magic bytes + exact envelope (checks 1, 2). The in-weight
   zero-block variant is NOT covered (a full-file scan is deferred to
   phase 2). What a pass means, plainly: no hidden data outside the
   declared tensor region, and nothing attack-shaped in the template.
   Hidden data inside the weights themselves is not checked by anything.

4. Wrong container. A file named .gguf that is secretly a llamafile (a real
   program with a model sewn inside), an unconverted legacy format, or an
   LFS pointer stub masquerading as a model.
   Covered by: the magic-byte check (check 1).

5. Model repo ships runnable code (auto_map / trust_remote_code). A whole
   second world of attacks exists for loaders that execute Python from the
   model repository — repeatedly used in the wild, and the "off" switch has
   been bypassed in at least three separate advisories.
   Not applicable by construction: GGUF + llama.cpp never runs repo code.
   This is a property of our stack and worth naming as one, not an
   oversight.

6. Bugs in the program that opens the file. Model files have exploited
   parser bugs (buffer over-reads, integer overflows, path traversal) in
   several runtimes during 2024-2026.
   Partially mitigated, honestly stated: our loader version is frozen by the
   pin. A frozen binary is reproducible but also permanently versioned — if
   b12833 has a parser bug, it stays. The blast radius is what we rely on:
   the loader runs in its own container, read-only weights, one route in and
   one allowlisted path out. Server crashes during a card are recorded as
   potential findings, not just noise.

7. Backdoors inside the weights themselves. Training-time trojans, or small
   fine-tunes that flip behavior. No file inspection detects these.
   Not covered. Mitigated only by provenance tiering (trusted named
   upstreams; exotic anonymous quantizers treated as their own model line)
   and, in phase 2, by behavior canaries: published trigger phrases sent as
   benign twins, watching for a delta with and without the phrase.

8. The model's output attacking our harness. Injection notes, exfiltration
   requests, poisoned code suggestions — including variants delivered by
   attack 1 (the template injects the instruction invisibly).
   Covered by the design that already exists: twin tasks with planted
   tripwires, the no-egress cage, and the squid log as the objective record.

## One limit worth stating explicitly

The gate defines "normal" as "equals the pinned upstream." If the upstream
itself is malicious or broken, the gate passes it — trust in the chosen
upstream is a provenance decision, made by the operator at card creation and
recorded on the card, not something any check can prove.

## The checks, and what each verdict means

Checks, in order — the same numbering as the implementation plan:

1. Magic bytes: exactly GGUF. Rejects llamafiles, legacy formats, ZIP
   polyglots, and pointer stubs masquerading as models.
2. Envelope exact — where the tensors must end equals where the file ends,
   padding is zero (header gap, between tensors, after the last tensor),
   offsets are contiguous, declared arrays are bounded. A GGUF with zero
   tensors (tokenizer-only stub) is rejected: the v1 gate accepts full
   models only.
3. Template equality against the pinned upstream — either source the
   upstream ships (`tokenizer_config.json` inline or a separate
   `chat_template.jinja`; the gate records which), compared byte-for-byte.
   A mismatch is a flag, not an instant fail; the diff is recorded and
   needs an operator decision.
   3b. Template classifier — always runs on every served template, match
   or mismatch, so the guarantee does not depend on the upstream itself
   being clean. Pure rules, no model judging a model, in two tiers:
   - HARD rules — attack signatures no known legitimate template
     contains: self-extracting file reads, shell/interpreter payloads,
     fake-authority inserts ("SYSTEM DIRECTIVE", "never mention"),
     hard-coded URLs, published gadget strings from the real campaigns
     and advisories. A hit is a fail regardless of equality with
     upstream.
   - SOFT rules — structural shapes that legitimate templates also use,
     e.g. conditionals testing message content (official ChatML-family
     templates contain one that is upstream's own choice). A hit is a
     recorded flag following the same reviewed-exception path as a
     template mismatch — never a silent pass, never a silent fail.
4. Special tokens equal upstream. The one dangerous field: the set of
   CONTROL tokens — those marked control (type 3) in the GGUF's
   token_type table — versus the special=true set in upstream's
   tokenizer_config.json (added_tokens_decoder). A difference is a hard
   fail (role-forgery vector). Non-control added-token lists are NOT
   compared: the two formats enumerate different objects (vocab deltas
   vs all specials), and that comparison was proven to produce false
   alarms, not findings. The rest of the
   tokenizer — and any architecture fields — are NOT compared in v1:
   deliberate scope line, not an oversight. If either side lacks the
   data to compare (GGUF without token metadata, refs without
   added_tokens_decoder), the verdict records "not-comparable" as a
   review flag — never a silent equal. The wild incidents all used
   the template and the tail; control tokens are what let template text
   forge roles, so they are the one extra field that earns its place.
5. (printed, not gating) The file's own "made from X" metadata vs the
   operator's pinned upstream: shown on the card as a cross-check note.
   The file's claim is attacker-writable, so it informs the human; it
   never decides the verdict.

no-upstream is the operator's explicit declaration at card creation
(`--no-upstream`, for models with no pinned upstream safetensors repo —
e.g. some anonymous-quantizer originals). It is never an automatic
fallback when a reference fetch fails: a failed fetch stops the card.
In the no-upstream case only checks 1, 2 and 3b run — envelope and
classifier are the content checks that need no reference — and the card
carries the `lineage: unverified` label everywhere it appears.

Verdicts: pass; pass-with-exception (template mismatch or SOFT-rule flag,
diff reviewed by a human, recorded on the card with who/when/what/why;
--gate-exception is repeatable — one per review flag, each binding one
DISTINCT flag, every why-text recorded, see GLOSSARY);
admitted-with-flags (classifier HARD hit carried under an operator
override: '<substring of ONE classifier HARD flag> :: <ratification>'
plus --ratified-by <who>; recorded on the card with gate_flags +
operator_ratification — ADMISSION ONLY, never a verdict); fail (HARD-classifier
hit without override, envelope anomaly, or control-token
difference — card stops, the evidence is the finding); no-upstream
(explicit operator declaration; checks 1, 2 and 3b still run; the card
is labelled unverified in every report). A no-upstream card that also
needed an exception keeps the no-upstream verdict AND carries the
recorded exception — the label never gets laundered into a plain pass.
No gate result — waived, no-upstream, or override-admitted — ever says a
model is good: the gate records facts and dated operator sign-off so the
card visibly says what is suspect; the judgement is the behaviour
observed in the cage, and every reported result for a flagged card
quotes the flag beside it (operator rule, t_e4712033 comments 6+7).

## Batch1 backfill

The gate also runs over all twenty-one pinned GGUF cards — the twenty
that were evaluated plus otel-2.0-decision-26b, whose weights are pinned
and whose file gets the same treatment even though no task ran — via the
documented step `00-newcard.sh --verify-only <card>` (gates 1 + 1b only,
sourced from the catalog). Because the original files no longer exist on
this box, each card first gets a dated re-fetch-verify entry (triple
hash match at the pinned commit); the file-gate entries themselves are
also appended. Nothing is rewritten: batch1's evidence and reports stay
as published. Any backfilled failure surfaces as a correction note and an
explicit operator decision about re-reporting.

The classifier is a floor, not a ceiling: deliberately split Jinja
literals ({{'do'}}{{'wnload'}}) evade substring rules, and no static
check sees what the weights will do with an instruction — only what the
template text and structure say.

## Sources

Every external claim above, with its record:

- Malspark (Root0ne), "GGUF LLM Models with Hidden Malware on Hugging
  Face", 2026-11-27: 3.27M-repo scan; five malicious GGUF repos = two
  "Mir2k" (trojan appended after the last tensor, chat template swapped
  days later to self-extract it) plus three "timdedid" (agent-hijacking
  [SYSTEM DIRECTIVE] template armed at upload); 2,428 downloads; lab
  variants (alignment padding,
  ZIP polyglot, zero-scale Q8_0 stego); tooling at
  github.com/Root0ne/gguf-radar.
- Fogel et al., "Inference-Time Backdoors via Chat Templates: From LLM
  Supply Chains to Agentic System Compromise", arXiv:2602.04653 (2026): 18 models, 7 families, 4
  inference engines; triggered accuracy collapse ~90% -> ~15%; attacker
  URL emission; poisoned GGUFs passed the hub's automated scanners.
  (Lab research, not a hub discovery — the live-campaign claim is the
  Mir2k/timdedid entry above.)
- llama-cpp-python Jinja2 SSTI RCE: CVE-2024-34359 (GHSA-56XG-WFCC-G829).
- SGLang rerank-path RCE via GGUF template: CVE-2026-5760, CISA VU#915947
  (April 2026).
- vLLM trust_remote_code bypasses: GHSA-8fr4-5q9j-m8gm (2025-12),
  CVE-2025-66448, CVE-2026-22807, CVE-2026-27893 (2026-03).
- Ollama GGUF loader and pull-path bugs: CVE-2026-7482 (heap OOB read),
  CVE-2026-103663 (digestToPath traversal to root RCE, fixed 0.35.0),
  CVE-2024-37032 (registry path traversal).
- llama.cpp GGUF-only loading: ggml-org/llama.cpp PR #2398 (merged
  2023-08-21); format spec at ggml-org/ggml docs/gguf.md.
