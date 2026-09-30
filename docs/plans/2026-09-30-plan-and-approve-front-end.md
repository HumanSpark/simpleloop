# Spec - Plan-and-Approve Front End

**Date:** 2026-09-30 | **Status:** PROPOSED (awaiting owner GO / MODIFY / DEFER)
**WORKPLAN:** `docs/plans/2026-09-30-plan-and-approve-front-end-WORKPLAN.md`
Why: writing a detailed WORKPLAN by hand is the owner's bottleneck; a rough request should be enough.
Trigger: owner request in an interactive Claude Code session, 2026-09-30 ("Add the Plan-and-Approve Front End"), approved GO the same day.

## Goal

The owner gives a rough problem statement. A frontier model investigates the target
repository read-only and returns three things: a machine-facing spec, a SimpleLoop-ready
WORKPLAN, and an approval capsule the owner can read in about one minute. The owner then
answers GO, MODIFY or DEFER. GO puts the WORKPLAN in place and stops there. It does not
start the loop.

```
rough request -> simpleloop-plan new -> planner (claude -p, read-only, structured output)
  -> deterministic lint -> .simpleloop/proposals/<id>/rN/{spec.md, WORKPLAN.md, capsule.md}
  -> owner: go | modify "<note>" | defer "<why>"
  -> GO: WORKPLAN.md + docs/plans/<date>-<slug>.md written, uncommitted; next command printed
```

## Scope

**In:**
- `bin/simpleloop-plan.py`, an operator CLI with subcommands `new`, `modify`, `go`,
  `defer`, `list` and `show`.
- `templates/prompts/planner.md`, the planner role prompt. It sits beside the
  coding-agent, supervisor and verifier prompts.
- `templates/planner-schema.json`, the structured-output schema. The capsule is rendered
  from its fields, so the capsule format is enforced by code, not by prose.
- A deterministic plan lint that encodes the workplan-generation refuse-to-emit rules.
- A read-only guard: HEAD and the worktree tree OID are snapshotted before and after the
  planner runs.
- `tools/planner_contract_preflight.sh` (proven against real claude) and
  `tools/planner_smoke.sh` (one real end-to-end run).
- bats tests. README and CLAUDE.md rows.

**Out:**
- Starting, scheduling or resuming the loop. GO never touches crontab or `.simpleloop/state`.
- Commits and pushes. GO leaves its files uncommitted.
- Any change to `bin/simpleloop-run.sh`, `bin/simpleloop-setup.sh`, `bin/simpleloop-control.sh`
  or contracts v2-v7.
- Notifications (email, opq, chat), dashboards, job databases, queues and daemons.
- Parallel planners and multi-agent investigation. The `Agent` tool is not given to the planner.
- Running tests, `Check:` lines or any agent-authored command during planning.
- Provider routing for the planner. It uses Anthropic only, with the model set by env.
- A new repository or a new skill.

## Decisions Made

- **D1 Add-on inside simpleloop, not a new repo.** The planner is a fifth role prompt
  beside the existing four. It reuses the bats harness, the preflight pattern, the install
  path, and the WORKPLAN format it produces. A new repo would need a tier decision, its own
  CLAUDE.md and test harness, and a cross-repo contract on the WORKPLAN format, and it
  would buy nothing yet. Revisit if the fleet-orchestrator layer in
  `docs/execution-engine-background.md` ("SimpleLoop should become the execution
  substrate") is ever built. That layer, not simpleloop, would own the owner inbox.
- **D2 Python stdlib, operator-side.** D4 ("bash-only at runtime") governs the cron runner.
  This tool is invoked by the operator, as `bin/simpleloop-review.py` already is, and it
  must parse JSON, which jq is not permitted to do at runtime.
- **D3 Structured output, no Write tool.** The planner returns spec, WORKPLAN and capsule
  fields through `--json-schema`, and the script writes every file. The agent therefore
  needs no write permission at all. This is v7's "act on a validated artefact, not prose"
  applied to planning.
- **D4 Read-only is detected, not prevented.** Tools are limited to Read, Grep, Glob and
  allow-listed read-only Bash. A before/after HEAD plus tree-OID snapshot (the
  `_ci_candidate_id` temporary-index recipe, `bin/simpleloop-run.sh` ~L862, without the
  candidate-policy filter) catches any mutation. On mismatch the proposal is marked TAINTED
  and exits 3, and nothing is auto-reverted. The honesty statement is the same one v6 makes.
- **D5 Artefacts live in the TARGET project's `.simpleloop/proposals/`**, made
  self-ignoring by writing `.simpleloop/.gitignore` containing `*` before the first
  snapshot. They never enter the simpleloop repo, which is on github.com and may hold no
  private project content.
- **D6 Headless means assume and surface, never ask.** The planner resolves ambiguity by
  stated assumption and lists each one in the spec's Decisions Made as `(assumed)`. It may
  raise at most ONE owner question, in the capsule's `question` field. If it hits a
  genuinely blocking open question, it emits no WORKPLAN and recommends MODIFY.
- **D7 GO stops at a locked WORKPLAN.** GO refuses when the loop is live (STATUS READY or
  BLOCKED), because changing WORKPLAN.md mid-run changes SPEC_ID. It also refuses when an
  existing WORKPLAN.md has open tasks, unless `--replace` is given, and when HEAD has moved
  since planning, unless `--stale-ok` is given. It prints the start command but never runs it.
- **D8 One automatic lint-repair pass.** A lint failure is fed back to the planner once
  before it reaches the owner. `SIMPLELOOP_PLAN_REPAIR=0` disables this.
- **D9 Default model `claude-opus-5-5`**, overridable with `SIMPLELOOP_MODEL_PLANNER`.
  The timeout defaults to 1800s (`SIMPLELOOP_PLAN_TIMEOUT`), with a heartbeat every 30s.

## Constraints

- Planning performs no writes to the target project outside `.simpleloop/proposals/`.
- Every exit code means one thing. 0 = produced and lint passed. 2 = produced but lint
  refused. 3 = project mutated during planning (TAINTED). 4 = planner unavailable, failed
  or returned malformed output. None of them ever means "no plan needed".
- The capsule is at most 200 words across its fields. `risk` is one of Low, Medium or
  High. `recommended` is one of GO, MODIFY or DEFER.
- `decision.log` is append-only. A proposal takes exactly one terminal decision.
- Every file follows the header convention. Every raise carries a `hint`.
- CLAUDE.md stays under its 6,000-token budget, measured with tiktoken cl100k.

## Prior Art

- `bin/simpleloop-review.py`: the Python operator-tool shape, argparse and header style.
- `bin/simpleloop-run.sh` `_ci_candidate_id` (~L862-890): the temporary-index tree-OID recipe.
- `bin/simpleloop-control.sh`: the audited operator path, with a required `--reason` and
  subcommand structure.
- `tools/provider_contract_preflight.sh`: the real-claude evidence layer.
- `tests/agent_text_envelope.bats`: why stubs must replay a REAL envelope.
- `~/.claude/skills/workplan-generation/SKILL.md`: the WORKPLAN rules the planner applies
  and the lint encodes.
- `docs/SPEC-TEMPLATE.md`: the spec sections.
- `docs/execution-engine-background.md` "C should sit partly outside SimpleLoop": the
  investigation layer creates the WORKPLAN and hands it to SimpleLoop.

## Dependencies

- `claude` CLI with `--print`, `--json-schema`, `--tools`, `--allowedTools`, `--add-dir`
  and `--output-format json`. The flags appear in `claude --help` on 2026-09-30, and their
  behaviour is proven in Task 1.
- `git` and `python3` (stdlib only).

## Acceptance Criteria

1. `simpleloop-plan new --project <repo> "<rough request>"` exits 0 and prints a capsule
   with the six owner headings. The target's `git status --porcelain` and HEAD are
   byte-identical before and after.
2. A planner that mutates the project yields exit 3 and a TAINTED proposal.
3. Lint rejects a WORKPLAN that has a task without `Done when:`, a REPLACE placeholder,
   a STAGE GATE naming an artefact that no earlier task builds, no STAGE GATE at all, a
   spec missing a required section, or an over-length capsule.
4. `modify <id> "don't change X"` produces rN+1 whose planner input contains the note.
5. `go <id>` writes WORKPLAN.md and the spec, creates no commit, makes no crontab call and
   leaves `.simpleloop/state` untouched. Every D7 refusal holds.
6. The owner runs the success-criterion request end to end and can answer from the
   capsule alone.

## Open Questions
