# SimpleLoop: Multi-Agent Autonomous Development Loop

**Author:** Alastair McDermott
**Date:** 2026-05-06
**Status:** Architecture briefing, ready for implementation
**Purpose:** Design for running supervisor and coding agents autonomously overnight on a single project, coordinating through markdown files and timer-driven mode switching.

---

## 1. Problem Statement

Every night without autonomous agents running is opportunity cost. You sleep eight hours; your projects could be improving for those eight hours. ccloop currently runs autonomous coding overnight but stops at human stage gates, capping each night at two or three iterations. Manual simulation of a supervisor-coder pair has validated that an LLM supervisor can review work, make decisions, and unblock the coder without human intervention. The prompts work. The system instructions work. The blocker is automation, not feasibility.

SimpleLoop is the minimal infrastructure to remove the human from the inner stage-gate loop while preserving the human-only step zero (planning) and the human-only morning review.

---

## 2. Design Constraints

These are the constraints the design must respect:

- The human owns step zero. WORKPLAN.md is created in collaboration with a planning agent, then locked. No agent rewrites the WORKPLAN.
- The supervisor cannot mark its own homework. Where possible, deterministic rules and system-specific output checks gate approval, not the supervisor's opinion alone.
- Errors must recover gracefully. If the coder gets stuck, it must be able to ask for help and resume after the supervisor responds. No silent failure, no infinite retry.
- File-based coordination only. No daemon processes, no message queues, no RPC. Markdown files and lock files are the entire coordination layer.
- Single Claude instance, two modes. One process at a time, switched by system prompt. No parallel writes to shared state.
- Termination is task-driven. Run until WORKPLAN is complete, or until a configured maximum iteration count, or until a fatal error.

---

## 3. The Two-Agent Model

### Supervisor agent
Reads WORKPLAN.md, HANDOFF.md, context.md, and any system-specific outputs (PDFs, PNGs, test reports, build logs). Decides whether the most recent work satisfies the current task. Approves and advances HANDOFF to the next task, or rejects with a specific reason. When the coder has flagged a blocker with proposed solutions, the supervisor picks one and writes the rationale.

### Coding agent
Reads WORKPLAN.md, HANDOFF.md, context.md. Implements the next task. Runs `make check` (or the project's equivalent). Commits. Updates HANDOFF.md and context.md. If it hits a blocker, it writes the blocker to HANDOFF.md with its candidate solutions and exits, leaving the supervisor to decide.

These can be the same Claude binary, invoked with different system prompts. They never run simultaneously.

---

## 4. Coordination Files

| File | Owner | Purpose |
|---|---|---|
| `WORKPLAN.md` | Human (immutable) | Task list, acceptance criteria, stage gates |
| `HANDOFF.md` | Both agents | Current state, next task, blocker flags, supervisor decisions |
| `context.md` | Both agents | Shared understanding: discoveries, gotchas, decisions made |
| `supervisor.md` | Human (immutable) | System prompt for supervisor mode |
| `coding-agent.md` | Human (immutable) | System prompt for coding mode |
| `.simpleloop.lock` | Runtime | Indicates which mode is active or last completed |

The HANDOFF.md is the bookmark. It always answers: which task are we on, what just happened, what should happen next, and is anything blocked.

The context.md is the shared notebook. It accretes through the night. Both agents read it before acting and append to it after acting. By morning, it tells the story of what happened.

---

## 5. The Loop

### High-level flow

```
[planning phase 0: human + planning agent → WORKPLAN.md, seed HANDOFF.md, seed context.md]

[autonomous loop, every N minutes:]
    timer fires
    read STATUS from HANDOFF.md
    halt if NEEDS_HUMAN / FATAL / COMPLETE
    dispatch EXACTLY ONE mode this tick, chosen by STATUS:

        STATUS = READY  → run Claude in coding mode
            reads WORKPLAN, HANDOFF, context
            implements one task, runs make check, commits
            on completion: writes "Task N done (commit X). Awaiting review.",
                sets STATUS: BLOCKED     (hands the finished work off for review)
            on a blocker:  writes problem + 2-5 candidate solutions,
                sets STATUS: BLOCKED     (hands off for a decision)
            exits

        STATUS = BLOCKED → run Claude in supervisor mode
            reads WORKPLAN, HANDOFF, context, outputs, recorded gate verdict
            a BLOCKED handoff is EITHER a completion-claim OR a stuck-coder blocker
            decides: approve / reject / unblock / escalate / done
            sets STATUS: READY       (coder advances, or retries on reject)
                or NEEDS_HUMAN / COMPLETE
            writes HANDOFF, context; exits

    sleep until next timer tick

[termination: STATUS = COMPLETE (WORKPLAN done), or NEEDS_HUMAN/FATAL, or max iterations]

[morning: human reads HANDOFF and context, reviews commits, decides next steps]
```

### Sequencing options

Two reasonable sequencings, both viable:

**Tight loop (per-task review):** Coder does one task, supervisor reviews that task before coder continues. Slower per task but tighter feedback. Better for high-risk work where a wrong direction compounds.

**Loose loop (batch review):** Coder runs N tasks, supervisor reviews them as a batch. Faster overall throughput. Better for well-specified tasks where most will pass review.

The simplest implementation supports either by adjusting the supervisor prompt: "review the most recent task" versus "review all uncommitted work since last review."

### Blocker handling

`STATUS: BLOCKED` is the coder's only handoff signal, and it carries two meanings: a **completed task awaiting review** (the common path, every tick a task finishes) and a **genuine blocker** the coder cannot resolve alone. Both route to the supervisor on the next tick; the supervisor tells them apart from the HANDOFF note (a completion-claim names a commit; a blocker carries candidate solutions) and answers a completion-claim with APPROVE/REJECT, a blocker with UNBLOCK. The coder never sets `STATUS: READY` (only the supervisor does, after judging), which is what structurally prevents finished work from advancing unreviewed. The blocker case is detailed below.

When the coding agent hits a problem it cannot resolve unilaterally:

1. Coder writes to HANDOFF.md: a blocker section with the problem, the context, and two to five candidate solutions with brief reasoning.
2. Coder sets a `STATUS: BLOCKED` flag at the top of HANDOFF.md and exits.
3. On the next timer tick, supervisor sees the blocked flag, reads the candidate solutions, picks one, writes the decision and rationale to HANDOFF.md, clears the blocked flag, sets `STATUS: READY`, and exits.
4. On the next tick after that, coder sees READY, reads the supervisor's decision, implements it, continues.

This is asynchronous. Coder and supervisor never run at the same time. The lock file (or simply the STATUS field in HANDOFF) tells each invocation what to do.

### Speed profiles (v2)

`SIMPLELOOP_PROFILE` selects a preset of four toggles that trade time/cost against scrutiny. The resolver runs before every dispatch, logs `profile=` and `profile_toggles=` to the tick log (a wrong profile is loud, never silent), and refuses to dispatch on an unknown value (`exit 2`).

| Profile | `GATE_RELAX` | `SUPERVISOR_BATCH` | `TERSE` | `OVERSEER_CADENCE` |
|---|---|---|---|---|
| `thorough` | 0 | 0 | 0 | frequent |
| `balanced` *(default)* | 0 | 0 | 1 | periodic |
| `fast` | 0 | 1 | 1 | rare |
| `max` | 1 | 1 | 1 | rare |

- **`GATE_RELAX`** — `1` only in `max`: permits the tiered (relaxed) deterministic gate. Forbidden in every other profile. `max` additionally requires an explicit ack token (v2 Stage 3).
- **`SUPERVISOR_BATCH`** — `1` rations LLM judgment (batched review) in `fast`/`max`; `0` keeps per-task supervisor judgment (the v1 quality floor).
- **`TERSE`** — `1` requests terser structured supervisor output (a Pareto-positive lever); `thorough` keeps it `0` for the richest audit trail.
- **`OVERSEER_CADENCE`** — a qualitative mode (`frequent`/`periodic`/`rare`), not a number; the numeric cadence is calibrated from below in a later v2 stage.

**Precedence:** an explicit per-toggle env var (e.g. `SIMPLELOOP_GATE_RELAX=1`) always wins over the profile preset. Absent/empty `SIMPLELOOP_PROFILE` resolves to `balanced`.

**Escape hatch:** `SIMPLELOOP_PROFILE=thorough` reproduces the v1-equivalent quality floor (per-task judgment, strict gate, verbose audit trail). This line is also surfaced in the installer's "Next steps" output.

The toggles are resolved, exported, and logged today; their *consumers* (neutral gate, Overseer, tiered checks) land across v2 Stages 2-4. Spec: `docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md` (Decisions 4-5).

---

## 6. Architectural Options Considered

### Option A: ccloop with supervisor agent injection
Modify ccloop to run a supervisor agent at stage gates instead of waiting for a human. **Rejected for v1** because it couples SimpleLoop to ccloop's internals and inherits its complexity. May revisit if ccloop integration becomes valuable later.

### Option B: Two long-running processes with IPC
A coder daemon and a supervisor daemon, communicating via sockets or queues. **Rejected** because it adds operational complexity (process management, restarts, port allocation) without solving any problem better than file-based coordination.

### Option C: Single Claude binary, mode-switched by cron (chosen)
One Claude invocation per mode per timer tick. State lives in markdown files. Simplest possible implementation. Easy to debug because every invocation is a discrete event with full state on disk before and after.

### Option D: Multiple coders working in parallel on the same project
Two or three coding agents tackling different tasks simultaneously, with the supervisor coordinating. **Out of scope for v1** because it requires task-level locking, branch management, and merge resolution. Useful future direction once SimpleLoop is proven.

### Option E: Supervisor as deterministic rules instead of LLM
Replace the LLM supervisor with hard-coded checks: tests pass, files exist, lint clean. **Rejected as the only mechanism** because the value of an LLM supervisor is judgment about ambiguous cases. **Adopted as a complement:** the supervisor prompt should defer to deterministic checks where they exist, and only exercise judgment where they do not.

---

## 7. Risks and Mitigations

**Risk: supervisor approves bad work.** The supervisor LLM might rationalise approval of work that does not actually meet acceptance criteria.

*Mitigation:* The supervisor prompt requires it to cite specific evidence from output files for each approval. System-specific deterministic checks (does the PDF exist, do tests pass, does the file contain expected content) gate approval before the supervisor's judgment is even consulted. The morning human review is the final backstop.

**Risk: coder and supervisor get into a loop.** Coder proposes solution, supervisor rejects, coder proposes the same solution differently, supervisor rejects again.

*Mitigation:* HANDOFF.md tracks a rejection counter per task. After two rejections on the same task (i.e. on what would be the supervisor's third rejection), the supervisor sets `STATUS: NEEDS_HUMAN` instead of writing another rejection — the supervisor is the agent reading and incrementing the counter, so it is the agent positioned to escalate. The coder retries on rejection and never reads the counter directly. The human sees the escalation in the morning.

**Risk: context.md grows unboundedly.** Both agents append, the file gets too large to read efficiently.

*Mitigation:* Supervisor's responsibilities include summarising older context.md entries when the file exceeds a threshold. Old entries get compressed into a "previous decisions" section.

**Risk: a single bad commit breaks the build for the rest of the night.**

*Mitigation:* `make check` runs after every commit. If it fails, the commit is reverted and the failure is logged to HANDOFF as a blocker. The next supervisor invocation handles it.

**Risk: API rate limits or outages cause silent failure.**

*Mitigation:* The orchestrator script logs the exit code of each Claude invocation. If three consecutive invocations exit non-zero, the loop pauses and writes a `STATUS: FATAL` to HANDOFF. Cron continues to fire but the wrapper script exits early until you clear the fatal flag.

---

## 8. The Simplest Version

> **Note (2026-05-09):** The sketches below are the original architecture
> briefing from 2026-05-06. The production code under `bin/` has matured
> beyond them in several places — stricter STATUS dispatch, jq-based
> settings.json merge, `--migrate` flag, `NEXT_TICK_AFTER` self-pacing,
> templates extracted from heredocs into `templates/`, and more. The
> live contract is the code in `bin/simpleloop-run.sh` and
> `bin/simpleloop-setup.sh`, plus the spec at
> `docs/plans/2026-05-07-simpleloop-v1.md`. A line-by-line audit mapping
> every §8 idiom to its production location and enforcing test lives in
> `context.md` under "2026-05-09 README §8 sketch idiom audit".

### What you need on disk

```
~/project/
├── WORKPLAN.md          # human-authored, immutable
├── HANDOFF.md           # initial seed, then agent-managed
├── context.md           # initial seed, then agent-managed
├── prompts/
│   ├── supervisor.md    # system prompt for supervisor mode
│   └── coding-agent.md  # system prompt for coding mode
└── .simpleloop/
    ├── run.sh           # the orchestrator script
    └── log/             # one log file per timer tick
```

### The orchestrator script

```bash
#!/usr/bin/env bash
#
# Name: simpleloop run.sh
# Purpose: Single tick of the SimpleLoop autonomous agent system.
#          Decides which mode to run based on HANDOFF.md status,
#          invokes Claude with the appropriate system prompt,
#          logs the result.
# Project: SimpleLoop
# Date: 2026-05-06

set -euo pipefail

PROJECT_DIR="${SIMPLELOOP_PROJECT:-$HOME/project}"
PROMPTS_DIR="$PROJECT_DIR/prompts"
LOG_DIR="$PROJECT_DIR/.simpleloop/log"
HANDOFF="$PROJECT_DIR/HANDOFF.md"

cd "$PROJECT_DIR"
mkdir -p "$LOG_DIR"

TIMESTAMP=$(date +%Y%m%d-%H%M%S)
LOG_FILE="$LOG_DIR/$TIMESTAMP.log"

# Read the current STATUS line from HANDOFF.md.
# Expected values: READY, BLOCKED, NEEDS_HUMAN, FATAL, COMPLETE
STATUS=$(grep -m1 '^STATUS:' "$HANDOFF" | awk '{print $2}' || echo "UNKNOWN")

echo "[$(date)] SimpleLoop tick: STATUS=$STATUS" | tee -a "$LOG_FILE"

# Halt conditions: do nothing if the loop should not continue.
case "$STATUS" in
    NEEDS_HUMAN|FATAL|COMPLETE)
        echo "Halt status detected. Skipping this tick." | tee -a "$LOG_FILE"
        exit 0
        ;;
esac

# Decide which mode to run.
# BLOCKED means the coder is waiting for the supervisor.
# READY (or anything else) means the coder runs next.
if [ "$STATUS" = "BLOCKED" ]; then
    MODE="supervisor"
    PROMPT_FILE="$PROMPTS_DIR/supervisor.md"
else
    MODE="coding-agent"
    PROMPT_FILE="$PROMPTS_DIR/coding-agent.md"
fi

echo "Running mode: $MODE" | tee -a "$LOG_FILE"

# Invoke Claude with the chosen system prompt.
# --append-system-prompt loads the mode-specific instructions on top of
# Claude Code's defaults. The user message is a minimal trigger; all the
# real instructions live in the system prompt and the markdown files.
claude \
    --append-system-prompt "$(cat "$PROMPT_FILE")" \
    --print \
    "Begin $MODE work. Read HANDOFF.md, context.md, and WORKPLAN.md. Act according to your system prompt." \
    >>"$LOG_FILE" 2>&1

EXIT_CODE=$?
echo "Mode $MODE exited with code $EXIT_CODE" | tee -a "$LOG_FILE"

# If three consecutive ticks fail, write FATAL to HANDOFF so subsequent
# ticks halt until the human investigates.
FAIL_COUNT_FILE="$PROJECT_DIR/.simpleloop/fail_count"
if [ "$EXIT_CODE" -ne 0 ]; then
    COUNT=$(cat "$FAIL_COUNT_FILE" 2>/dev/null || echo 0)
    COUNT=$((COUNT + 1))
    echo "$COUNT" > "$FAIL_COUNT_FILE"
    if [ "$COUNT" -ge 3 ]; then
        sed -i 's/^STATUS:.*/STATUS: FATAL/' "$HANDOFF"
        echo "Three consecutive failures. STATUS set to FATAL." | tee -a "$LOG_FILE"
    fi
else
    rm -f "$FAIL_COUNT_FILE"
fi

exit 0
```

### The setup script

This is the script you run once to install SimpleLoop into a project.

```bash
#!/usr/bin/env bash
#
# Name: simpleloop-setup.sh
# Purpose: Initialise SimpleLoop in a project directory. Creates the
#          required files, seeds them with starter content, and installs
#          a cron entry that runs the loop on the requested interval.
# Project: SimpleLoop
# Date: 2026-05-06
#
# Usage: ./simpleloop-setup.sh /path/to/project [interval_minutes]
#        Default interval is 15 minutes.

set -euo pipefail

PROJECT_DIR="${1:?Usage: simpleloop-setup.sh PROJECT_DIR [INTERVAL_MINUTES]}"
INTERVAL="${2:-15}"

PROJECT_DIR=$(cd "$PROJECT_DIR" && pwd)

mkdir -p "$PROJECT_DIR/prompts" "$PROJECT_DIR/.simpleloop/log"

# Seed WORKPLAN.md only if it does not exist; the human owns this file.
if [ ! -f "$PROJECT_DIR/WORKPLAN.md" ]; then
    cat > "$PROJECT_DIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

This file is human-authored and immutable to agents.
Replace this content with the actual plan during the planning phase.

## Tasks

- [ ] Task 1: short description and acceptance criteria
- [ ] Task 2: short description and acceptance criteria
EOF
fi

# Seed HANDOFF.md with the initial state.
if [ ! -f "$PROJECT_DIR/HANDOFF.md" ]; then
    cat > "$PROJECT_DIR/HANDOFF.md" <<'EOF'
STATUS: READY

# HANDOFF

## Current task
Task 1 (replace during planning).

## Most recent action
None yet. Loop has not started.

## Blocker
None.

## Notes for next agent
Read WORKPLAN.md and begin Task 1.
EOF
fi

# Seed context.md with a minimal frame.
if [ ! -f "$PROJECT_DIR/context.md" ]; then
    cat > "$PROJECT_DIR/context.md" <<'EOF'
# Context

## Project overview
Replace during planning.

## Known gotchas
None recorded yet.

## Decisions made during the loop
(Agents append here.)
EOF
fi

# Seed supervisor prompt.
if [ ! -f "$PROJECT_DIR/prompts/supervisor.md" ]; then
    cat > "$PROJECT_DIR/prompts/supervisor.md" <<'EOF'
You are the supervisor agent in a SimpleLoop autonomous development system.

Your job:
1. Read WORKPLAN.md, HANDOFF.md, context.md, and any output artefacts
   the project produces (PDFs, build logs, test reports).
2. If HANDOFF.md STATUS is BLOCKED, read the coder's candidate solutions,
   pick one, and write your decision and rationale to HANDOFF.md. Set
   STATUS to READY. Append your reasoning to context.md.
3. If STATUS is not BLOCKED, review the most recent commit. Verify
   acceptance criteria for the current task. If satisfied, advance
   HANDOFF.md to the next task. If not, write a specific rejection with
   evidence to HANDOFF.md and set STATUS to BLOCKED so the coder retries.
4. Cite specific evidence for every approval. Do not approve based on
   general impression.
5. After two rejections on the same task, set STATUS to NEEDS_HUMAN.
6. If WORKPLAN.md is fully complete, set STATUS to COMPLETE.

Do not modify WORKPLAN.md. Do not write code. Do not run the project.
You read, judge, and update HANDOFF.md and context.md only.
EOF
fi

# Seed coding-agent prompt.
if [ ! -f "$PROJECT_DIR/prompts/coding-agent.md" ]; then
    cat > "$PROJECT_DIR/prompts/coding-agent.md" <<'EOF'
You are the coding agent in a SimpleLoop autonomous development system.

Your job:
1. Read WORKPLAN.md, HANDOFF.md, context.md.
2. Identify the current task from HANDOFF.md.
3. Implement the task. Run the project's check command (make check or
   equivalent). Commit when green.
4. Update HANDOFF.md with what you did and what should happen next.
   Append discoveries and gotchas to context.md.
5. If you hit a problem you cannot resolve unilaterally, do not guess.
   Write the problem to HANDOFF.md with two to five candidate solutions,
   each with brief reasoning. Set STATUS to BLOCKED. Exit.
6. Do not modify WORKPLAN.md. Do not modify prompts/.
7. Never check off STAGE GATE tasks. Those remain for human review.

Commit messages: one concern per commit, present-tense imperative,
referencing the task identifier from WORKPLAN.md.
EOF
fi

# Install the runner script.
RUN_SCRIPT="$PROJECT_DIR/.simpleloop/run.sh"
cat > "$RUN_SCRIPT" <<EOF
#!/usr/bin/env bash
# Generated by simpleloop-setup.sh on $(date +%Y-%m-%d)
export SIMPLELOOP_PROJECT="$PROJECT_DIR"
exec "$HOME/bin/simpleloop-run.sh"
EOF
chmod +x "$RUN_SCRIPT"

# Install or update the cron entry.
CRON_LINE="*/$INTERVAL * * * * $RUN_SCRIPT"
( crontab -l 2>/dev/null | grep -v "$RUN_SCRIPT" ; echo "$CRON_LINE" ) | crontab -

echo "SimpleLoop installed in $PROJECT_DIR."
echo "Cron interval: every $INTERVAL minutes."
echo "Edit prompts/, WORKPLAN.md, and context.md to begin."
echo "Tail logs: tail -f $PROJECT_DIR/.simpleloop/log/*.log"
```

### To start using it

```bash
mkdir -p ~/bin && cp run.sh ~/bin/simpleloop-run.sh && chmod +x ~/bin/simpleloop-run.sh && ./simpleloop-setup.sh ~/myproject 15
```

That installs the runner globally, sets up your project, and starts the cron job firing every 15 minutes.

To stop the loop on a project:

```bash
crontab -l | grep -v simpleloop | crontab -
```

To check on overnight progress:

```bash
cd ~/myproject && cat HANDOFF.md && tail -50 .simpleloop/log/*.log
```

---

## 9. What to Build Next

Once SimpleLoop v1 is running on one project and proven for a few nights, the obvious extensions are:

- **System-specific output validators** invoked by the supervisor before its judgment kicks in. For SparkForge, this means PDF and PNG checks. For ClearMail, test pass-rate thresholds. For HumanSpark.ai, Playwright visual diffs.
- **Multiple coding agents in parallel** with task-level locking, once you have a project where parallelism would actually help.
- **Notifications** when STATUS hits NEEDS_HUMAN or FATAL: a RocketChat message, a desktop alert, an email.
- **Morning summary generation** as a third mode: at a fixed time, run Claude in summary mode to produce a one-page report of overnight progress for you to read with coffee.
- **Integration with ccloop** if and only if there is a clear value in sharing infrastructure. Likely not.

---

## 10. Open Questions

- What sequencing default (tight per-task vs loose batch) should v1 ship with? Recommendation: tight per-task, because it surfaces problems faster while you are still validating the pattern.
- Where should the supervisor's deterministic checks live? In the supervisor prompt, in a separate `checks.sh` script, or in WORKPLAN's acceptance criteria? Recommendation: WORKPLAN acceptance criteria for human-readable contract, plus a per-project `checks.sh` for runnable validation, with the supervisor prompt instructed to run `checks.sh` first.
- Should the loop be allowed to push to remote, or only commit locally? Recommendation: local commits only in v1. You pull and review in the morning.

---

## 11. Plan and Approve: `simpleloop-plan`

You do not have to write the WORKPLAN yourself. Give a rough problem statement, a
frontier model investigates the repository read-only, and you get back a spec, a
SimpleLoop-ready WORKPLAN and a one-minute approval capsule. You answer GO, MODIFY or
DEFER.

Install once. Use a symlink, not a copy, because the tool finds its prompt and schema
through the symlink:

```bash
ln -s ~/simpleloop/bin/simpleloop-plan.py ~/bin/simpleloop-plan
```

The loop:

```bash
simpleloop-plan new --project ~/myproject "The unattended failure handling still seems incomplete. Figure out what actually needs changing."
simpleloop-plan modify <id> "don't change the systemd units"   # re-plans; your note overrides
simpleloop-plan go <id>                                          # writes WORKPLAN.md + docs/plans/<date>-<slug>.md
simpleloop-plan defer <id> "after year-end"
simpleloop-plan list --project ~/myproject
```

What GO does: it writes `WORKPLAN.md` and the spec into the project, uncommitted, and
prints the commit command and the start command. What GO does **not** do: commit, push,
or start the loop. It refuses when the loop is live, when HEAD moved since planning
(`--stale-ok`), and when an existing WORKPLAN still has open tasks (`--replace`).

Proposals live in the target project's `.simpleloop/proposals/<id>/`, one `rN/`
directory per revision, and that directory ignores itself so it is never committed. The
planner runs with no inherited permissions, no MCP tools, no write tool and a read-only
git allow-list. The repository is snapshotted before and after each run, and a change
discards the proposal (exit 3). Writes outside the repository are not detected.
Planning spends Max quota and is recorded as mode `planner` in the usage log, so it
counts against the loop's daily token budget.

Exit codes: 0 produced, 2 lint or decision refused, 3 project changed during planning,
4 planner failed. Model: `SIMPLELOOP_MODEL_PLANNER` (default `claude-opus-5-5`).
Timeout: `SIMPLELOOP_PLAN_TIMEOUT` (default 1800s). One automatic lint-repair pass is
on by default; set `SIMPLELOOP_PLAN_REPAIR=0` to turn it off. Proof against real
claude: `tools/planner_contract_preflight.sh` (isolation) and `tools/planner_smoke.sh`
(one end-to-end plan). Spec: `docs/plans/2026-09-30-plan-and-approve-front-end.md`.
