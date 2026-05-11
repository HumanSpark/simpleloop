# SimpleLoop
<!-- ~1900 tokens — budget: 2000 small -->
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
- Only commit on green `make check` (or project equivalent). Local commits only in v1, no push.
- Supervisor cannot mark its own homework: deterministic checks gate approval before LLM judgment.
- Blockers are conversations, not failures: coder writes 2-5 candidate solutions, supervisor picks one.
- Bash-only at runtime (D4); `jq` permitted at install time only (D15).

**Free to adapt:**
- Sequencing: tight per-task review vs loose batch review (configurable via supervisor prompt).
- Trigger mechanism: cron, systemd timer, or manual loop - all interchangeable.
- Where deterministic checks live: per-project `checks.sh`, WORKPLAN acceptance criteria, or both.
- Notification channel for NEEDS_HUMAN / FATAL: RocketChat, email, desktop alert.

## How It Evolved

1. **Architecture briefing (2026-05-06):** Manual two-LLM simulation validated the supervisor-coder pattern. Briefing in `README.md` §8 (sketches), conversation history in `docs/ARCHITECTURE.md`.
2. **v1 implementation (2026-05-07 → 2026-05-08):** Stages 1-4 shipped (templates, orchestrator, installer, bats suite). Spec at `docs/plans/2026-05-07-simpleloop-v1.md` with Decisions D1-D13. Suite green at 19 tests; class-level inoculation discipline added (Task 27 spec invariant audit).
3. **v1 dogfood + v1.5 hardening (2026-05-08 → 2026-05-09):** Sparkforge dogfood surfaced the cwd-anchoring + permissions bug class (→ D14, D15) and tracker drift class (→ D16). Subsequent session pulled the entire v1.5 backlog forward: D17 NEXT_TICK_AFTER self-pacing, `--migrate` flag, README §8 idiom audit, D18 startup-tick Done-when sweep, D19 periodic supervisor regrounding. Bats suite at 50 tests, ~5s.
4. **v1.6 D20 (2026-05-10):** Cross-tracker citation rot detection shipped as Decision 20 - opt-in `Cites:` syntax under WORKPLAN tasks, four rot checks (missing/archived/missing-id/closed), startup-once + periodic cadence (`SIMPLELOOP_CITES_EVERY=10`), halt-on-rot. Trigger: sparkforge 18i/18j/18k surviving as fake blockers across 2-3 simpleloop sessions despite supersession by Forge Patterns Phase F. Bats suite 50 -> 58.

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
bats tests/   # 58 tests across 13 files in ~5s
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
        -> dispatch:
            BLOCKED  -> claude (supervisor mode)
            READY    -> claude (coding-agent mode)
        -> on Nth supervisor tick: REGROUNDING instruction (D19)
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
| `templates/prompts/supervisor.md` | Seed system prompt for supervisor mode |
| `templates/prompts/coding-agent.md` | Seed system prompt for coding mode |
| `templates/HANDOFF.md` | Seed handoff with STATUS: READY |
| `templates/context.md` | Seed shared notebook |
| `templates/WORKPLAN.md` | Seed workplan, documents optional `Check:` (D18) and `Cites:` (D20) syntax |
| `templates/settings-patch.json` | jq patch for project `.claude/settings.json` (D14/D15) |
| `tests/*.bats` | 58 tests across 13 files |
| `WORKPLAN.md` | The v1 build plan (not the loop's per-target WORKPLAN) |
| `HANDOFF.md` | Session bookmark for multi-session work — read first on resume |
| `context.md` | Shared notebook for cross-session decisions and audit tables |

## Security Boundaries

- Loop never pushes to remote in v1. Local commits only.
- Agents cannot modify WORKPLAN.md or `prompts/`.
- Coder cannot tick STAGE GATE tasks.
- No secrets in HANDOFF.md, context.md, or prompts. The pre-commit hook blocks them.
- The orchestrator runs as the user's own crontab; no privileged execution.
- WORKPLAN's optional `Check:` line (D18) runs as bash with cwd=PROJECT_DIR, no sandboxing — WORKPLAN is human-authored and immutable, but do not put destructive commands there.

## Key Patterns

- **STATUS-driven dispatch:** `grep -m1 '^STATUS:' HANDOFF.md` is the single decision point per tick. Five values: `READY`, `BLOCKED`, `NEEDS_HUMAN`, `FATAL`, `COMPLETE`. The first two map to active dispatch, the last three halt the loop.
- **Asynchronous handoff:** the absence of process coordination is the feature, not a gap. One agent writes, exits, the next tick reads. No locks, no races.
- **Three-strikes circuit breaker:** three consecutive non-zero exits write `STATUS: FATAL`. The wrapper continues to fire on cron but exits early until the human clears the flag.
- **Supervisor cites evidence:** every approval references a specific output artefact (commit hash, test report, file path). Supervisor opinion alone never approves.
- **Cwd anchoring (D14):** orchestrator `cd`'s to PROJECT_DIR before claude so claude's auto-discovery loads the project's `.claude/settings.json` with the loop's permission grants. Without this, the cron-fired claude in `--print` mode appears healthy while accomplishing nothing.
- **Done-when sweep (D18):** on first tick after install, run any optional `Check: <bash command>` lines under open `- [ ]` tasks. If a check passes on an open task, the work is shipped-but-unticked: STATUS rewrites to `NEEDS_HUMAN`, drift section appended to HANDOFF. Marker `.simpleloop/sweep_done`; force re-sweep via `SIMPLELOOP_FORCE_SWEEP=1`.
- **NEXT_TICK_AFTER self-pacing (D17):** agents may write `NEXT_TICK_AFTER: <epoch>` to request longer waits. Cron is the floor; agents can request later, never sooner. Skip path is silent — no fail-count or stagnation increment.
- **Periodic regrounding (D19):** every Nth supervisor tick (default `SIMPLELOOP_REGROUND_EVERY=10`; `0` disables), a `REGROUNDING TICK` instruction is appended to the user message. Supervisor re-reads WORKPLAN top + last 30 context entries, surfaces cumulative drift evidence, considers `NEEDS_HUMAN`.
- **Cross-tracker citation rot detection (D20):** opt-in `Cites: <path>[#<task-id>]` syntax under WORKPLAN tasks. Four rot reasons checked first-match-wins: missing-file, file-archived (`> **ARCHIVED YYYY-MM-DD` header in first 20 lines), task-id-missing, task-already-closed. Cadence: startup-once (marker `.simpleloop/cites_checked_once`, force re-run via `SIMPLELOOP_FORCE_CITES=1`) plus periodic (every `SIMPLELOOP_CITES_EVERY=10` ticks; `0` disables periodic). On rot: `STATUS: NEEDS_HUMAN` plus a "Cross-tracker citation rot detected" markdown table appended to HANDOFF. Loud-failure default per `.claude/rules/safe-defaults.md`.

## Things to Watch Out For

- Cron sets cwd=$HOME by default; the orchestrator's `cd "$PROJECT_DIR"` is load-bearing (D14) — the v1 dogfood surfaced this exact bug.
- Editing WORKPLAN.md or prompts/ from inside the loop breaks the design contract. Both modes are instructed not to, but enforcement is by prompt only — v2 candidate.
- `make check` must exit non-zero on failure. Some projects use `make` with `||true` patterns — check before relying on exit codes.
- `context.md` grows unboundedly without supervisor summarisation. Plan the truncation rule before the file gets unmanageable.
- WORKPLAN's optional `Check:` runs `timeout 30 bash -c <cmd>` — keep checks fast and side-effect-free; pure greps and file existence are ideal.
- `grep -c X file || echo 0` is an antipattern: `grep -c` always emits "N" even on no match, so the `||` fallback double-emits ("0\n0"). Use `|| true` and let grep's count stand.
- Stage-gate verification on the human side fails the same way ad-hoc human checks always fail: humans pattern-match on category, not identity. A gate that says "confirm the test email arrived" can match an unrelated test email already in the inbox. WORKPLAN stage gates must (a) include a unique signature in the evidence (UUID, timestamped subject) and (b) prefer machine-verified-then-human-ack over human-performs-the-test. Authoring discipline lives in `templates/WORKPLAN.md` under "Stage gates". Trigger: voxmachina 2026-05-11 dogfood — a Jane Doe @ example.com test email was conflated with a voxmachina smoke that had not actually been sent.
- Supervisor confabulation has a specific shape: it explains state changes (STATUS flips, counter resets) by invoking plausible-sounding orchestrator mechanisms the supervisor did not actually observe. Same 2026-05-11 session: supervisor explained STATUS=NEEDS_HUMAN → BLOCKED via the regrounding mechanism, which `bin/simpleloop-run.sh:102-107` cannot do — halt fires before regrounding. The supervisor prompt now forbids inventing mechanisms; unknowns must be stated as unknowns.

## Git Conventions

- Conventional commits: feat/fix/docs/refactor/test/chore/ux
- Prefix with `[R&D]` for genuine technical uncertainty (unknown outcomes, comparing alternatives, benchmarking). Explain why when abandoning an approach. Do NOT use for routine work.
- NEVER include Co-Authored-By in commit messages
