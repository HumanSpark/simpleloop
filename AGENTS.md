# SimpleLoop

**Token budget: 6,000 (large project).** Measure with tiktoken `cl100k`, never
estimate, and pay for an addition with a removal. The contract table in Key
Patterns carries only what you can break without noticing; the reasoning,
measurements and origins live in the `docs/*.md` each row names. Add a contract
row, not a paragraph.
<!-- This file is for LLMs. Humans read README.md. -->
<!-- Personal preferences go in CLAUDE.local.md (gitignored). -->

Human-directed autonomous development on a single project: sequential coding, supervision and fresh verification, controlled by a deterministic runner. File-based coordination; no orchestration daemon.

## Design Philosophy

Design for bounded, inspectable autonomy. Can the loop operate without continuous supervision, stop when evidence or authority is insufficient, and let the operator reconstruct what happened from the files on disk?

**Keep strict:**
- File-based coordination only. No daemons, sockets, queues, or RPC.
- Single Claude binary, four roles (coding-agent / supervisor / verifier / overseer). Never run simultaneously.
- WORKPLAN.md is human-authored and immutable to agents.
- `STATUS=` in `.simpleloop/state` is the single source of truth for control flow (v4; HANDOFF.md is narrative, re-rendered each tick).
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
v1 (D1-D13) → v1.5 hardening (D14-D19) → v1.6 (D20) → v1.7 (per-mode
model selection, context.md truncation, daily token budget) → **v2
(2026-05-18): the four pillars — 4-tier profile system, neutral
deterministic gate + judgment-only supervisor, `max` ack-gated
tiered-gate, and the Overseer. Spec `docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md`,
WORKPLAN `docs/plans/2026-05-18-simpleloop-v2-WORKPLAN.md` (19/19).** Then
the contract chain v2-v6 (candidate identity → spec authority → runner
authority → fresh verification → workspace isolation), each with its own
doc in the Key Files table. Bats suite 88 → 389.

## Build & Run

```bash
# Install runner globally (once per machine)
mkdir -p ~/bin && ln -s "$PWD/bin/simpleloop-run.sh" ~/bin/simpleloop-run.sh

# Initialise SimpleLoop in a target project (--migrate for projects
# with pre-existing HANDOFF/WORKPLAN; setup additively merges
# .claude/settings.json with the loop's permission grants).
./bin/simpleloop-setup.sh ~/myproject 15
./bin/simpleloop-setup.sh --migrate ~/existing-project 15

# Stop the loop on a project
crontab -e  # Remove only this project's wrapper entry

# Inspect progress
cd ~/myproject && cat HANDOFF.md && tail -50 .simpleloop/log/*.log
```

## Testing

```bash
bats tests/                              # 448 synthetic tests, 57 files
tools/provider_contract_preflight.sh     # real Claude Code, costs tokens
```

## Architecture

```
[cron tick] -> simpleloop-run.sh
  cd PROJECT_DIR (D14)  ->  read STATUS from .simpleloop/state
  halt if NEEDS_HUMAN/FATAL/COMPLETE
  Done-when sweep (D18, once)  ->  NEXT_TICK_AFTER skip (D17)
  context.md truncation (v1.7)  ->  SIMPLELOOP_PROFILE -> 4 toggles (S1)
  dispatch:
    BLOCKED -> neutral gate (checks.sh|make check) -> .simpleloop/gate_result
               carrying GATE_REQUIREMENT (policy) + GATE_VERDICT (observation)
            -> route on the coder's signal:
                 REVIEW_REQUEST -> runner builds .simpleloop/review/ packet,
                                   materialises an ISOLATED WORKSPACE from
                                   CANDIDATE_ID, cd's there
                                -> claude VERIFIER (fresh, adversarial:
                                   APPROVE | MATERIAL_DEFECTS)
                 BLOCKER/none   -> claude SUPERVISOR (continuity,
                                   judgment-only: consumes the verdict)
    READY   -> claude CODING-AGENT (findings via .simpleloop/review/defects.md)
  Nth supervisor tick: REGROUNDING (D19)
  per-mode + profile-tiered model selection  ->  daily token budget check
  invoke claude --output-format=json  ->  usage -> ~/.simpleloop/usage/*.jsonl
  supervisor ticks: Overseer (periodic N=1 / anomaly) -> own audit.log
  log exit code, update fail / stagnation counters, prune workspaces
```

Key flow: **timer -> read STATUS -> pre-flight checks -> select mode -> invoke claude with --append-system-prompt -> log -> exit**

Asynchronous turn-taking via runner state. The coder and supervisor read WORKPLAN.md, HANDOFF.md and context.md; the verifier reads only its workspace.

**Module contracts:** Each module's `README.md` describes purpose, public interface, dependencies. See `docs/MODULE-README-TEMPLATE.md`.

## Key Files

| File | What it does |
|------|-------------|
| `README.md` | Public introduction and links to current docs; original sketches archived in `docs/archive/ORIGINAL-BRIEFING.md` |
| `docs/plans/2026-05-07-simpleloop-v1.md` | v1 spec — Decisions D1-D20 |
| `docs/ARCHITECTURE.md` | Conversation history that produced the briefing |
| `bin/simpleloop-run.sh` | Orchestrator: one tick of the loop |
| `bin/simpleloop-setup.sh` | Installer: scaffolds SimpleLoop, supports `--migrate` |
| `templates/prompts/supervisor.md` | Seed system prompt for the CONTINUITY supervisor |
| `templates/prompts/verifier.md` | Seed system prompt for the adversarial VERIFIER (fresh context) |
| `templates/prompts/coding-agent.md` | Seed system prompt for coding mode |
| `templates/WORKPLAN.md` | Seed workplan; optional `Check:` (D18) and `Cites:` (D20) syntax |
| `templates/settings-patch.json` | jq patch for project `.claude/settings.json` (D14/D15) |
| `tests/*.bats` | 448 synthetic tests across 57 files |
| `tools/provider_contract_preflight.sh` | **Provider-contract layer** — real claude, real invocation path |
| `docs/PROPOSAL-PROTOCOL.md` | **Contract v7** — the dispatch proposal protocol |
| `bin/simpleloop-usage-summary.sh` | Per-mode usage breakdown (today or `YYYY-MM-DD`) |
| `bin/simpleloop-evidence.sh` | Assembles a self-contained per-run evidence packet from runner state |
| `docs/EXPERIMENT-02-HARNESS.md` | **Frozen harness record + A/B runbook** for Experiment 02 |
| `docs/WORKSPACE-ISOLATION.md` | **Contract v6** — workspace isolation |
| `docs/FRESH-VERIFICATION.md` | **Contract v5** — fresh adversarial verification |
| `docs/RUNNER-AUTHORITY.md` | **Contract v4** — runner authority |
| `bin/simpleloop-control.sh` | **Operator authority path** — `resume` / `accept` / `set` / `show`, always audited |
| `bin/simpleloop-plan.py` | **Plan-and-approve front end** - rough request -> read-only planner -> spec + WORKPLAN + capsule; `go`/`modify`/`defer`. GO never commits or starts the loop |
| `docs/SPEC-AUTHORITY.md` | **Contract v3** — specification authority |
| `docs/CANDIDATE-IDENTITY.md` | **Contract v2** — candidate identity |
| `docs/HISTORY.md` | Full evolution log (archival, never auto-loaded) |
| `docs/REFERENCE-GOTCHAS.md` | Extracted v1.7 mechanics + long subsystem traps (load on demand) |
| `docs/plans/2026-05-18-simpleloop-v2-WORKPLAN.md` | v2 build plan + done-notes; authoritative record for the S4 Overseer internals (`bin/simpleloop-overseer-*.sh`, `tools/overseer_*.sh`) |
| `docs/DESIGN-PRINCIPLES.md` | Canonical principle registry — 38 principles in 8 clusters |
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
- **v1.7 token-awareness (per-mode model / context.md truncation / daily budget):** three env-tunable mechanisms. Defaults: coder=`claude-sonnet-4-6`, supervisor/regrounding=`claude-opus-4-7`; `SIMPLELOOP_CONTEXT_MAX_CHARS=40000`; `SIMPLELOOP_DAILY_TOKEN_BUDGET=500000` (GLOBAL, on `quota_tokens = input + cache_creation + output`; cache-reads excluded). **It is an ADMISSION THRESHOLD, not a ceiling** — checked before dispatch against spend so far, so the last admitted tick overshoots (measured 519,475 and 558,337 against 500,000); halts record `daily_token_budget_exceeded`. Full operational detail (parsing, headroom, cache-ratio math, backstop semantics) in `docs/REFERENCE-GOTCHAS.md`.

**v2 patterns (detail: the v2 spec / WORKPLAN done-notes / `docs/HISTORY.md`):**
- **Profile resolver (S1):** `SIMPLELOOP_PROFILE` → 4 toggles (`GATE_RELAX`/`SUPERVISOR_BATCH`/`TERSE`/`OVERSEER_CADENCE`); per-toggle env wins; unknown ⇒ loud `exit 2`; `thorough` = v1 quality floor.
- **Neutral gate + judgment-only supervisor (S2):** bash runs the gate (`checks.sh`→`make check`→**none**) and records `.simpleloop/gate_result`; the supervisor consumes it and never runs the suite.
- **`max` tiered-gate (S3):** relaxation needs profile=max **AND** an exact ack token; the loud `SIMPLELOOP-MAX-RELAXED-GATE` banner is keyed on a tiered command *actually running* (truthfulness invariant). Most safety-critical default.
- **Overseer (S4):** decorrelated periodic(N=1)+anomaly auditor of the supervisor, with its own append-only `.simpleloop/overseer/audit.log` (never context.md). Deterministic checks are zero-FP-by-construction; escalate-only fallback `final=max(det,escalate)`; minor ⇒ quarantine+continue, severe ⇒ NEEDS_HUMAN clean halt (never FATAL).- **Experiment arms (manual A/B, 2026-09-07):** `SIMPLELOOP_ARM=A|B` expands one named choice into existing toggles and RECORDS it in append-only `.simpleloop/arm_log`. `A` = worker + gate, acceptance by the continuity supervisor (`SIMPLELOOP_VERIFIER=0`); `B` = builder → gate → fresh isolated verifier → bounded repair. Unset changes nothing; unknown ⇒ `exit 2`; per-variable overrides win. `.simpleloop/run_start` records base identity, start time and harness commit ONCE. `review_state` records `REVIEWED_BY`, so a supervisor approval is never read as an independent one. Packet: `bin/simpleloop-evidence.sh`. Runbook: `docs/EXPERIMENT-02-HARNESS.md`.
- **Contract-immutability guard (post-v2):** pre-dispatch baseline of WORKPLAN.md + prompts/*.md (captured fresh each tick ⇒ between-ticks human edits are never flagged); post-tick diff. Both are byte-exact for BOTH modes since v3 — the supervisor's checkbox carve-out is gone. Violation ⇒ restore from baseline (reverts only the in-tick agent change), loud HANDOFF block, STATUS ⇒ NEEDS_HUMAN clean halt (never FATAL). Structural, not prompt-only.

**The contract chain v2-v6.** Each row's doc is authoritative for reasoning,
measurements and origins; what is here is what you can break without noticing.

| | Identity / mechanism | Do not break |
|---|---|---|
| **v2** candidate identity<br>`docs/CANDIDATE-IDENTITY.md` | `CANDIDATE_ID` = Git **tree OID**, `write-tree` against a **temporary index**. Scope = tracked + non-ignored untracked, minus the versioned `.simpleloop-candidate-policy` (every entry needs a reason). | A verdict is valid only while `REVIEWED_CANDIDATE_ID`/`_GENERATION`/`_POLICY_ID` all still match. **`CANDIDATE_GENERATION` bumps on every writer dispatch — mode string `coding-agent`, NOT `coder`** — because an OID-sampling detector cannot see an A→B→A inside one turn. Fails closed on no repo / no commits / empty tree / refused policy. `SIMPLELOOP_REQUIRE_REVIEW=0` disables (deprecated in design). |
| **v3** specification authority<br>`docs/SPEC-AUTHORITY.md` | `SPEC_ID` = `git hash-object WORKPLAN.md`. Progress lives in runner-owned `.simpleloop/progress`. | **WORKPLAN.md is byte-immutable to BOTH modes** — no checkbox carve-out. The supervisor emits `COMPLETED_TASK:`; the runner records `DONE=`. Stagnation counts `DONE=`, not `- [x]`. Historical boxes adopt ONCE, gated on `.simpleloop/progress_adopted`; progress present ⇒ never re-seed, absent+marker ⇒ fail closed. WORKPLAN stays OUT of `CANDIDATE_ID`. |
| **v4** runner authority<br>`docs/RUNNER-AUTHORITY.md` | Four categories: agent **proposal** (untrusted) / deterministic **observation** / runner **transition** (`_runner_transition`, the only authoritative writer) / **operator action** (`bin/simpleloop-control.sh`, audited). | `.simpleloop/state` is authoritative; HANDOFF's `STATUS:` is re-rendered every tick, so hand-editing it transitions nothing. COMPLETE is VALIDATED against the review tuple and a gate green for THIS candidate; unparseable ⇒ hold. State immutability across dispatch is scoped to `.simpleloop/state` ALONE — widening it halts every healthy tick. The boundary is LOGICAL, not OS-enforced. |
| **v5** fresh verification<br>`docs/FRESH-VERIFICATION.md` | `GATE_REQUIREMENT` (POLICY: `required`/`none`) is separate from `GATE_VERDICT` (OBSERVATION: `PASS`/`FAIL`/`ERROR`/`UNAVAILABLE`/`NOT_REQUIRED`). `GATE=skip` is gone. | Only `required+PASS` and `none+NOT_REQUIRED` authorise. A once-discovered gate pins `required` in `.simpleloop/gate_requirement`, so a deleted `checks.sh` reads `UNAVAILABLE`; pre-v5 records fail closed. The RUNNER builds the packet, and **both sides of the diff are filtered through the candidate policy**. A verifier that changed candidate/spec/policy/state has its verdict DISCARDED, APPROVE included. `SIMPLELOOP_MAX_REPAIR_CYCLES=2`; exhaustion ⇒ `NEEDS_HUMAN` reason `review_exhausted`. |
| **v6** workspace isolation<br>`docs/WORKSPACE-ISOLATION.md` | The verifier is cd'd into a fresh directory per invocation: `candidate/` (`checkout-index` of `CANDIDATE_ID`) + the runner's `review/` packet. | The narrative is absent BY CONSTRUCTION — the workspace is nothing but `CANDIDATE_ID`, so the candidate policy is what keeps `context.md` out. Root must stay OUTSIDE the project or the workspace enters the next candidate. Re-measure with read-tree + `add -A`, never an empty index. Materialisation failure FAILS CLOSED (`verifier_workspace_unavailable`), never falls back to the builder checkout. **Content isolation and mutation detection are achieved; mutation prevention is NOT.** `SIMPLELOOP_VERIFIER_WORKSPACE=0` restores pre-v6. |
| **v7** dispatch proposal<br>`docs/PROPOSAL-PROTOCOL.md` | **The runner acts only on a file the agent writes, never on its prose.** Per-dispatch `DISPATCH_ID` + runner-created path, announced in machine tokens (`PROPOSAL_PATH=`/`PROPOSAL_DISPATCH_ID=`/`PROPOSAL_ROLE=`) present ONLY in the user message. Versioned KEY=VALUE; outside candidate identity by construction. | Legal `TYPE` is per role (coder: `review_request|blocker|in_progress|noop`; reviewers: `verdict|noop`). `noop` exists so a reviewer that cannot decide is never forced to invent a verdict. **Absent / malformed / stale id / wrong role / repeated key all fail closed with NO prose fallback** ⇒ `proposal_refused`. Validation proves the claim is well-formed and from this dispatch, never that it is TRUE. `--print` returns only the FINAL message, which is why prose placement was never the fix — and why `tools/provider_contract_preflight.sh` exists as a second evidence layer against REAL claude. |


## Things to Watch Out For

- **`--output-format json` is ONE line, and the agent's reply is inside `"result":"…"` with `\n` as two characters.** Anything reasoning about WHAT THE AGENT SAID must read `$AGENT_TEXT` (decoded once after dispatch), never `$CLAUDE_OUT`. Only token usage and the JSON-shape check read the envelope. Found in production 2026-09-07 with 389 tests passing: `^REVIEW_REQUEST:`, `^COMPLETED_TASK:` and `^BLOCKER:` could never match, so the verifier was never dispatched and no task could ever close — while unanchored greps kept working, so the loop looked healthy and silently ran a different topology. The envelope's `session_id`/`uuid` hex also matched the Overseer's commit-hash pattern, halting every supervisor tick as a confabulation. **The stubs printed real lines before a small JSON blob; the fixture was not the artefact.** Any new test asserting on agent output must use the real envelope shape — see `tests/agent_text_envelope.bats`.
- **Planner isolation is the FLAGS, not the prompt** (`planner_argv`). Measured: default setting sources let a `-p` planner inherit user `Bash(git *)` and COMMIT, and `--tools` leaves MCP tools in. Re-run `tools/planner_contract_preflight.sh` after any Claude Code upgrade.
- Cron sets cwd=$HOME by default; the orchestrator's `cd "$PROJECT_DIR"` is load-bearing (D14) — the v1 dogfood surfaced this exact bug.
- Editing WORKPLAN.md or prompts/ from inside the loop breaks the design contract; the immutability guard enforces it structurally, byte-exact for both modes. If you touch the guard, first check `docs/SPEC-AUTHORITY.md`: the supervisor's old checkbox carve-out was removed only AFTER progress moved to runner state and `COMPLETED_TASK:` was wired, because reversing that order leaves the supervisor unable to perform its sanctioned action.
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
