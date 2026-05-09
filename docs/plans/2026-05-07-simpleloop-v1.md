# SimpleLoop v1 - Spec

**Date:** 2026-05-07
**Project:** simpleloop

**Why:** Each unattended overnight hour is an idle agent that could be making progress. ccloop already runs autonomous coding overnight but stops at human stage gates, capping each night at two or three iterations. A two-LLM manual simulation has already validated that an LLM supervisor can review work and unblock the coder without human intervention. The only blocker is automation infrastructure to remove the human from the inner stage-gate loop.

**Trigger:** Architecture briefing committed to `README.md` (2026-05-06) and the conversation that produced it, captured in `docs/ARCHITECTURE.md`. Background research validating the long-horizon premise saved at `docs/research/2026-05-07-glm-5.1-long-horizon-tasks.md` (Scenario 3 in particular: a self-reviewing harness over 8 hours produces a complete artefact where a single-shot run produces a stub).

## Goal

Build the minimum infrastructure to run a Claude-based supervisor + coding agent pair autonomously overnight on one project, coordinating through markdown files, dispatched by cron, and recovering gracefully from coder blockers and consecutive failures. v1 is proven by completing one full unattended night of work on sparkforge with at least one task closed and a coherent HANDOFF/context the next morning.

## Scope

**In:**
- `bin/simpleloop-run.sh` orchestrator: one tick per cron fire, dispatches by `STATUS:` field in HANDOFF.md, logs exit codes, three-strikes circuit breaker.
- `bin/simpleloop-setup.sh` installer: scaffolds a target project (seeds HANDOFF, context, prompts), installs the cron entry, copies the runner to `~/bin/`.
- Seed templates: `templates/HANDOFF.md`, `templates/context.md`, `templates/WORKPLAN.md`, `templates/prompts/supervisor.md`, `templates/prompts/coding-agent.md`.
- `bats-core` tests covering the orchestrator's dispatch table (all five STATUS values), the failure counter, and the setup script's idempotency.
- One real overnight run on sparkforge to demonstrate end-to-end behaviour.

**Out:**
- Multiple coding agents working in parallel on the same project (deferred; requires task-level locking).
- Push-to-remote from inside the loop (local commits only in v1).
- ccloop integration (orthogonal; revisit only if value becomes clear).
- Notification channels for `NEEDS_HUMAN` / `FATAL` (deferred to v2).
- Morning summary mode (deferred to v2).
- System-specific output validators beyond exit-code-of-`make check` (deferred to v2; sparkforge will use whatever its existing check command is).
- Periodic WORKPLAN re-grounding by the supervisor (every Nth tick, re-read WORKPLAN.md and recent context.md to detect trajectory drift). Deferred to v1.5. Why: addresses GLM-5.1's open challenge #2 (coherence over thousands of tool calls). Not blocking the first overnight, but should land before SimpleLoop runs multiple nights in series — drift is a slow failure mode that won't surface in one night.
- Self-regulating tick intervals via `NEXT_TICK_AFTER` field in HANDOFF.md (Decision 17). ~~Deferred to v1.5~~ **Implemented 2026-05-09** (`bin/simpleloop-run.sh` skip block + `tests/next_tick_after.bats` 5/5 green + prompt-template "Self-pacing" sections). Original deferral kept here as historical record.
- Cross-provider supervision (supervisor model ≠ coder model, e.g. supervisor=GPT-5, coder=Opus-4.7). Deferred to v2 / Open Questions. Why: independence-of-judgment value is real — same-model judging shares calibration. But it's a strategic question for HumanSpark beyond SimpleLoop itself.

## Decisions Made

1. **Single Claude binary, mode-switched by cron** [chosen vs. ccloop integration / two long-running daemons / parallel coders]. State on disk between invocations, no IPC, no daemon supervision. Simpler to debug because every invocation is a discrete event with full state on disk before and after. (Locked in briefing section 6.)
2. **Asynchronous turn-taking via `STATUS:` field in HANDOFF.md** [chosen vs. lock files / process coordination]. The first line of HANDOFF.md is `STATUS: READY|BLOCKED|NEEDS_HUMAN|FATAL|COMPLETE`. The orchestrator greps it and dispatches; agents write it back when they exit.
3. **WORKPLAN.md is human-authored and immutable to agents.** Both prompts forbid edits. Enforcement is by prompt only in v1; no filesystem-level lock.
4. **Bash-only implementation for v1 runtime** (user-confirmed). The orchestrator and the runner shipped to target projects use only `claude`, `git`, `bash`, `grep`, `sed`. Future Python helpers (summary mode, validators) live in v2. Installer-time tooling carve-out: see Decision 15.
5. **bats-core for testing** (user-confirmed). Native fit for bash, single dependency. Maps neatly onto the orchestrator's discrete dispatch cases.
6. **First dogfood target: sparkforge** (user-confirmed). PDF/PNG outputs are an obvious deterministic gate the supervisor can grow into in v2. v1 will rely only on the project's existing check command for gating; deeper validators are out of scope.
7. **Tight per-task review sequencing as the v1 default** [briefing recommendation, not contradicted]. Coder does one task, supervisor reviews that task before coder continues. Surfaces problems faster while the pattern is being validated.
8. **Local commits only, no push** [briefing recommendation, not contradicted]. The morning human review pulls and inspects.
9. **Deterministic checks anchored in WORKPLAN acceptance criteria + a per-project `checks.sh`** [briefing recommendation, not contradicted]. Supervisor prompt is instructed to run `checks.sh` first when the file exists, and only to exercise judgment if it passes. v1 ships the convention; the sparkforge checks.sh itself is a project-side responsibility.
10. **Three-strikes circuit breaker writes `STATUS: FATAL`** [briefing recommendation]. After three consecutive non-zero `claude` exits, the orchestrator rewrites the STATUS line and subsequent ticks short-circuit to exit 0 until the human clears it.
11. **15-minute cron interval as the default** [briefing default]. Configurable via the `simpleloop-setup.sh` second positional argument. Tighter intervals for chatty projects, longer for slow ones.
12. **Stagnation detector** [GLM-5.1-derived, added during spec amendment]. Track WORKPLAN task closures across the most recent N supervisor ticks. After N consecutive ticks with zero new closures, the orchestrator writes `STATUS: NEEDS_HUMAN`. Default N = 5. Why: three-strikes catches *failed* ticks but not the long-horizon failure mode where every tick passes review and no real progress is made — pleasantly busy, no closure. GLM-5.1's first stated open challenge ("escaping local optima earlier when incremental tuning stops paying off") is precisely this case.
13. **Pin the Claude model explicitly and log it per tick** [GLM-5.1-derived, added during spec amendment]. The orchestrator passes `--model claude-opus-4-7` to every `claude` invocation, overridable via the `SIMPLELOOP_MODEL` environment variable. Each tick's log file records the model name actually used. Default chosen as Opus 4.7 (current latest, per the active Claude Code system prompt). Why: GLM-5.1's Scenario 2 shows long-horizon plateau behaviour is model-specific (GLM-5.1 plateaus at 3.6× while Opus 4.6 keeps climbing to 4.2× still showing headroom). Implicit defaults invite silent regression when Claude Code's default model changes. Verified flags against `claude --help` 2026-05-07: `--append-system-prompt`, `--print`, `--model` all exist.

14. **Anchor cwd to PROJECT_DIR + project-scoped settings.json for permission grants** [added 2026-05-08 after the v1 dogfood on sparkforge surfaced two bugs]. The orchestrator runs `cd "$PROJECT_DIR"` before invoking claude so that (a) claude code's auto-discovery loads `$PROJECT_DIR/.claude/settings.json`; (b) the user message "Read HANDOFF.md" resolves to the project's HANDOFF; (c) claude does not walk into sibling projects under `$HOME`. Target projects must have a `.claude/settings.json` with at minimum `Edit(HANDOFF.md)`, `Edit(context.md)`, `Edit(WORKPLAN.md)` allowed — without these, the cron-fired claude (running in `--print` mode with no human to approve permission prompts) cannot mutate the loop's state files and the loop appears healthy on the outside while accomplishing nothing. The installer (Task 14, retroactive) must additively patch the target project's `.claude/settings.json` with these three allows. For deterministic protection against cross-project context bleed, the patch also adds `Read(/home/<user>/<sibling>/**)` deny patterns for known sibling project dirs — brittle but explicit. Why: the v1 dogfood revealed claude's `--print` mode auto-denies tool calls without explicit allow; combined with cwd=$HOME (cron default), the loop fired but accomplished nothing while risking sibling-context leak. Bats regression in `tests/cwd_anchoring.bats`.

15. **`jq` permitted at installer time only** [added 2026-05-08 during T28 implementation]. The installer (`bin/simpleloop-setup.sh`) uses `jq` to additively merge `.claude/settings.json` (the patch from Decision 14). The orchestrator and the generated `.simpleloop/run.sh` runner remain on the Decision 4 dependency set (no `jq`). Why: pure-bash JSON merging is fragile against whitespace, key ordering, and embedded characters; the `merge_settings_json` reference in `~/ai-coding-standards/setup.sh` uses Python for the same reason. `jq` is a single static binary, ships with most distros, is one apt-get away on the rest, and is bounded to a one-shot install operation the human triggers. The runtime constraint (Decision 4) is unchanged: nothing the cron fires touches `jq`.

16. **Tracker-reconciliation pre-flight before first tick** [added 2026-05-08 after sparkforge dogfood T30 surfaced WORKPLAN drift]. Before the loop starts on a project, the human (v1) or the supervisor on its first tick (v1.5) must sweep every open `- [ ]` task in WORKPLAN.md, reduce each Done-when to a grep / one-line check, and run it. Any task whose Done-when already passes is shipped-but-unticked: tick it (with a deviation note if the literal Done-when text differs from shipped reality) before the loop is allowed to consume the WORKPLAN as authoritative. Why: the sparkforge dogfood found 8 of 10 Stage 2b boxes open whose work had shipped weeks earlier via commits `e59755e` + `15cedff`. Without the sweep, the autonomous coder's first tick would have been "create `fill_blank_markdown.py`" — finding it already exists, BLOCKER, ticks wasted. Worse, it could have rewritten a working module. v1 implementation: document this in the supervisor prompt as "before approving any task, run its Done-when check against the codebase first; if it passes without coder activity this run, the box was stale — tick it with a `Reconciled YYYY-MM-DD` note and pick the next genuinely-open task." v1.5 implementation: orchestrator's startup hook performs the sweep automatically and writes `STATUS: NEEDS_HUMAN` if any open task already passes its Done-when. Mirror of the consumer-side rule added to `~/.claude/rules/specs.md` the same day. **v1.5 half satisfied 2026-05-09 by Decision 18 (`Check:` syntax + sweep block in `bin/simpleloop-run.sh`).**

17. **Self-regulating tick intervals via `NEXT_TICK_AFTER`** [added 2026-05-09; trigger: an external 24-hour Swift+C autonomous loop demonstrated the pattern]. The agent (supervisor or coder) may write `NEXT_TICK_AFTER: <epoch-seconds>` as a metadata line in `HANDOFF.md` (anywhere after the `STATUS:` first line). Each cron tick the orchestrator reads this field; if `now < NEXT_TICK_AFTER`, it logs `Skipping: agent requested wait until <ts>` and exits 0 without invoking `claude`. Cron remains the **floor** — the agent can request *longer* waits (e.g. "long compile running, check back in 30 min") but cannot speed cron up. Backwards-compatible: absent or unparseable field means v1 behaviour (always proceed). Skip path does NOT bump fail-count or stagnation-count — it's a deliberate quiet, not a failure or a no-op tick. Why: tight flowing work is happy with the configured cron interval, but blocked / compiling / awaiting-IO work wastes ticks at fixed cadence. Per-task self-pacing is a small adaptive lever with low blast radius. Implementation budget: ~30 lines in the orchestrator between STATUS read and dispatch case, 2 bats fixtures (future + past timestamp), one line in each prompt template. ~~Deferred to v1.5~~ **Implemented 2026-05-09**: 18-line block in `bin/simpleloop-run.sh` between halt-dispatch and active-dispatch; 5 bats tests in `tests/next_tick_after.bats` covering future / past / absent / unparseable / counter-untouched; "Self-pacing (optional)" sections appended to both prompt templates.

18. **Startup-tick Done-when sweep with optional `Check:` syntax** [added 2026-05-09; promotion of Decision 16's v1.5 implementation half]. WORKPLAN.md tasks may optionally include a `Check: <bash command>` line indented under the task. On the first tick after install (marker: `.simpleloop/sweep_done`), the orchestrator iterates open `- [ ]` tasks; for each one with a `Check:` line, it runs the command via `timeout 30 bash -c ...` with cwd=PROJECT_DIR. Any check that exits 0 on an open task triggers tracker-drift detection: STATUS is rewritten to `NEEDS_HUMAN`, a `## Tracker drift detected (timestamp)` section is appended to HANDOFF listing each affected task and its passing check, and the marker is touched so subsequent ticks do not re-sweep. Re-run on demand via `SIMPLELOOP_FORCE_SWEEP=1` or by deleting the marker. Sweep is gated on `STATUS in {READY, BLOCKED}` so halt states are not disturbed. Closed `- [x]` tasks are skipped even if their `Check:` would pass. Tasks without a `Check:` line are silently skipped — the human verifies them manually (the sweep cannot parse arbitrary natural-language Done-when sentences). Why: Decision 16's v1 manual pre-flight was the right MVP, but the sparkforge dogfood (2026-05-08) demonstrated the failure mode with high blast radius — the autonomous loop, given a stale tracker, will spend ticks "implementing" already-shipped work or worse, rewrite working code. Mechanizing the consumer-side check at orchestrator scope (not relying on supervisor honour) is the v1.5 hardening. Design choice: structured `Check:` syntax over natural-language Done-when parsing. Parsing arbitrary acceptance prose is impossible; an explicit per-task escape hatch is both safer and more honest. Implementation: ~50-line block in `bin/simpleloop-run.sh` between halt-dispatch and `NEXT_TICK_AFTER` skip; 6 bats tests in `tests/sweep.bats` covering no-Check, failing-Check, passing-Check, closed-task-ignored, marker-skip, force-flag-rerun; one paragraph in `templates/WORKPLAN.md` Conventions section documenting the syntax. **Implemented 2026-05-09.**

## Constraints

- File-based coordination only. No daemons, sockets, queues, RPC, or shared memory. Every coordination signal is a markdown file or a sed-edit to one.
- One agent at a time. The orchestrator's dispatch is exclusive: a tick is either coder mode or supervisor mode, never both.
- Agents cannot modify `WORKPLAN.md` or `prompts/`. Cannot tick STAGE GATE tasks (those remain for human review).
- Loop never pushes to remote in v1. Local commits only.
- No secrets in HANDOFF.md, context.md, or prompts. The user-level pre-commit hook blocks them.
- The orchestrator runs as the user's own crontab entry; no privileged execution, no sudo.
- v1 tracks a single project per SimpleLoop installation. No multi-project orchestration.
- **Every WORKPLAN task must carry an explicit, testable acceptance criterion.** Vague tasks ("improve the layout", "make it nicer") are rejected at workplan-generation time, not approved by the supervisor at runtime. The supervisor is exactly as reliable as the criteria; the criteria are the entire substrate of the loop's reliability. This is a hard gate for `workplan-generation` against this spec — the WORKPLAN is rebuilt or rejected, not patched, if any task lacks a criterion. (GLM-5.1 open challenge #3: "developing reliable self-evaluation for tasks where there is no numeric metric.")
- **Green-to-green incremental tasks only.** The "only commit on green" rule means SimpleLoop is structurally incapable of work that requires temporarily breaking the test suite (multi-commit refactors, structural transitions where one commit breaks tests and the next restores them). GLM-5.1's Scenario 1 explicitly relied on this kind of constraint-breaking exploration around its six structural transitions. Tasks of that shape must be split into smaller green-to-green steps at WORKPLAN time, or done outside SimpleLoop. Document this boundary in the supervisor prompt so it does not approve a coder attempting a "big bang" change.

## Prior Art

- **`README.md` (this repo):** the architecture briefing — section 8 contains a working draft of both `run.sh` and `setup.sh`. Implementation should treat the briefing as the design contract and the canonical reference for STATUS values, error handling, and the bash idioms used.
- **`docs/research/2026-05-07-glm-5.1-long-horizon-tasks.md`:** Scenario 3 (8-hour Linux desktop build with self-review harness) demonstrates the same self-review loop SimpleLoop is automating. Useful as a reference for what "good" looks like in long-horizon iteration. Scenario 1's staircase pattern (incremental tuning punctuated by structural shifts) is what the supervisor will be reviewing across.
- **`ai-coding-standards/project-template/`:** every file we have already inherited via `setup.sh --init` — `.claude/settings.json`, the testing-patterns skill, the workplan-generation skill. The workplan-generation skill is the natural next step after this spec.
- **ccloop:** the existing autonomous-coding-with-stage-gates loop. SimpleLoop is the same shape with the human stage-gate replaced by a supervisor agent. Where ccloop conventions and SimpleLoop conventions overlap (HANDOFF.md, commit hygiene), keep them aligned.
- **User-level pre-commit hook (`~/.config/git/hooks/pre-commit`):** SimpleLoop must produce commits that pass it. Means no `Co-Authored-By` lines, no personal email addresses, no obvious secrets in diffs.

## Dependencies

**Internal:**
- `templates/` — seed files copied into target projects by the setup script. Authoring these is part of v1.
- `bin/` — orchestrator and installer scripts. Authoring these is the bulk of v1.
- `tests/` — bats-core test files. Created during v1.
- `~/.claude/CLAUDE.md` (user-level) — universal AI rules already loaded; SimpleLoop's prompts inherit from this implicitly when the agent runs.

**External:**
- `claude` CLI (Claude Code) — the only AI runtime SimpleLoop calls. v1 assumes `--append-system-prompt` is the correct flag for layering the per-mode prompt; this needs verification before cron wiring.
- `git` — used by the coding agent for commits; the orchestrator does not call git directly.
- `bash` (≥ 4.0), `grep`, `sed`, `awk`, `mkdir`, `cat`, `chmod` — coreutils. Pinning is unnecessary for v1.
- `bats-core` — test framework. Installed via the user's package manager; documented in the README's "Testing" section.
- `jq` — installer-only (Decision 15). Used by `bin/simpleloop-setup.sh` for additive `.claude/settings.json` merging. Not invoked by the orchestrator or the runner.
- `cron` (or systemd-timer alternative) — trigger. v1 ships with cron defaults; systemd is interchangeable and not blocked.
- A target project that exposes a non-zero-exit check command. v1's first target is sparkforge, but the orchestrator does not hard-code anything sparkforge-specific.

## Acceptance Criteria

The following are individually testable. v1 is "done" when all are satisfied.

- `bin/simpleloop-run.sh` exists, is executable, and exits 0 on every STATUS dispatch path under bats-core fixtures.
- `bin/simpleloop-setup.sh PROJECT_DIR [INTERVAL]` creates the expected file tree (`prompts/supervisor.md`, `prompts/coding-agent.md`, `HANDOFF.md`, `context.md`, `WORKPLAN.md`, `.simpleloop/run.sh`, `.simpleloop/log/`) and installs a crontab line referencing the project's runner.
- Re-running `simpleloop-setup.sh` against an already-set-up project does not overwrite any human-authored file (idempotent).
- Three consecutive non-zero `claude` exits cause the orchestrator to rewrite `STATUS:` to `FATAL`. Subsequent ticks short-circuit to exit 0 until the human edits the file.
- Setting `STATUS:` to `NEEDS_HUMAN`, `FATAL`, or `COMPLETE` causes the orchestrator to exit 0 without invoking `claude`.
- bats-core test suite covers all five STATUS values plus the failure-counter logic and the setup script's idempotency. Tests run in under 30 seconds.
- One real overnight run on sparkforge: cron fires at the configured interval through the night; at least one WORKPLAN task is closed; HANDOFF.md and context.md are coherent and human-readable in the morning; no `STATUS: FATAL` is written; no commit triggers the user-level pre-commit hook.
- The two prompt files (`templates/prompts/supervisor.md`, `templates/prompts/coding-agent.md`) explicitly cite their constraints: WORKPLAN immutability, STAGE GATE rule, blocker-with-2-to-5-candidates pattern, evidence-cited-on-approval rule, two-rejection escalation to NEEDS_HUMAN, green-to-green-only boundary.
- After 5 consecutive supervisor ticks with zero new WORKPLAN tasks closed, the orchestrator writes `STATUS: NEEDS_HUMAN`. Verified by a bats fixture that simulates five all-pass-no-progress ticks and asserts the STATUS rewrite.
- Each tick's log file records the Claude model actually used, on a line of the form `model=<name>`. The orchestrator passes an explicit `--model` flag (default `claude-opus-4-7`) to `claude`, overridable via `SIMPLELOOP_MODEL` in the environment. Verified by a bats fixture that asserts both the flag is in the constructed command and the model line appears in the log.

## Open Questions

(All intake-phase questions resolved. The `--append-system-prompt`, `--print`, `--model` flag verification was completed against `claude --help` on 2026-05-07. No blockers for workplan-generation.)

**Open for v2 (added 2026-05-09):**

- **Cross-provider supervision: should the supervisor run on a different model provider than the coder?** Trigger: an external 24-hour Swift+C autonomous loop reportedly used Opus-4.7 + GPT-5 with the cross-provider supervisor catching things the same-model judge would have rationalised past. Independence-of-judgment value is real — same-model judging shares calibration and blind spots. Cost: second auth path, second rate-limit budget, second prompt format to maintain, second failure mode. This is a strategic question for HumanSpark (multi-provider posture beyond SimpleLoop) more than a SimpleLoop-internal one; deferred to v2 unless cross-provider work picks up elsewhere first.
