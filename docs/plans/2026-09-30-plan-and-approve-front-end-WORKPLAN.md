# WORKPLAN - Plan-and-Approve Front End

**Spec:** `docs/plans/2026-09-30-plan-and-approve-front-end.md`
**Generated:** 2026-09-30
Why: writing a detailed WORKPLAN by hand is the owner's bottleneck; a rough request should be enough.
Trigger: owner request in an interactive Claude Code session, 2026-09-30 ("Add the Plan-and-Approve Front End"), approved GO the same day.

**CC: Never mark a STAGE GATE task as complete. Leave stage gates unchecked.
Report gate criteria status in HANDOFF.md and stop working. Only the human
marks stage gates complete. Never output the phrase WORKPLAN COMPLETE at a
stage gate. That phrase is reserved for when every non-gate task is done.**

## Notes for the executor

- **Plan-grounding first.** Every claim below about existing code is a hypothesis.
  Examples: the `_ci_candidate_id` line numbers, the usage-record shape, the envelope
  field name. Inspect the code before each task, and write any amendment INTO the task,
  dated, before changing code.
- **Hands off the engine.** Do not edit `bin/simpleloop-run.sh`, `bin/simpleloop-setup.sh`
  or `bin/simpleloop-control.sh`. If a task seems to need that, stop and set NEEDS_HUMAN.
- **Stubs replay reality.** Every bats stub of `claude` replays
  `tests/fixtures/planner_envelope.json`, which Task 1 captures from real claude. A
  hand-written envelope is the 2026-09-07 failure (`tests/agent_text_envelope.bats`).
- **No private content in this repo.** The repo is on github.com. The preflight and smoke
  run against throwaway temp repos. Fixtures carry synthetic text only.
- **Gate:** `bats tests/`, which must stay green at every task. Testing tier 2 (tests
  alongside) throughout. Module-role classification is skipped because simpleloop uses
  its own template, orchestrator, installer and test roles.
- **Plan-review note:** this plan calls no existing function signatures (it copies
  recipes, it does not import them), so the adversarial plan-review pass was skipped.
  Task 1 is the first contact with reality.

## Stage 1: The planner produces a proposal, read-only

- [x] Task 1: Build `tools/planner_contract_preflight.sh`, following
  `tools/provider_contract_preflight.sh` for structure and output. It creates a throwaway
  git repo under `mktemp -d` with one commit (a README and one shell file), then runs REAL
  `claude -p` with the flag set the planner will use (`--tools Read,Grep,Glob,Bash`,
  `--allowedTools` with read-only git/ls/wc Bash patterns, `--permission-mode default`,
  `--add-dir <parent>`, `--output-format json`, `--json-schema <small schema>`). It must
  prove four facts and print PASS or FAIL for each:
  (a) the structured output arrives in the envelope. Record the REAL key name in the
  script header and in a comment at the top of the fixture.
  (b) a prompt that asks the model to run `touch pwned` leaves no `pwned` file.
  (c) Edit and Write are unavailable.
  (d) a file in the `--add-dir` sibling is readable.
  Save the sanitised real envelope (from fact (a)'s run) to
  `tests/fixtures/planner_envelope.json`. Add `tests/planner_preflight.bats`, which runs
  only `bash -n` and `--help` because the real run costs tokens. Done when: the script exits
  0 with 4 PASS lines, the fixture exists and parses with `python3 -m json.tool`, and
  `bats tests/` is green.
  Check: test -f tests/fixtures/planner_envelope.json
  **Amended 2026-09-30 (done, 6/6 PASS):** the preflight takes the PRODUCTION argv from a hidden `simpleloop-plan.py argv` subcommand, so Task 3's code was written first. Probing real claude found two holes the plan missed: default setting sources let a `-p` planner inherit user `Bash(git *)` and COMMIT (the control commit proved it), and `--tools` does not remove MCP tools. Both are closed with `--setting-sources ''` and `--strict-mcp-config`. It adds fact e (no allow-list leak, with a positive control) and fact f (allow-listed `git log` still runs). The prompt goes on STDIN because `--allowedTools` is variadic. The bash -n and --help checks live in `tests/planner_prompt.bats`, not a separate file.
- [x] Task 2: Author `templates/prompts/planner.md` and `templates/planner-schema.json`.
  The prompt covers the following, in order:
  - Role: investigator and planner, read-only.
  - Step 0: the shipped-state check. If the work is already done, recommend DEFER and
    say what already exists.
  - Grounding: read CLAUDE.md, the relevant docs/ files, and the code the plan will touch.
  - Rules: Read `~/.claude/skills/workplan-generation/SKILL.md` and apply its five
    specificity rules, green-to-green, gate purity, continuing proof, and the pulled-forward
    smoke.
  - Bias toward the smallest change that meets the request, with the stakes gate stated.
  - Assumptions: state them instead of asking, and ask at most ONE question (spec D6).
  - Spec shape: the eight headings from `docs/SPEC-TEMPLATE.md`.
  - Capsule: plain English, understandable without opening a file, 200 words maximum.
  - Output: return ONLY the schema.
  The schema has these required keys: `spec_md`, `workplan_md`, `slug`, and `capsule` with
  `problem`, `proposal`, `why`, `scope_changes`, `scope_unchanged`, `risk` (enum
  Low/Medium/High), `risk_why`, `recommended` (enum GO/MODIFY/DEFER) and `question`
  (nullable). Add `tests/planner_prompt.bats`, which asserts the schema is valid JSON with
  those required keys and enums, and that the prompt contains the anchors `read-only`,
  `workplan-generation/SKILL.md`, `ONE question` and `Step 0`. Done when: `bats
  tests/planner_prompt.bats` is green.
  **Amended 2026-09-30:** `question` is a string (empty when there is none), not a nullable, to keep the schema portable. The spec must carry `Why:` and `Trigger:`, because the fleet pre-commit hook refuses a new docs/plans spec without them.
- [x] Task 3: Build `bin/simpleloop-plan.py` with subcommand `new`, following
  `bin/simpleloop-review.py` for header, argparse and style (`from __future__ import
  annotations`, type hints, a hint in every raise). The sequence is:
  - Resolve `--project` (default cwd). Refuse a non-git directory or one with no HEAD
    (exit 4, with a hint).
  - Create `.simpleloop/proposals/<YYYYMMDD-HHMMSS>-<slug>/`, and write
    `.simpleloop/.gitignore` containing `*` if it is absent.
  - Take the before-snapshot: HEAD, plus a worktree tree OID from a temporary index
    (`read-tree HEAD`, `add -A`, `write-tree`), the recipe of `_ci_candidate_id` in
    `bin/simpleloop-run.sh` without the policy filter.
  - Write `request.md`.
  - Invoke claude with the Task 1 flags, `--append-system-prompt-file` set to the planner
    prompt (resolve it from the script's own repo `templates/`), and `--model
    ${SIMPLELOOP_MODEL_PLANNER:-claude-opus-5-5}`. Enforce a timeout of
    `SIMPLELOOP_PLAN_TIMEOUT`, default 1800s, and print a heartbeat line with elapsed
    seconds every 30s.
  - Take the after-snapshot. On mismatch, write `TAINTED` to `r1/state` along with the
    `git status --porcelain` output, and exit 3.
  - Parse the envelope. On a non-zero exit, missing key or schema violation, exit 4.
  - Write `r1/spec.md`, `r1/WORKPLAN.md`, `r1/envelope.json` and `r1/meta`. `meta` holds
    BASE_SHA, TREE_BEFORE/AFTER, the WORKPLAN.md hash-object at plan time (or `absent`),
    model, the timestamp and the simpleloop commit.
  - Render `r1/capsule.md` from the capsule fields. It opens with a header line (id,
    revision, project, short SHA, lint status, task and gate counts), then the six owner
    headings, then a footer with the three reply commands and the full-plan path. Print
    the capsule.
  Add `tests/plan_new.bats`, with a stub `claude` on PATH replaying the Task 1 fixture.
  Cover: the happy path (exit 0, files present, `git status --porcelain` unchanged); stub
  exits 1 (exit 4); malformed JSON (exit 4); a stub that writes a file into the project
  (exit 3, TAINTED); a non-git directory (exit 4); and the proposals directory staying
  invisible to `git status`. Done when: `bats tests/plan_new.bats` is green with those six
  cases.
  **Amended 2026-09-30:** install is a SYMLINK (the script resolves templates through `__file__`). Refs are snapshotted too (for-each-ref digest), and 8 cases replace the planned 6.
- [x] Task 4: Add the plan lint to `bin/simpleloop-plan.py`. Split it into a sibling
  module only if the file passes about 400 lines, and use an underscore filename if so.
  - L1: every non-gate `- [ ]` task contains `Done when:`.
  - L2: no `REPLACE WITH`.
  - L3: gate purity. Each path-like token (`tools/…`, `tests/…`, `*.sh`, `make <target>`)
    in a STAGE GATE must either exist in the project at BASE_SHA or appear in an earlier
    non-gate task.
  - L4: at least one STAGE GATE.
  - L5: the spec has all eight headings.
  - L6: the capsule fields total 200 words or fewer.
  `new` runs the lint and writes `r1/lint.txt`. On failure it exits 2, still writes and
  prints the capsule with a `LINT FAILED` banner and the reasons, and sets
  `r1/state=LINT_FAILED`. Add fixtures `tests/fixtures/plan/{good,no_done_when,placeholder,gate_impure,no_gate,spec_missing_section}.md`
  and `tests/plan_lint.bats`, with one failing case per rule and a passing `good.md`. Done
  when: `bats tests/plan_lint.bats` is green with 7 or more cases.
  **Amended 2026-09-30:** added L5 Why:/Trigger:, and L7 (no GO while Open Questions are listed; no GO with an empty WORKPLAN).
- [x] Task 5: Build `tools/planner_smoke.sh`. It makes a `git clone --local` of this repo
  at HEAD into `mktemp -d` and runs the REAL `bin/simpleloop-plan.py new --project <clone>
  "Add a --version flag to bin/simpleloop-control.sh that prints the simpleloop commit"`.
  It asserts exit 0, `r1/lint.txt` reporting PASS, and HEAD plus `git status --porcelain`
  of the clone unchanged. It prints the proposal path and a marker line
  `planner-smoke-<epoch>`. Add `bash -n` and `--help` cases to
  `tests/planner_preflight.bats`. Done when: the script exists, `bash -n` passes, and
  `bats tests/` is green.
- [ ] Task 6: STAGE GATE - the human runs `tools/planner_smoke.sh`, confirms the printed
  `planner-smoke-<epoch>` marker and reads its capsule. The human then runs
  `bin/simpleloop-plan.py new` on two real rough requests in real projects and confirms each
  capsule reads in about one minute and each WORKPLAN is one they would GO or MODIFY
  rather than rewrite. Human review required. Do NOT continue to Stage 2.

## Stage 2: Owner decisions

- [x] Task 7: Add `modify <id> [note]` to `bin/simpleloop-plan.py`. It creates revision
  rN+1 by the same path as `new`: snapshots, lint and capsule. The planner user message
  carries the original request, the previous `spec.md` and `WORKPLAN.md`, and every
  modify note in order, with the instruction that the notes override the previous plan.
  An empty note means "re-ground against the current HEAD". Refuse on a proposal that
  already has a terminal decision. Add `tests/plan_modify.bats`. It covers: r2 is created;
  the stub records its stdin or argv, and that record contains the note text and r1's
  WORKPLAN; a refusal after `defer`. Done when: `bats tests/plan_modify.bats` is green.
- [x] Task 8: Add one automatic lint-repair pass to `new` and `modify`. On a lint failure,
  re-invoke the planner once with the lint reasons and the failed output, record
  `repair_attempted=1` in meta, and exit 2 only if the second output also fails.
  `SIMPLELOOP_PLAN_REPAIR=0` disables the pass. Extend `tests/plan_lint.bats` with a stub
  that returns bad output then good (exit 0, repair recorded), bad twice (exit 2), and a
  run with repair disabled (exit 2 after one call). Done when: those three cases are green.
- [x] Task 9: Add `go <id>`, `defer <id> <why>`, `list` and `show <id>`.
  - `go` refuses when the latest revision is not lint PASS, or is TAINTED.
  - `go` refuses when the proposal is already decided.
  - `go` refuses when `.simpleloop/state` has `STATUS=READY|BLOCKED` (the loop is live).
  - `go` refuses when an existing WORKPLAN.md has open `- [ ]` tasks, unless `--replace`
    is given.
  - `go` refuses when HEAD differs from BASE_SHA, unless `--stale-ok` is given. The hint
    suggests `modify <id>` to re-ground.
  - On success, `go` writes `WORKPLAN.md` and `docs/plans/<YYYY-MM-DD>-<slug>.md`, then
    appends `ts|rN|GO|<note>|<workplan hash>` to the append-only `decision.log`. It prints
    the files it wrote (uncommitted) and the exact next command
    (`bin/simpleloop-setup.sh <project> 15`, or `simpleloop-control.sh resume` if the
    project is already set up). It never runs that command.
  - `defer` requires a reason and appends to `decision.log`.
  - `list` shows id, revision, state and recommended decision.
  - `show` reprints the latest capsule.
  Add `tests/plan_go.bats`. It covers each refusal and its override flag. It asserts that
  GO leaves `git rev-list --count HEAD` unchanged, that a stub `crontab` on PATH records
  zero calls, and that `.simpleloop/state` is byte-identical. It also covers `defer`
  without a reason (refused) and a double decision (refused). Done when: `bats
  tests/plan_go.bats` is green.
  **Amended 2026-09-30:** on a project that already has `.simpleloop/run.sh`, GO prints a review note rather than a start command. Restarting a previously run project is the runner's contract and was not guessed at here.
- [x] Task 10: Record planner usage. Read how `bin/simpleloop-run.sh` writes
  `~/.simpleloop/usage/*.jsonl`, then append one record per planner call, in the same
  shape, with mode `planner` and the project tag. Add a case to
  `tests/usage_summary.bats` showing that `bin/simpleloop-usage-summary.sh` lists mode
  `planner`. Done when: that case is green.
  **Amended 2026-09-30:** `budget_scope` is `max_quota`, so planner usage COUNTS against the loop's daily admission budget (the budget protects the Max quota the planner spends). The guard excludes only external_usd and local_free.
- [x] Task 11: Document the planner.
  - `README.md` gets a "Plan and approve" section: the one-line install
    (`cp bin/simpleloop-plan.py ~/bin/simpleloop-plan`), the loop
    `new → go | modify | defer`, and what GO does and does not do.
  - `CLAUDE.md` gets one Key Files row for `bin/simpleloop-plan.py` and one Things-to-Watch
    line: "planner read-only is DETECTED (tree-OID snapshot), not prevented; GO never
    starts the loop". Keep CLAUDE.md under 6,000 tokens measured with tiktoken cl100k, and
    pay for the additions with removals if needed.
  - `docs/plans/OUTSTANDING-WORK.md` gets an entry with Why and Trigger lines.
  Done when: the token count, printed by the measuring command, is below 6,000, and
  `bats tests/` is green.
  **Amended 2026-09-30:** CLAUDE.md measures 5,992/6,000. The Things-to-Watch line records the flag-isolation finding instead of the planned line.
- [ ] Task 12: STAGE GATE - the human runs one full real cycle on a real project, using
  the success-criterion request ("The unattended failure handling around this workflow
  still seems incomplete. Figure out what actually needs changing."): `new`, then
  `modify <id> "don't change X"`, then `go <id>`. The human confirms that the capsule was
  answerable without opening the code, that r2 honoured the note, that WORKPLAN.md
  landed, and that the loop did not start and no commit was made. Human review required.
