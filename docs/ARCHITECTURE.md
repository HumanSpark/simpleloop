# Historical design conversation: 6 May 2026

> Historical record of the initial design, preserved for context. It describes the original motivation and two-agent proposal, not the current project positioning or execution architecture. See the [current architecture overview](ARCHITECTURE-OVERVIEW.md).

**Date:** 2026-05-06
**Participants:** Alastair McDermott, senior architect (Claude)
**Outcome:** Architecture briefing committed; ready for implementation

---

## 1. Original Premise

The conversation began with a goal: run Claude Code autonomously overnight with multiple agents working on the same project, so that progress compounds while the human sleeps instead of stalling at human stage gates. The framing was opportunity cost. ccloop already runs autonomous coding overnight but stops at stage gates, capping each night at two or three iterations. The premise: if a supervisor agent could approve work that currently waits for human review, the same hours could yield ten or twenty iterations.

Alastair had already validated the underlying pattern by manually simulating a supervisor-coder pair, copying responses back and forth between two LLM contexts. The prompts and system instructions were proven. The missing piece was automation infrastructure.

---

## 2. Key Themes Explored

- The opportunity cost of overnight idle time across ongoing projects
- The role of human stage gates in ccloop and whether they can be safely delegated to a supervisor agent
- Two-agent architecture: separating coding work from supervisory judgment
- File-based coordination versus process-based coordination
- Single Claude binary in different modes versus multiple long-running processes
- Asynchronous handoff between agents through markdown files and a status flag
- Error recovery and blocker escalation patterns
- Termination conditions and morning human review
- Naming and scoping the system

---

## 3. Insights and Discoveries

- The supervisor still cannot mark its own homework. Where deterministic system-specific checks exist (PDF rendered, tests pass, output file matches expected shape), they should gate approval before the supervisor's judgment is applied. The supervisor exercises judgment only on ambiguous cases.
- Step zero (planning) belongs to the human and the planning agent, not the autonomous loop. WORKPLAN.md is locked once entered. This protects the design decisions from agent drift.
- The agents do not need to run in parallel. Asynchronous turn-taking via a STATUS field in HANDOFF.md is sufficient and removes all coordination complexity. One agent runs at a time, exits, the next timer tick decides which mode runs next.
- A single Claude binary invoked with different system prompts replaces the need for two daemons. This collapses the operational footprint to a bash script and a cron entry.
- The shared context.md becomes a collaborative notebook. Both agents accrete reasoning into it. By morning it tells the story of the night, which is valuable both for the human review and for subsequent agent ticks.
- Blockers are not failures, they are conversations. The coder writes a problem with two to five candidate solutions and exits. The supervisor reads, decides, writes back. This pattern was already proven in manual simulation.
- ccloop is not necessary for SimpleLoop. The two systems can coexist or remain entirely separate.

---

## 4. Questions Raised

Resolved during the conversation:

- Should this build on ccloop or stand alone? Stand alone, with ccloop as a possible future integration only if value is clear.
- One agent or two? Two: supervisor and coder.
- Do they run simultaneously? No, asynchronous turn-taking through a STATUS field.
- How do they coordinate? Markdown files only: WORKPLAN, HANDOFF, context, plus per-mode system prompt files.
- How does the system know which mode to run? Read STATUS from HANDOFF.md at the top of each tick.
- What happens when the coder gets stuck? Write the blocker with candidate solutions, set STATUS to BLOCKED, exit. Supervisor handles on next tick.
- When does the loop terminate? When STATUS reaches COMPLETE, NEEDS_HUMAN, or FATAL.
- What is the system called? SimpleLoop.

Still open:

- Tight per-task review or loose batch review as the v1 default? Briefing recommends tight, but this is a tunable.
- Where do deterministic checks live? Briefing recommends a per-project checks.sh plus WORKPLAN acceptance criteria, with the supervisor instructed to run checks.sh first.
- Should the loop push to remote or only commit locally? Briefing recommends local-only for v1.
- Exact Claude CLI flag for system-prompt injection. Briefing uses --append-system-prompt; needs verification against current Claude Code docs before wiring cron.

---

## 5. Turning Points or Reframes

- Initial framing was complex: multiple parallel agents, lock files, IPC. The reframe to single binary, mode-switched by cron, file-coordinated collapsed most of the apparent complexity. The conversation simplified sharply at this point.
- Recognising that the manual simulation had already proven feasibility shifted the problem from "can this work" to "what is the minimal automation." This narrowed scope and accelerated the design.
- Reframing blocker handling as asynchronous conversation rather than synchronous error recovery removed the need for any coordination layer beyond a STATUS flag and a markdown file.

---

## 6. Assumptions and Clarifications

- The Claude CLI accepts a system prompt via flag and can be invoked non-interactively with a one-shot user message. This was used in the briefing without verification against current docs.
- The project has a `make check` (or equivalent) command that returns a non-zero exit code on failure. SimpleLoop relies on this to gate commits.
- Git is the version control system and commits are the unit of progress.
- The human reviews HANDOFF.md, context.md, and recent commits in the morning. SimpleLoop does not replace human review, it shifts where it happens.
- Cron is available and acceptable as the trigger mechanism. A systemd timer or a manual loop could substitute without changing the design.
- One project per SimpleLoop installation. Multi-project orchestration is out of scope.
- Local commits only in v1. No automatic push to remote.

---

## 7. Next Steps or Continuation Ideas

- Verify the exact Claude CLI flag for system prompt injection before installing the cron job
- Pick a first project to install SimpleLoop on; sparkforge or clearmail are both candidates
- Author a real WORKPLAN.md and seed HANDOFF.md and context.md for that project
- Author the first real supervisor.md and coding-agent.md prompts, building from the templates in the briefing
- Run for one or two nights with tight per-task sequencing and observe the logs
- Once proven, add system-specific output validators (PDF and PNG checks for sparkforge, test thresholds for clearmail)
- Add notifications when STATUS hits NEEDS_HUMAN or FATAL: RocketChat, desktop alert, or email
- Consider a third mode that produces a morning summary report
- Revisit parallel coder agents only if a real need surfaces

---

## 8. Linked Resources or References

- ccloop: existing autonomous overnight coding loop with human stage gates
- HumanSpark Engineering Standards: https://github.com/HumanSpark/ai-coding-standards
- Claude Code: the CLI tool that SimpleLoop invokes
- WORKPLAN.md / HANDOFF.md pattern: inherited from ccloop and ai-coding-standards conventions
- Output briefing document: simpleloop-briefing.md (committed in this session)
