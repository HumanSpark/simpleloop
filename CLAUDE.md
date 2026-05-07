# SimpleLoop
<!-- ~1500 tokens — budget: 2000 small -->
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

**Free to adapt:**
- Sequencing: tight per-task review vs loose batch review (configurable via supervisor prompt).
- Trigger mechanism: cron, systemd timer, or manual loop - all interchangeable.
- Where deterministic checks live: per-project `checks.sh`, WORKPLAN acceptance criteria, or both.
- Notification channel for NEEDS_HUMAN / FATAL: RocketChat, email, desktop alert.

## How It Evolved

1. **Architecture briefing (2026-05-06):** Manual two-LLM simulation validated the supervisor-coder pattern. Briefing committed in `README.md` and conversation history in `docs/ARCHITECTURE.md`. No code yet; v1 implementation pending planning.

## Build & Run

```bash
# Install runner globally (once per machine)
cp bin/simpleloop-run.sh ~/bin/ && chmod +x ~/bin/simpleloop-run.sh

# Initialise SimpleLoop in a target project
./bin/simpleloop-setup.sh ~/myproject 15   # 15-minute cron interval

# Stop the loop on a project
crontab -l | grep -v simpleloop | crontab -

# Inspect overnight progress
cd ~/myproject && cat HANDOFF.md && tail -50 .simpleloop/log/*.log
```

## Testing

```bash
# Bats (bash automated testing system) — to be wired up during build
bats tests/
```

## Architecture

```
[cron tick]
    -> simpleloop-run.sh
        -> read STATUS from HANDOFF.md
        -> dispatch:
            BLOCKED  -> claude (supervisor mode)
            READY    -> claude (coding-agent mode)
            HALT*    -> exit 0
        -> log exit code, track consecutive failures
```

Key flow: **timer -> read STATUS -> select mode -> invoke claude with --append-system-prompt -> log -> exit**

Two modes, one binary, asynchronous turn-taking via STATUS field. Both modes read WORKPLAN.md, HANDOFF.md, context.md; both write to HANDOFF.md and context.md.

**Module contracts:** Each module's `README.md` describes purpose, public interface, dependencies. See `docs/MODULE-README-TEMPLATE.md`.

## Key Files

| File | What it does |
|------|-------------|
| `README.md` | Architecture briefing — single source for design |
| `docs/ARCHITECTURE.md` | Conversation history that produced the briefing |
| `bin/simpleloop-run.sh` | Orchestrator: one tick of the loop (to build) |
| `bin/simpleloop-setup.sh` | Installer: scaffolds SimpleLoop into a target project (to build) |
| `templates/prompts/supervisor.md` | Seed system prompt for supervisor mode (to build) |
| `templates/prompts/coding-agent.md` | Seed system prompt for coding mode (to build) |
| `templates/HANDOFF.md` | Seed handoff with STATUS: READY (to build) |
| `templates/context.md` | Seed shared notebook (to build) |
| `templates/WORKPLAN.md` | Seed workplan for the human to fill in (to build) |

## Security Boundaries

- Loop never pushes to remote in v1. Local commits only.
- Agents cannot modify WORKPLAN.md or `prompts/`.
- Coder cannot tick STAGE GATE tasks.
- No secrets in HANDOFF.md, context.md, or prompts. The pre-commit hook blocks them.
- The orchestrator runs as the user's own crontab; no privileged execution.

## Key Patterns

- **STATUS-driven dispatch:** `grep -m1 '^STATUS:' HANDOFF.md` is the single decision point per tick. Five values: `READY`, `BLOCKED`, `NEEDS_HUMAN`, `FATAL`, `COMPLETE`. The first three map to actions, the last two halt the loop.
- **Asynchronous handoff:** the absence of process coordination is the feature, not a gap. One agent writes, exits, the next tick reads. No locks, no races.
- **Three-strikes circuit breaker:** three consecutive non-zero exits write `STATUS: FATAL`. The wrapper continues to fire on cron but exits early until the human clears the flag.
- **Supervisor cites evidence:** every approval references a specific output artefact (commit hash, test report, file path). Supervisor opinion alone never approves.

## Things to Watch Out For

- Editing WORKPLAN.md or prompts/ from inside the loop breaks the design contract. Both modes are instructed not to, but enforcement is by prompt only.
- `--append-system-prompt` is the briefing's assumed flag. Verify against current Claude Code docs before wiring cron.
- `make check` must exit non-zero on failure. Some projects use `make` with `||true` patterns - check before relying on exit codes.
- `context.md` grows unboundedly without supervisor summarisation. Plan the truncation rule before the file gets unmanageable.

## Git Conventions

- Conventional commits: feat/fix/docs/refactor/test/chore/ux
- Prefix with `[R&D]` for genuine technical uncertainty (unknown outcomes, comparing alternatives, benchmarking). Explain why when abandoning an approach. Do NOT use for routine work.
- NEVER include Co-Authored-By in commit messages
