# Quickstart

This walkthrough is for a **disposable Linux development environment**, ideally an isolated account or VM without sensitive files, production credentials or network access beyond the intended model provider. It is an illustrative first-run example checked against the installer and runner interfaces, not a recorded successful live run. Model calls consume quota or money.

## Prerequisites

- Bash, Git, an operational crontab, jq, flock and standard GNU command-line tools.
- An authenticated, non-interactive Claude Code CLI. Check its location and permissions.
- Git author configuration for local commits.
- A human-authored plan, a small Git project and a deterministic check command.

Run the examples in Bash. Do not overwrite an existing runner installation or install into an important project just to try this.

## 1. Get the runner

```bash
git clone https://github.com/HumanSpark/simpleloop.git "$HOME/simpleloop"
mkdir -p "$HOME/bin"
ln -s "$HOME/simpleloop/bin/simpleloop-run.sh" "$HOME/bin/simpleloop-run.sh"
```

If either destination already exists, stop and inspect it instead of overwriting it. The installer expects its templates alongside its own source. The symlink keeps the installed runner connected to the selected checkout; pin and review the checkout before updating it.

## 2. Prepare a small project

Use a new directory. The goal is to extend a tiny shell program while preserving its existing behaviour.

```bash
mkdir "$HOME/simpleloop-demo" && cd "$HOME/simpleloop-demo" && git init
```

Create these files before running the installer:

**greet.sh**

```sh
#!/bin/sh
printf '%s\n' hello
```

**checks.sh**

```sh
#!/bin/sh
set -eu
test "$(sh greet.sh)" = hello
```

**WORKPLAN.md**

```markdown
# WORKPLAN

## Tasks

- [ ] Task 1: Extend greet.sh to accept an optional name. Done when: running sh greet.sh still prints hello, running sh greet.sh Ada prints hello Ada, and checks.sh asserts both cases and exits zero.
```

**HANDOFF.md**

```markdown
STATUS: NEEDS_HUMAN

# HANDOFF

## Current task
Task 1

## Most recent action
Initial setup. Do not dispatch until the operator resumes.

## Blocker
None.

## Notes for next agent
Preserve the existing default behaviour and add the named case.
```

**context.md**

```markdown
# Context

A disposable demonstration project. Only change the greeting program and its tests.
No external services, deployment or remote pushes are needed.
```

Make the initial gate executable, run it and commit the starting point.

```bash
chmod +x checks.sh && ./checks.sh
git add greet.sh checks.sh WORKPLAN.md HANDOFF.md context.md
git commit -m "Initialise greeting demonstration"
```

The initial gate covers the existing behaviour. The task explicitly requires a new test for the new behaviour; the fresh verifier assesses that requirement too.

## 3. Install while halted

```bash
"$HOME/simpleloop/bin/simpleloop-setup.sh" "$HOME/simpleloop-demo" 15
```

The installer creates project templates, merges project-scoped Claude permissions, creates a candidate policy, and **immediately installs a cron entry**. Because the initial HANDOFF status is NEEDS_HUMAN, the first runner tick should initialise authoritative state and halt rather than dispatch a model.

For this walkthrough remove only the newly installed demo entry using `crontab -e` before proceeding. Leave unrelated jobs intact. Do not run unattended until you have inspected the generated `.claude/settings.json`, prompts, candidate policy and wrapper. These are not OS-level containment.

Review and commit the intended setup files (including the candidate policy and any project settings that are appropriate to track). Runtime state under `.simpleloop/` is ignored. Never commit credentials.

Run a halted tick to initialise authoritative state, then inspect it:

```bash
cd "$HOME/simpleloop-demo" && ./.simpleloop/run.sh
"$HOME/simpleloop/bin/simpleloop-control.sh" show
```

Confirm NEEDS_HUMAN. If anything differs, stop and inspect rather than overriding the state.

## 4. Run controlled ticks

After reviewing permissions and the plan, configure the generated `.simpleloop/run.sh` (before its final exec) with:

```bash
export SIMPLELOOP_ARM=B
export SIMPLELOOP_GATE_REQUIREMENT=required
export SIMPLELOOP_PROFILE=thorough
```

This selects the fresh-verification path and explicitly requires a gate. Review the [configuration](CONFIGURATION.md) and the [experiment harness](EXPERIMENT-02-HARNESS.md) for the meaning of these settings.

Resume once, with a reason:

```bash
"$HOME/simpleloop/bin/simpleloop-control.sh" resume --reason "Reviewed demonstration plan and permissions"
```

Run individual ticks, inspecting state and logs between them:

```bash
./.simpleloop/run.sh
"$HOME/simpleloop/bin/simpleloop-control.sh" show
git log -5 --oneline
```

The coding agent should implement the task and request review. Subsequent ticks should run the required gate and dispatch the fresh verifier. A material defect should route back to the builder, subject to the repair limit. A blocker may require a supervisor tick instead. These are expected behaviours, not guaranteed model outcomes.

Inspect `.simpleloop/log/`, `.simpleloop/gate_result`, `.simpleloop/review/` and the authoritative state. When the loop reports completion, run your own checks and review the Git diff:

```bash
./checks.sh && sh greet.sh && sh greet.sh Ada
git log -5 --oneline
git status --short
```

The expected greetings are hello and hello Ada. A passing gate is necessary on this path, but it does not establish that the agent has fulfilled every requirement.

## 5. Operate and stop

- For scheduled operation, deliberately add the demo's exact wrapper path back to your crontab at the chosen cadence. Do not schedule until you are satisfied with the manual run. Review configuration again after rerunning setup, which regenerates the wrapper.
- To stop scheduling, remove that project's entry using `crontab -e`. This does not kill a tick already in progress. Inspect any running process before intervening.
- Use `simpleloop-control.sh show` to inspect state; use `resume --reason ...` only after addressing a halt. The audited `accept` and `set` operations have different meanings. See `simpleloop-control.sh --help` and the [authority contract](RUNNER-AUTHORITY.md).
- Editing the STATUS line in HANDOFF.md is not the operator control mechanism after initial migration. The authoritative state is in `.simpleloop/state`.

## 6. Plan and approve: `simpleloop-plan`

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

## Testing SimpleLoop itself

From the SimpleLoop checkout, with Bats installed:

```bash
bats tests/
```

A different test layer exercises the real provider, which consumes model tokens:

```bash
tools/provider_contract_preflight.sh
```

Read the script and [proposal protocol](PROPOSAL-PROTOCOL.md) before running it. Synthetic tests and live provider checks establish different things; neither alone demonstrates the quality of model judgement.

See [architecture](ARCHITECTURE-OVERVIEW.md) and [configuration](CONFIGURATION.md) for further reading.
