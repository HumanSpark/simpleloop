STATUS: READY

# HANDOFF

The bookmark for the SimpleLoop autonomous pair. The orchestrator reads the
STATUS line above to decide which mode to run; agents rewrite this file
when they exit. Keep entries surgical — this is a bookmark, not a journal.
Discoveries and accumulated reasoning belong in `context.md`.

STATUS values: `READY` (coder runs next), `BLOCKED` (supervisor runs next),
`NEEDS_HUMAN` (halt for human review), `FATAL` (halt for investigation),
`COMPLETE` (WORKPLAN done).

## Current task

(Replace at install time. Reference a line in WORKPLAN.md, e.g. `Task 3:
implement the rate-limit retry path`.)

## Most recent action

None yet. Loop has not started.

## Blocker

None.

When the coder hits a problem it cannot resolve unilaterally, it rewrites
this section in the form:

  **Problem:** (one paragraph describing the obstacle and what was tried.)

  **Candidate solutions:**
  1. (option 1, with brief reasoning and cost.)
  2. (option 2, with brief reasoning and cost.)
  3. (option 3, with brief reasoning and cost.)

  (Two to five options. More is noise; fewer suggests not enough thought.)

The coder then sets `STATUS: BLOCKED` and exits. On the next tick, the
supervisor reads the candidates, picks one, writes the decision and
rationale into this section, and sets `STATUS: READY`.

## Rejection counter

Track supervisor rejections per task. After two rejections on the same
task, the supervisor sets `STATUS: NEEDS_HUMAN` so the human can break
the loop in the morning (briefing risk: coder/supervisor ping-pong).

Format: one line per active task, incremented by the supervisor on each
rejection, cleared when the task is approved or escalated.

  Task 1: 0
  Task 2: 0

## Notes for next agent

Read WORKPLAN.md and begin the current task. If anything in HANDOFF or
context contradicts WORKPLAN, WORKPLAN wins — it is human-authored and
immutable. Surface the contradiction in `context.md` and proceed.
