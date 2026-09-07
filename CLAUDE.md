# SimpleLoop
<!-- ~2700 tokens (words×1.4) — budget: 4000 medium. Re-baselined small→medium 2026-06-17 given v2's scope (four pillars + economics); the v1.7 subsystem mechanics + long trap detail were extracted to docs/REFERENCE-GOTCHAS.md, full history in docs/HISTORY.md. -->
<!-- This file is for LLMs. Humans read README.md. -->
<!-- Personal preferences go in CLAUDE.local.md (gitignored). -->

Minimal infrastructure to run a Claude-based supervisor + coding agent pair autonomously overnight on a single project. Markdown-file coordination, cron-driven mode switching, no daemons.

## Design Philosophy

The system runs while the human sleeps and is reviewed in the morning. Every design choice is judged against two questions: does it survive being unattended for eight hours, and can the human reconstruct what happened from the files on disk?

**Keep strict:**
- File-based coordination only. No daemons, sockets, queues, or RPC.
- Single Claude binary, two modes (supervisor / coding-agent). Never run simultaneously.
- WORKPLAN.md is human-authored and immutable to agents.
- STATUS field in HANDOFF.md is the single source of truth for control flow.
- Only commit on green `make check` (or project equivalent). Local-commit-only is the v1/default ethos (push is an explicit operator action, never the loop's).
- Supervisor cannot mark its own homework. v2: the **neutral bash orchestrator** runs the deterministic gate (records `.simpleloop/gate_result`); the supervisor is **judgment-only** (consumes the recorded verdict, never executes the suite).
- The Overseer audits the supervisor, never code; it has no task-level authority, never emits a verdict, never writes FATAL/hard-kills, and writes its OWN append-only log (never context.md).
- Blockers are conversations, not failures: coder writes 2-5 candidate solutions, supervisor picks one.
- Bash-only at runtime (D4); `jq` permitted at install time only (D15).

**Free to adapt:**
- Sequencing: tight per-task review vs loose batch review (configurable via supervisor prompt).
- Trigger mechanism: cron, systemd timer, or manual loop - all interchangeable.
- Where deterministic checks live: per-project `checks.sh`, WORKPLAN acceptance criteria, or both.
- Notification channel for NEEDS_HUMAN / FATAL: RocketChat, email, desktop alert.

## How It Evolved

Full log in `docs/HISTORY.md` (archival, never auto-loaded). Summary:
v1 (D1-D13) → v1.5 hardening (D14-D19: cwd-anchoring, `--migrate`,
Done-when sweep, regrounding) → v1.6 (D20 cross-tracker citation rot)
→ v1.7 (per-mode model selection, context.md truncation, daily token
budget) → **v2 (2026-05-18): the four pillars — 4-tier profile
system, neutral deterministic gate + judgment-only supervisor, `max`
ack-gated tiered-gate, and the Overseer (decorrelated process-auditor
of the supervisor). Spec `docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md`,
WORKPLAN `docs/plans/2026-05-18-simpleloop-v2-WORKPLAN.md` (19/19).**
Bats suite 88 → 189.

## Build & Run

```bash
# Install runner globally (once per machine)
cp bin/simpleloop-run.sh ~/bin/ && chmod +x ~/bin/simpleloop-run.sh

# Initialise SimpleLoop in a target project (--migrate for projects
# with pre-existing HANDOFF/WORKPLAN; setup additively merges
# .claude/settings.json with the loop's permission grants).
./bin/simpleloop-setup.sh ~/myproject 15
./bin/simpleloop-setup.sh --migrate ~/existing-project 15

# Stop the loop on a project
crontab -l | grep -v simpleloop | crontab -

# Inspect overnight progress
cd ~/myproject && cat HANDOFF.md && tail -50 .simpleloop/log/*.log
```

## Testing

```bash
bats tests/   # 368 tests across 50 files in ~30s
```

## Architecture

```
[cron tick]
    -> simpleloop-run.sh
        -> cd PROJECT_DIR (D14: load project .claude/settings.json)
        -> read STATUS from HANDOFF.md
        -> halt if NEEDS_HUMAN/FATAL/COMPLETE
        -> startup-tick Done-when sweep (D18, once per install)
        -> NEXT_TICK_AFTER skip (D17, agent self-pacing)
        -> context.md truncation if over threshold (v1.7 §1)
        -> SIMPLELOOP_PROFILE resolver -> 4 toggles (v2 S1)
        -> dispatch:
            BLOCKED  -> [v2 S2/v5: neutral gate runs checks.sh/make check
                        -> .simpleloop/gate_result carrying
                        GATE_REQUIREMENT (policy) + GATE_VERDICT (obs)]
                        -> route on the coder's signal:
                           REVIEW_REQUEST -> [v5: runner builds
                             .simpleloop/review/{packet.md,candidate.diff,
                             gate.out}] -> claude (VERIFIER, fresh context,
                             adversarial: APPROVE | MATERIAL_DEFECTS)
                           BLOCKER/none   -> claude (SUPERVISOR, continuity,
                             judgment-only: consumes the recorded verdict)
            READY    -> claude (coding-agent mode; verifier findings, if any,
                        reach it via .simpleloop/review/defects.md)
        -> on Nth supervisor tick: REGROUNDING instruction (D19)
        -> per-mode + profile-tiered model selection (v1.7 §2 / v2 S2)
        -> daily token budget check; halt if exceeded (v1.7 §3)
        -> invoke claude with --output-format=json
        -> parse usage; append to ~/.simpleloop/usage/YYYY-MM-DD.jsonl
        -> [v2 S4: on supervisor ticks, Overseer fires
            (periodic N=1 default / anomaly) -> runtime adapter ->
            deterministic checks -> escalate-only fallback ->
            severity containment -> own append-only audit.log]
        -> log exit code, update fail / stagnation counters
```

Key flow: **timer -> read STATUS -> pre-flight checks -> select mode -> invoke claude with --append-system-prompt -> log -> exit**

Two modes, one binary, asynchronous turn-taking via STATUS field. Both modes read WORKPLAN.md, HANDOFF.md, context.md; both write to HANDOFF.md and context.md.

**Module contracts:** Each module's `README.md` describes purpose, public interface, dependencies. See `docs/MODULE-README-TEMPLATE.md`.

## Key Files

| File | What it does |
|------|-------------|
| `README.md` | Architecture briefing — §8 sketches are historical (see pointer at top of §8) |
| `docs/plans/2026-05-07-simpleloop-v1.md` | Spec — Decisions D1-D20, acceptance criteria |
| `docs/ARCHITECTURE.md` | Conversation history that produced the briefing |
| `bin/simpleloop-run.sh` | Orchestrator: one tick of the loop |
| `bin/simpleloop-setup.sh` | Installer: scaffolds SimpleLoop, supports `--migrate` |
| `templates/prompts/supervisor.md` | Seed system prompt for the CONTINUITY supervisor |
| `templates/prompts/verifier.md` | Seed system prompt for the adversarial VERIFIER (fresh context) |
| `templates/prompts/coding-agent.md` | Seed system prompt for coding mode |
| `templates/WORKPLAN.md` | Seed workplan, documents optional `Check:` (D18) and `Cites:` (D20) syntax |
| `templates/settings-patch.json` | jq patch for project `.claude/settings.json` (D14/D15) |
| `tests/*.bats` | 368 tests across 50 files |
| `bin/simpleloop-usage-summary.sh` | Per-mode usage breakdown (today or `YYYY-MM-DD`) |
| `docs/FRESH-VERIFICATION.md` | **Fresh verification contract v5** — gate requirement vs verdict, supervisor/verifier split, runner-built review packet, bounded repair loop |
| `docs/RUNNER-AUTHORITY.md` | **Runner authority contract v4** — agent proposals vs runner transitions vs operator actions, the transition table, and the logical-vs-OS boundary |
| `bin/simpleloop-control.sh` | **Operator authority path** — `resume` / `accept` / `set` / `show`, always audited |
| `docs/SPEC-AUTHORITY.md` | **Specification authority contract v3** — WORKPLAN as SPEC_ID, runner-owned progress, one-time adoption, the full validity tuple |
| `docs/CANDIDATE-IDENTITY.md` | **Candidate identity contract v2** — what is reviewed, the three-part validity tuple, measured Git behaviour, and the SPEC_ID follow-up |
| `docs/HISTORY.md` | Full evolution log (archival, never auto-loaded) |
| `docs/REFERENCE-GOTCHAS.md` | Extracted v1.7 mechanics + long subsystem traps (load on demand) |
| `docs/plans/2026-05-18-simpleloop-v2-WORKPLAN.md` | v2 build plan (19/19) + per-task done-notes; the authoritative record for the v2 S4 Overseer internals (`bin/simpleloop-overseer-*.sh`, `tools/overseer_*.sh`, `tests/overseer_*`) |
| `docs/DESIGN-PRINCIPLES.md` | Canonical principle registry (condensed card) — 37 principles in 7 clusters (incl. v2/economics 30-37); learnings Appendix C is a frozen 2026-05-11 snapshot |
| `WORKPLAN.md` | The v1 build plan (not the loop's per-target WORKPLAN) |
| `HANDOFF.md` | Session bookmark for multi-session work — read first on resume |
| `context.md` | Shared notebook for cross-session decisions and audit tables |

## Security Boundaries

- Loop never pushes to remote in v1. Local commits only.
- Agents cannot modify WORKPLAN.md or `prompts/` — enforced structurally (contract-immutability guard), not by prompt alone.
- Coder cannot tick STAGE GATE tasks.
- No secrets in HANDOFF.md, context.md, or prompts. The pre-commit hook blocks them.
- The orchestrator runs as the user's own crontab; no privileged execution.
- WORKPLAN's optional `Check:` line (D18) runs as bash with cwd=PROJECT_DIR, no sandboxing — WORKPLAN is human-authored and immutable, but do not put destructive commands there.

## Key Patterns

- **STATUS-driven dispatch:** since v4 the decision point is `STATUS=` in `.simpleloop/state` (authoritative), not HANDOFF.md (narrative, re-rendered each tick). Five values: `READY`, `BLOCKED`, `NEEDS_HUMAN`, `FATAL`, `COMPLETE`. The first two map to active dispatch, the last three halt the loop.
- **Asynchronous handoff:** the absence of process coordination is the feature, not a gap. One agent writes, exits, the next tick reads. No locks, no races.
- **Three-strikes circuit breaker:** three consecutive non-zero exits write `STATUS: FATAL`. The wrapper continues to fire on cron but exits early until the human clears the flag.
- **Supervisor cites evidence:** every approval references a specific output artefact (commit hash, test report, file path). Supervisor opinion alone never approves.
- **Cwd anchoring (D14):** orchestrator `cd`'s to PROJECT_DIR before claude so claude's auto-discovery loads the project's `.claude/settings.json` with the loop's permission grants. Without this, the cron-fired claude in `--print` mode appears healthy while accomplishing nothing.
- **Done-when sweep (D18):** on first tick after install, run any optional `Check: <bash command>` lines under open `- [ ]` tasks. If a check passes on an open task, the work is shipped-but-unticked: STATUS rewrites to `NEEDS_HUMAN`, drift section appended to HANDOFF. Marker `.simpleloop/sweep_done`; force re-sweep via `SIMPLELOOP_FORCE_SWEEP=1`.
- **NEXT_TICK_AFTER self-pacing (D17):** agents may write `NEXT_TICK_AFTER: <epoch>` to request longer waits. Cron is the floor; agents can request later, never sooner. Skip path is silent — no fail-count or stagnation increment.
- **Periodic regrounding (D19):** every Nth supervisor tick (default `SIMPLELOOP_REGROUND_EVERY=10`; `0` disables), a `REGROUNDING TICK` instruction is appended to the user message. Supervisor re-reads WORKPLAN top + last 30 context entries, surfaces cumulative drift evidence, considers `NEEDS_HUMAN`.
- **Cross-tracker citation rot detection (D20):** opt-in `Cites: <path>[#<task-id>]` under WORKPLAN tasks; four rot checks (missing-file / archived / task-id-missing / task-closed); startup-once + periodic (`SIMPLELOOP_CITES_EVERY=10`). On rot: `STATUS: NEEDS_HUMAN` + table appended to HANDOFF. Full detail in `docs/REFERENCE-GOTCHAS.md`.
- **Unattended permission mode (2026-08-07):** every `claude` call gets `--permission-mode` (`SIMPLELOOP_PERMISSION_MODE`, default `acceptEdits`). Without it claude sits in DEFAULT mode and blocks on interactive approval nobody is there to give — the loop looks healthy on cron and does nothing. Deny-list (D14) and the immutability guard still gate. `=none` omits the flag; an empty value resolves to the default, not to omission; unknown modes and `bypassPermissions` refuse pre-dispatch.
- **Provider/model coherence (D9):** a `claude-*` model id is coupled to the `anthropic` provider. Routing a mode to a third party without also setting that mode's `SIMPLELOOP_MODEL_*` refuses before dispatch rather than failing three ticks into FATAL. Tests that route to `openrouter` must set both.
- **`local` provider (2026-08-29):** llama-server's Anthropic-compatible `/v1/messages` serves an on-box GGUF straight to claude, no shim. It is deliberately NOT a third party: `THIRD_PARTY_EGRESS_OK` does not gate it (that flag must keep meaning "bytes leave the fleet"), and its budget scope `local_free` is excluded from the Max-quota guard. Load-bearing: the auth token is DEFAULTED, never empty — with an empty `ANTHROPIC_AUTH_TOKEN` claude falls back to OAuth and silently runs on Anthropic while the tick logs as `local`.
- **v1.7 token-awareness (per-mode model / context.md truncation / daily budget):** three env-tunable mechanisms. Defaults: coder=`claude-sonnet-4-6`, supervisor/regrounding=`claude-opus-4-7`; `SIMPLELOOP_CONTEXT_MAX_CHARS=40000`; `SIMPLELOOP_DAILY_TOKEN_BUDGET=500000` (GLOBAL, on `quota_tokens = input + cache_creation + output`; cache-reads excluded). Full operational detail (parsing, headroom, cache-ratio math, backstop semantics) in `docs/REFERENCE-GOTCHAS.md`.

**v2 patterns (detail: the v2 spec / WORKPLAN done-notes / `docs/HISTORY.md`):**
- **Profile resolver (S1):** `SIMPLELOOP_PROFILE` → 4 toggles (`GATE_RELAX`/`SUPERVISOR_BATCH`/`TERSE`/`OVERSEER_CADENCE`); per-toggle env wins; unknown ⇒ loud `exit 2`; `thorough` = v1 quality floor.
- **Neutral gate + judgment-only supervisor (S2):** bash runs the gate (`checks.sh`→`make check`→**none**), records `.simpleloop/gate_result`; `supervisor.md` consumes it, never runs the suite, emits structured `VERDICT:`. (v5 replaced the third outcome `skip` — see below.)
- **`max` tiered-gate (S3):** relaxation needs profile=max **AND** exact ack token; loud `SIMPLELOOP-MAX-RELAXED-GATE` banner keyed on a tiered command *actually running* (truthfulness invariant). Most safety-critical default.
- **Overseer (S4):** decorrelated periodic(N=1 default, calibrated from below)+anomaly auditor of the supervisor. Own append-only `.simpleloop/overseer/audit.log` (never context.md). Deterministic checks zero-FP-by-construction (floor = corpus min); escalate-only fallback `final=max(det,escalate)` (I1 unbreakable, live LLM default-OFF); minor⇒quarantine+continue / severe⇒NEEDS_HUMAN clean halt (never FATAL). Validated against a ratified real+synthetic corpus.
- **Candidate identity + reviewed-candidate invariant (contract v2, 2026-09-07):** full contract in `docs/CANDIDATE-IDENTITY.md`. `CANDIDATE_ID` is a real Git **tree OID** from `git write-tree` against a **temporary index** (`GIT_INDEX_FILE`), so it is inspectable (`git ls-tree -r <id>`) and leaves the project's index/HEAD/refs/worktree untouched (measured). Scope = all tracked + all non-ignored untracked; infrastructure noise is excluded BY CONSTRUCTION via `.gitignore` (setup adds `.simpleloop/`), with further exceptions only in the versioned `.simpleloop-candidate-policy`, **every entry requiring a reason**. A verdict is valid only while ALL THREE match: `REVIEWED_CANDIDATE_ID`==`CANDIDATE_ID` (what), `REVIEWED_GENERATION`==`CANDIDATE_GENERATION` (has anything happened since), `REVIEWED_POLICY_ID`==`CANDIDATE_POLICY_ID` (what "candidate" meant). **Freshness governs, not content-addressing:** a tree OID returns to its old value when bytes revert, so `CANDIDATE_GENERATION` bumps on every *writer* dispatch (`MODE=coding-agent`, NOT `coder`) regardless of resulting bytes — an OID-sampling detector cannot see an A→B→A inside one coder turn. Fails closed on no repo / no commits / empty-tree OID / refused policy. `SIMPLELOOP_REQUIRE_REVIEW=0` disables — scaffolding, **deprecated in design** (belongs in a topology policy bundle).
- **Specification authority (contract v3, 2026-09-07):** full contract in `docs/SPEC-AUTHORITY.md`. **`WORKPLAN.md` is the SPECIFICATION and is byte-immutable to BOTH modes** — the supervisor's checkbox carve-out is GONE. `SPEC_ID` = `git hash-object WORKPLAN.md` (a blob OID; works uncommitted, and unlike `write-tree` writes nothing to the object db). Task progress moved to runner-owned `.simpleloop/progress`; the supervisor emits `COMPLETED_TASK:` and the ORCHESTRATOR records the closure. The stagnation detector counts `DONE=` entries, not `- [x]` lines. Historical `[x]` boxes are **adopted once** into progress (never written back), gated on `.simpleloop/progress_adopted` — NOT on "has the loop run before", which would halt every v2→v3 upgrade. Progress present ⇒ never re-seed; absent+marker ⇒ **fail closed**. **Migration order is load-bearing:** progress moved and the completion path was rewired BEFORE the carve-out was removed; reversing it leaves the supervisor unable to perform its sanctioned action. `SPEC_GENERATION` bumps on an OBSERVED spec change — sampled, not by-construction like `CANDIDATE_GENERATION`, because the spec's writer is the human (residual documented). WORKPLAN stays OUT of `CANDIDATE_ID`: `SPEC_ID` owns that dimension, no double counting.
- **Runner authority (contract v4, 2026-09-07):** full contract in `docs/RUNNER-AUTHORITY.md`. **`.simpleloop/state` is authoritative; `HANDOFF.md` is narrative** and its `STATUS:` line is RE-RENDERED from state every tick — hand-editing it transitions nothing. Four categories kept distinct: **agent proposal** (untrusted: HANDOFF STATUS text, `VERDICT:`, `COMPLETED_TASK:`) / **deterministic observation** (candidate-bound gate) / **runner transition** (`_runner_transition`, the only authoritative writer) / **operator action** (`bin/simpleloop-control.sh`, audited to `.simpleloop/control.log`). Transitions: READY/BLOCKED accepted; NEEDS_HUMAN/FATAL accepted (escalation is fail-safe); **COMPLETE validated** against the review tuple AND a gate green FOR THIS candidate; unparseable ⇒ hold. `COMPLETED_TASK` is a PROPOSED closure — the runner writes `DONE=` only if the task is in the current spec, the tuple is valid and the gate authorises. **Gate results now carry `GATE_CANDIDATE_ID`/`_GENERATION`/`_POLICY_ID`/`_SPEC_ID`** (freshness metadata, NOT EVIDENCE_ID); (v5 replaced `GATE=skip` — see the fresh-verification pattern below.) **State immutability across dispatch** is scoped to `.simpleloop/state` ALONE — guarding all of `.simpleloop/` would halt every healthy tick; a mutation rejects the whole tick's verdict, closure and status. Operator ops are three DISTINCT verbs (`resume`=condition addressed / `accept`=condition unresolved but accepted / `set`=plain correction), `--reason` mandatory. Five external statuses unchanged. **The boundary is LOGICAL, not OS-enforced** — agents share the uid and could write state or run the control script; the tests assert detection and non-interpretation, never impossibility.
- **Fresh verification (contract v5, 2026-09-07):** full contract in `docs/FRESH-VERIFICATION.md`. **`GATE=skip` is GONE** — it conflated *no gate required* with *gate did not run*. The record now separates **`GATE_REQUIREMENT`** (POLICY: `required`/`none`) from **`GATE_VERDICT`** (OBSERVATION: `PASS`/`FAIL`/`ERROR`/`UNAVAILABLE`/`NOT_REQUIRED`); only `required+PASS` and `none+NOT_REQUIRED` authorise, the latter loudly as the weaker claim. `ERROR` (exit 126/127) is split from `FAIL` for the same reason. **Stickiness is load-bearing:** under `auto`, once a gate has been discovered `.simpleloop/gate_requirement` pins `required`, so a DELETED `checks.sh` reads `UNAVAILABLE`, never a silent demotion to gate-free; escape hatch is explicit `SIMPLELOOP_GATE_REQUIREMENT=none`. A pre-v5 gate record fails closed. **Role split:** `supervisor` = CONTINUITY (blockers, bounded alternatives, escalation; may read context.md); `verifier` = ADVERSARIAL ACCEPTANCE in a fresh context, dispatched on the coder's `REVIEW_REQUEST:` (`BLOCKER:` or no signal ⇒ supervisor, the pre-v5 path, so legacy installs keep working; `SIMPLELOOP_VERIFIER=0` disables). **The RUNNER builds the review packet**, never the builder — identity tuple + spec verbatim + task + exact diff + RAW gate output, no builder prose by construction. **Both sides of the diff are filtered through the candidate policy**, or every policy-excluded path renders as a spurious deletion (found by the packet test). **The verifier is bound by the invariants it enforces:** spec/candidate/generation/policy/state re-checked after dispatch — a verifier that modified the candidate has its verdict DISCARDED, APPROVE included (`verifier_mutated_candidate`). Verifiers may DISCOVER repairs, never PERFORM them. **Repair loop:** `MATERIAL_DEFECTS` ⇒ runner records findings to `.simpleloop/review/defects.md`, counts the cycle, `STATUS: READY`; the writer dispatch bumps `CANDIDATE_GENERATION`, killing the old verdict, so the next review is necessarily a NEW invocation. `SIMPLELOOP_MAX_REPAIR_CYCLES=2`; exhaustion ⇒ `NEEDS_HUMAN` reason `review_exhausted`. **Remaining gap:** "does not read context.md" is prompt-only — the verifier shares the uid and a narrative read is indistinguishable from a source read. Containment (worktree isolation) is the next milestone, not detection.
- **Contract-immutability guard (post-v2):** pre-dispatch baseline of WORKPLAN.md+prompts/*.md (captured fresh each tick ⇒ between-ticks human edits never flagged); post-tick diff. `prompts/` byte-exact both modes; WORKPLAN byte-exact for the coder, checkbox-flips-only for the supervisor (its sanctioned APPROVE edit — a blanket guard would brick the loop). Violation ⇒ restore from baseline (reverts only the in-tick agent change), loud HANDOFF block, STATUS⇒NEEDS_HUMAN clean halt (never FATAL). Structural, not prompt-only.

## Things to Watch Out For

- Cron sets cwd=$HOME by default; the orchestrator's `cd "$PROJECT_DIR"` is load-bearing (D14) — the v1 dogfood surfaced this exact bug.
- Editing WORKPLAN.md or prompts/ from inside the loop breaks the design contract. Now enforced structurally by the contract-immutability guard. The guard's WORKPLAN rule is mode-aware on purpose: a naive byte-immutability check would revert the supervisor's sanctioned APPROVE checkbox tick and deadlock the loop. If you touch the guard, the load-bearing invariant is "supervisor may flip checkbox state, nothing else; coder may not touch WORKPLAN at all".
- `make check` must exit non-zero on failure. Some projects use `make` with `||true` patterns — check before relying on exit codes.
- `context.md` grows unboundedly without supervisor summarisation; the v1.7 §1 truncation rule (see Key Patterns) is the mitigation.
- WORKPLAN's optional `Check:` runs `timeout 30 bash -c <cmd>` — keep checks fast and side-effect-free; pure greps and file existence are ideal.
- `grep -c X file || echo 0` is an antipattern: `grep -c` always emits "N" even on no match, so the `||` fallback double-emits ("0\n0"). Use `|| true` and let grep's count stand.
- Four subsystem traps carry full reproduction + rationale in `docs/REFERENCE-GOTCHAS.md`, each as a one-line warning here:
  - **Stage-gate verification matches on category, not identity** — gates need a unique signature (UUID/timestamp) + machine-verify-then-human-ack, never human-performs-the-test.
  - **Supervisor confabulation** invents orchestrator mechanisms it did not observe (e.g. "regrounding flipped STATUS"); the prompt forbids it — unknowns stated as unknowns.
  - **`LOG_FILE` second-resolution collision** — two ticks in the same second share a log file; never grep LOG_FILE for "this tick", use the per-invocation `CLAUDE_OUT` temp.
  - **`set -euo pipefail` + grep-in-command-substitution** trips `set -e` on no-match; wrap any grep-in-pipeline-in-substitution in `{ ... ;} || true`.

## Git Conventions

- Conventional commits: feat/fix/docs/refactor/test/chore/ux
- Prefix with `[R&D]` for genuine technical uncertainty (unknown outcomes, comparing alternatives, benchmarking). Explain why when abandoning an approach. Do NOT use for routine work.
- NEVER include Co-Authored-By in commit messages
