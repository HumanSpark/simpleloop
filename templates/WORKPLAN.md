# WORKPLAN

> **Human-authored and immutable to agents.**
> SimpleLoop's supervisor and coder will refuse to modify this file.
> If you regenerate from a spec via the `workplan-generation` skill,
> do so before the loop starts — do not edit by hand once the loop
> is running.

## Conventions

- **Task format:** `- [ ] Task N: <imperative description>. Done when:
  <one sentence naming a verifiable condition>.` SimpleLoop's
  supervisor is exactly as reliable as these conditions. Vague tasks
  ("improve X", "make it nicer") are rejected at workplan-generation
  time, not approved at runtime.
- **Green-to-green only.** A task that requires temporarily breaking
  the test suite must be split into smaller steps or done outside
  SimpleLoop. The "commit only on green" rule means the loop will
  refuse to advance through a red test state.
- **Pulled-forward integration smoke.** If the WORKPLAN defers
  end-to-end integration testing to a single batch stage near the
  end (typical signal: a stage labelled "scenarios", "demo flows",
  "synth tests", "full-flow validation"), insert a sanity-smoke
  task at the earliest stage where the substrate can run one
  end-to-end flow. One scenario, 2-4 turns, minimal assertions
  (tool was called, response non-empty). Cheap to author; surfaces
  wiring gaps before more stages stack on the same substrate. Full
  rule + voxmachina origin: `~/.claude/rules/integration-smoke.md`.
- **Stage gates** are human-ack points, not human verification work.
  The supervisor will not tick stage gates; only the human does. But
  the human's role is to *read the evidence and ack*, not to perform
  the test themselves. Author every gate so the evidence is
  machine-checkable and carries a unique signature the human cannot
  conflate with unrelated activity. Format:
  `- [ ] Task N: STAGE GATE - <criteria>. Human review required.`
  Four sub-rules earned the hard way (voxmachina 2026-05-11;
  personalcfo 2026-05-18):
  - **Default to machine-verifiable.** If the gate reduces to "send
    X, observe X in log/inbox/queue/DB," it's machine-checkable -
    use a `Check:` line or a `make smoke` recipe and let the orchestrator
    run it. Human gates legitimately exist for subjective judgement
    ("does this prose say what we mean?"), out-of-band evidence ("did
    the phone ring?"), or irreversible blast radius (production
    deploy) - not for mechanical I/O.
  - **Env-explicit verification commands.** Any command the human is
    told to run verbatim must work regardless of shell state. Use
    `~/project/venv/bin/python`, not `python`; use absolute paths;
    wrap multi-step recipes as `make smoke` or `bash tools/X.sh`.
    A gate command that silently assumes an activated venv (or any
    other shell-state assumption) is a broken gate.
  - **Unique signatures.** Any "did this side-effect happen?" check
    (email arrived, row written, file appeared) must include a unique
    identifier - UUID, timestamp, generated subject. "Did the email
    arrive?" is a confabulation trap because the inbox may contain
    *another* test email; "is there a message with subject
    `voxmachina-smoke-1747958400`?" is not. Humans pattern-match on
    category; machines pattern-match on identity. For verification,
    you want identity.
  - **No coder deliverables inside a gate.** A STAGE GATE's text is
    human verbs only (confirm/review/ack). Any artifact its evidence
    depends on - an acceptance script, a fixture, a `make smoke`
    recipe - MUST be built by its own *preceding coder task*. The
    coder refuses to act on a STAGE GATE (it sets `NEEDS_HUMAN` and
    exits), so an artifact named only in the gate's Done-when is
    silently never created and the gate becomes unrunnable. Pattern:
    "Task N: build `tools/acceptance_smoke.sh` …" then "Task N+1:
    STAGE GATE - human runs it, confirms marker `<uuid>`." (Origin:
    personalcfo Task 14, 2026-05-18 - the gate referenced an
    acceptance script no task ever built; acceptance fell back to
    manual.)
- **INSTALL GATES** for live-state verification the loop's cron-fired
  session cannot perform. Same structural shape as STAGE GATE (human
  ticks, supervisor never does), different purpose. Use whenever a
  Done-when's literal command requires a live user D-Bus session
  (`systemctl --user`, `journalctl --user`), real-network auth with
  production credentials, hardware (audio devices, USB peripherals),
  or any environment the cron tick doesn't have. Format:
  `- [ ] Task Na: INSTALL GATE - <command-to-run>. Human review required.`
  Pair every coder task that produces a live-state artefact with an
  INSTALL GATE that owns the deployment verification. The coder task
  verifies the artefact's *contract* (file shape, parse, invariants
  via pytest); the INSTALL GATE verifies its *deployment* (the live
  systemctl / network / hardware response). Earned the hard way
  (voxmachina Task 34, 2026-05-11): when Task 34's literal Done-when
  was `systemctl --user is-enabled X.timer returns enabled`, the
  supervisor correctly escalated rather than tick — but the
  escalation recurs every time. The fix is to split the verification
  layer to match the operator that can reach it, not to grant the
  loop more permissions it cannot use anyway.
- **Optional `Check:` line** for the startup-tick Done-when sweep
  (spec Decision 18). After a task line, on the next line indented
  by two spaces, write `Check: <bash command>`. The orchestrator
  runs this command (cwd=PROJECT_DIR, 30s timeout) once on the
  first tick after install. If it exits 0 on an open `- [ ]` task,
  the loop sets `STATUS: NEEDS_HUMAN` with a "tracker drift
  detected" note — the task appears already done. Tasks without a
  `Check:` line are silently skipped (the human verifies them).
  Example:
    `- [ ] Task 5: build the report. Done when: report exists.`
    `  Check: test -f output/report.pdf`
  Re-run on demand via `SIMPLELOOP_FORCE_SWEEP=1` or by deleting
  `.simpleloop/sweep_done`.
- **Optional `Cites:` line** for the cross-tracker citation rot
  check (spec Decision 20). After a task line, on the next line
  indented by two spaces, write `Cites: <path>[#<task-id>]`. Multiple
  `Cites:` lines per task are allowed (one per line, not
  comma-separated). The orchestrator verifies the cited file exists,
  does not contain a `> **ARCHIVED YYYY-MM-DD` header in its first
  20 lines, and (if `#<task-id>` is supplied) that the task ID
  appears in the file and is not already `- [x]`. Tasks without a
  `Cites:` line are silently skipped. Runs once at install (marker
  `.simpleloop/cites_checked_once`; force re-run via
  `SIMPLELOOP_FORCE_CITES=1`) and periodically thereafter (every
  `SIMPLELOOP_CITES_EVERY` ticks, default 10; `0` disables periodic
  but startup still runs). On rot: `STATUS: NEEDS_HUMAN` plus a
  "Cross-tracker citation rot detected" section appended to HANDOFF.
  Example:
    `- [ ] Task 30: re-deploy on sparkforge.`
    `  Cites: ~/sparkforge/WORKPLAN.md#19`

## Tasks

- [ ] Task 1: REPLACE WITH YOUR FIRST REAL TASK. Done when: a one-
  sentence testable condition lives in this slot (e.g. "`pytest
  tests/test_foo.py` reports green with at least three assertions",
  or "the file `output/2026-05-08.pdf` exists and is non-empty").
- [ ] Task 2: REPLACE WITH YOUR SECOND REAL TASK. Done when: same
  shape as Task 1. Do not start the loop until both placeholders
  are gone — the supervisor will not gracefully refuse to act on a
  REPLACE-marked task; it will simply waste a tick rejecting it.
