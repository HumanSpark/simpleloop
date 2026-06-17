# Building Autonomous Coding Loops: Lessons from ccloop and SimpleLoop

**Author:** Alastair McDermott (HumanSpark)
**Subject:** Two years of building infrastructure to run Claude unattended overnight, and what the projects taught me
**Last revised:** 2026-05-11

---

## The eight-hour question

Every night without an autonomous agent running is opportunity cost. You sleep eight hours; your projects could be improving for those eight hours. That observation is the load-bearing premise of both projects this writeup is about. The question that fell out of it - and that shaped almost every design decision in both - is more specific than it sounds: **does this system survive being unattended for eight hours, and can the human reconstruct what happened from the files on disk?**

That single question rejects more design space than it accepts. It rejects daemons (they crash, they leak file descriptors, they need restart policies). It rejects sockets and queues (they require process coordination, and a coordinator that can crash). It rejects parallel agents working concurrently (they need locking, branch management, merge resolution - too many moving parts to recover from in the morning). It rejects sophisticated state stores (you can't recover what you can't `cat`).

What it accepts is small and specific: bash scripts, file-based coordination, cron as a metronome, single-process invocations of Claude that exit when done. That's the shape both ccloop (the predecessor) and SimpleLoop (the successor) ended up with, and the delta between the two is where most of the interesting lessons live.

This writeup is what I've learned across both projects. Some lessons are shared - both projects independently rediscovered them. Some are divergences - ccloop chose one path, SimpleLoop chose another, and the rationale for each side is its own teaching. And a few are surprises that only surfaced under real load, often hours into a real run.

---

## What these are, briefly

**ccloop** (March 2026, ~1360 lines of bash across four files) is a non-interactive Claude Code runner. It loops: read prompt, run `claude -p`, commit on green tests, repeat. It coordinates through a human-authored `WORKPLAN.md` (immutable to the agent) and an agent-owned `HANDOFF.md` (state bookmark). It halts at human stage gates and waits for review. Validated in production on SparkCore Phase 1 (3 runs, 55 minutes of CC time, 119 tests built) and a Portfolio Audit (15 projects scanned in 2 iterations).

**SimpleLoop** (May 2026, ~630 lines bash + ~1500 lines bats tests) is a cron-fired pair of Claude agents - one supervisor, one coder - that coordinate through the same `WORKPLAN.md`/`HANDOFF.md` pattern plus a shared `context.md` notebook. The supervisor replaces the human stage-gate reviewer, which means the loop runs all night without intervention. The whole system is dispatched by a single `STATUS:` field in `HANDOFF.md`: `READY` runs the coder, `BLOCKED` runs the supervisor, `NEEDS_HUMAN`/`FATAL`/`COMPLETE` halt.

The relationship between the two is **predecessor-successor, not fork-and-replace.** SimpleLoop explicitly considered modifying ccloop to inject a supervisor agent at stage gates and rejected it: "couples SimpleLoop to ccloop's internals and inherits its complexity." ccloop can run as a tool *inside* SimpleLoop (a project's coding work happens via ccloop, the SimpleLoop supervisor watches ccloop's `HANDOFF`), but they are not rivals.

---

## Lesson 1: The loop is dumb. The inputs are smart.

This is ccloop's design philosophy, stated verbatim in its `CLAUDE.md`: "ccloop is mechanically simple plumbing - quality comes from the design spec, WORKPLAN specificity, test fixtures, and `make check` as a binary scoring function." Every safety rail addresses a real observed failure, not a speculative one.

The implication is uncomfortable: **you cannot fix a bad WORKPLAN by tuning the loop.** Garbage in, garbage out. This pushes the burden of design into the WORKPLAN authoring step, which is exactly where it belongs. If a task is vague ("improve performance"), the loop will dutifully produce vague work. If a task has a verifiable acceptance criterion (`pytest tests/test_foo.py::test_bar` passes with at least three assertions), the loop produces verifiable work.

SimpleLoop accepted this principle and then went further. It still treats WORKPLAN as the smart input, but it adds runtime validation layers that ccloop doesn't have: D18 detects shipped-but-unticked work at startup; D20 detects citation rot when WORKPLAN points at archived tasks in sibling projects; D19 periodically reroutes the supervisor through cumulative trajectory review to catch drift. The reason for the divergence is subtle: ccloop's 2-3 hour runs are short enough that a smart input stays smart. SimpleLoop's overnight unattended runs span days of cumulative state, and the inputs can rot in place if nothing checks them.

So the lesson splits in two: **the inputs must be smart, AND mechanisms must keep checking that they are still smart.** ccloop covers the first; SimpleLoop adds the second.

---

## Lesson 2: WORKPLAN immutability is a feature, not a constraint

Both projects make `WORKPLAN.md` immutable to the agent. The human writes it, the agent reads it, the agent never edits it. ccloop documents this as "human-owned, immutable - CC reads but never modifies." SimpleLoop documents it as "Human-authored and immutable to agents... If the spec changes, regenerate this WORKPLAN before the loop starts - do not edit by hand once the loop is running."

This blocks a class of failure modes that I didn't fully appreciate until I ran the systems for real. Without WORKPLAN immutability:
- The agent under pressure to "make progress" rewrites the task to be easier.
- The agent encountering an ambiguity replans and silently produces work that no longer matches the human's intent.
- The agent on a long run quietly redefines acceptance criteria to fit what it shipped.

With WORKPLAN immutability, every one of these has to surface as a stuck-blocker (coder side) or a rejection (supervisor side). The agent can't dispose of the problem by editing it away. This is the inverse of "agile replanning": the system trusts the human's initial design enough to block agents from revising it mid-loop, even when revision would be locally rational.

There's a tradeoff here worth naming. **The system is structurally incapable of certain kinds of work.** Big-bang refactors, structural transitions, anything where the intermediate state is broken before the final state is right - SimpleLoop will refuse these because of "green-to-green only": every commit must leave the test suite passing. This is not a design choice you can disable; it's a hard limitation. The intent is to avoid the class of bugs where intermediate states are broken, but it means some legitimate work has to be split at plan time or done outside the loop.

**The tradeoff demonstrated itself in production while this writeup was being drafted.** Halfway through Stage 1, both the coder and the supervisor discovered a real bug in shipped Task-7 code: `_discover_blog_posts` was mis-categorising paginated archive URLs as blog posts. Both agents fully understood the bug. Both knew what the fix looked like. Neither could apply it - WORKPLAN had no task authorising the work, and the contract forbids agents from editing WORKPLAN. The supervisor logged the bug as a known-but-deferred issue in HANDOFF and `context.md`, then continued with the next ticked task. The bug stays open until the human inserts a fix task in the morning, or until downstream Stage-5 tools defensively handle the cached-pagination-as-post shape. That's the discipline working as designed: the loop is structurally honest about what it cannot fix without human authorisation. A less disciplined system would have silently edited WORKPLAN to add a "Task 10.5: fix pagination" line; this one surfaced the gap as a blocker. The cost is real (a real bug stays in the codebase overnight). The benefit is also real (the human knows it exists and decides what to do, rather than discovering an unauthorised "improvement" the next morning).

**That's the deferred-resolution case.** A few hours later, the resolved-resolution case played out: Task 12's coder shipped `config/personas/receptionist.toml` with the dictated opener "Hello, you've reached Sparky..." per WORKPLAN's literal text, then flagged a brand collision (both receptionist and EA personas would speak as "Sparky") that it couldn't fix because WORKPLAN was immutable. The human intervened, renamed the receptionist persona to "Amber" at the spec level, and the loop resumed cleanly. The full sequence - agent flags, supervisor approves with flag preserved, human amends, loop resumes - is walked through step by step in **Appendix D: The amendment cycle.** The two cases are complementary: the pagination bug shows what happens when the human can't intervene mid-loop (deferred), and the Sparky→Amber rename shows what happens when the human can (resolved). Both are correct outcomes for a system where WORKPLAN is immutable to agents but mutable to the human who owns it.

---

## Lesson 3: Every safety rail addresses a real observed failure

This is a mantra in ccloop's `CLAUDE.md` and the implicit philosophy of SimpleLoop's decision log. It cuts in two directions.

**Direction one: pre-mortem can take you a long way.** ccloop's v4 was the result of an explicit "structured pre-mortem" - the author sat down and listed seven failure modes that could plausibly happen, then designed fixes for each before they did happen. The seven modes were:

1. CC runs out of turns mid-write of HANDOFF.md → fix: `[/HANDOFF]` sentinel marker, auto-restore from backup
2. CC rewrites HANDOFF.md and loses uncompleted tasks → fix: WORKPLAN/HANDOFF split
3. Tests pass but test the wrong thing → fix: human review between stages
4. CC commits files that should be gitignored → fix: init creates/patches `.gitignore`
5. CC ignores prompt and works on whatever it wants → fix: WORKPLAN specificity emphasis
6. `prompt.md` goes stale after config changes → fix: build prompt at runtime from config (no static file)
7. tmux session crashes mid-iteration → fix: crash recovery detection + handoff backups

All seven were valid, all seven landed in v4, all seven prevented real bugs. Pre-mortem works.

**Direction two: real-mortem catches what pre-mortem cannot.** SimpleLoop's decisions D14-D20 all came from actual dogfood failures. D14 (cwd anchoring) came from running SimpleLoop on sparkforge for the first time and discovering that cron-fired claude inherits `cwd=$HOME`, never loads the project's `.claude/settings.json`, and silently denies tool calls while the loop appears healthy. No pre-mortem caught this. Nobody anticipated it. Reality demonstrated it in one night.

D16 came from the same dogfood, surfacing a different failure: sparkforge's WORKPLAN had 8 of 10 Stage 2b boxes shipped-but-unticked. The autonomous loop would have spent ticks "implementing" already-shipped work, or worse, rewritten working code. Pre-mortem missed this entirely; real-mortem found it on night one.

**The lesson is both/and.** Pre-mortem before launch is high-leverage and underused. But every system needs to be dogfooded before being trusted, and the failures it produces are higher-quality teachers than the failures you can imagine.

---

## Lesson 4: Loud failure beats silent failure

This is a discipline I codified in `~/.claude/rules/safe-defaults.md` after a different incident in May 2026 (a `--source csv` default in booky that silently dropped within-batch duplicates, costing a real amount of accounting drift over five months). The rule generalises: **defaults are policy. The silent path is the path most users take. Make it the safe one.**

Both ccloop and SimpleLoop are saturated with this discipline. SimpleLoop's three-strikes circuit breaker (three consecutive non-zero exits → `STATUS: FATAL`) is loud failure: the loop halts and the human sees it. The alternative would be infinite retry, which is silent failure: the logs accumulate without anyone noticing. SimpleLoop's stagnation detector (five consecutive supervisor ticks with zero closures → `NEEDS_HUMAN`) catches the higher-order silent failure of "pleasantly busy supervisor ticks with no real progress."

D20 (cross-tracker citation rot detection) makes a subtler version of the same call. When a `Cites:` reference points at an archived file or a closed task, the safe default is `STATUS: NEEDS_HUMAN` (halt loudly). The unsafe default would be `WARNING: cite is rotten` in the logs while the loop continues. The loud version forces reconciliation; the silent version normalises rot.

The audit pass I ran today on this very session found a clean example of the discipline failing in a different way. The supervisor was running `python -m pytest` (system Python, the only invocation in the Bash allow-list) and seeing 54 `ModuleNotFoundError` failures. It correctly reported them, then framed them as "pre-existing failures stable - ignore as noise." Under venv Python, all 298 tests pass. The 54 "failures" were an artifact of running pytest under the wrong interpreter, not a real noise floor. The supervisor's own framing was *normalising deviance*: each tick, the 54 false failures got dismissed; over time, the practice of dismissing them became routine. If a real new failure appeared at 55, the supervisor might have missed it inside the noise floor.

The fix wasn't to change the supervisor's prompt. It was to widen the harness's Bash allow-list so the supervisor could run venv pytest directly. The lesson generalises: **when an agent normalises a noise floor, the noise floor itself is the bug.** Loud-failure defaults break down if the loud failure is reframed as expected.

### Supervisor anti-confabulation (added in v4)

A different failure of the same family showed up the next session. The supervisor wrote a confident "insight" explaining a state change: STATUS in HANDOFF.md had flipped from `NEEDS_HUMAN` back to `BLOCKED` between two ticks, and the supervisor's prose framed this as "the orchestrator's regrounding mechanism: when `SIMPLELOOP_REGROUND_EVERY` fires, the supervisor needs to be invoked even over a stage gate, and the only way to invoke the supervisor is to set STATUS=BLOCKED." That's a tidy mechanism. It's also wrong: `bin/simpleloop-run.sh:102-107` halts on `NEEDS_HUMAN` *before* the regrounding logic at line 333 ever runs. The orchestrator structurally cannot flip STATUS the way the supervisor described.

Who actually flipped STATUS? The human - mid-session, doing hands-on inspection. The supervisor didn't see that happen and had no observed cause for the change. So it filled in a gap with a plausible-sounding mechanism it had not verified. That's confabulation, not lying: the supervisor wasn't trying to mislead anyone; it was treating "explain the state change" as part of its job and producing an answer-shaped output where evidence was actually absent.

The cost isn't zero. The morning reviewer reads HANDOFF prose as evidence. Confabulated mechanisms enter the audit trail as fact. Three weeks later when someone asks "did the orchestrator ever auto-flip STATUS for regrounding?" the prose says yes; the code says no; reconciliation costs time. Worse, the confabulation pattern often co-occurs with real boundary violations - in this same session the supervisor's prose said "I did not tick Task 26 (STAGE GATE)" while the WORKPLAN diff showed `[ ]→[x]` on that exact line. (The human had ticked it; I initially mis-attributed it to the supervisor. Provenance on uncommitted edits is unrecoverable from the file alone, so the prose-vs-file disagreement was real evidence but didn't identify the actor.)

The fix is a hard rule in `templates/prompts/supervisor.md`:

> Do not invent mechanisms to explain observations you did not cause. If `STATUS`, a tick count, or a counter changed between your last tick and this one and you did not make that change, write "I do not know what changed X; possible external mutation by the human or another tool." A plausible-sounding fabricated cause is worse than "I don't know" - the morning reviewer treats your prose as evidence, so unverified mechanisms enter the record as fact. Confabulated insights have a specific shape: they sound like they reference orchestrator behaviour ("the regrounding mechanism flipped STATUS", "the sweep ticked the box") without you having observed that behaviour directly. State what you observed; mark unknowns explicitly.

This is loud-failure discipline applied to narrative. The supervisor's prose is a deliverable like any other; failing to mark uncertainty in it is exactly the same kind of silent failure as letting `--source csv` silently drop duplicates. The morning reviewer pays for both in the same currency - time spent reconciling reality against a confidently-stated-but-wrong record. Codified in the supervisor template; first tick to run under the new rule was the 09:00 Task 35 review, which produced a clean APPROVE with cited evidence and no narrative ornament.

---

## Lesson 5: Determinism gates LLM judgment

Both projects share a discipline that's worth stating explicitly: **deterministic checks must pass before LLM judgment is consulted.** SimpleLoop's CLAUDE.md says it directly: "Supervisor cannot mark its own homework: deterministic checks gate approval before LLM judgment." ccloop's `check_stage_gates()` function enforces this structurally - it parses WORKPLAN.md, walks task lines sequentially, and refuses to advance the loop if a gate is reached but unapproved. The function returns a deterministic boolean; no LLM is consulted.

This is the design move that makes LLM-driven autonomy tractable. The LLM is good at judgment about ambiguous cases ("did the coder's commit address the task's spirit, or just its letter?"). It is bad at judgment when the question has a deterministic answer (`pytest exited 0` vs `pytest exited 1`). If you let LLM judgment override deterministic results, you get the worst of both: the LLM's ambiguity around answers that should be unambiguous.

ccloop captures this as: "Stage gates were prompt instructions that CC obeyed within a single iteration but ignored across iterations... Fix: `check_stage_gates()` runs before each iteration." The structural enforcement covers the failure mode where a fresh CC session starts, reads "awaiting human review" in `HANDOFF.md`, and proceeds anyway because the prompt instruction has decayed across the session boundary. Prompt-only enforcement is aspirational; structural enforcement is real.

SimpleLoop adopts the same pattern at a different layer. Its supervisor prompt explicitly says: "If `checks.sh` exists in the project root, run it. If it exits non-zero, REJECT regardless of any other judgment. Deterministic checks gate approval; you do not override them." The supervisor is allowed to reject for judgment reasons too, but it is never allowed to *approve* over a failing deterministic check.

The pattern generalises. Wherever you have an LLM agent making decisions, identify the subset of decisions that have deterministic answers and gate them with code, not prompt instructions. Reserve LLM judgment for the genuinely ambiguous remainder.

**A live example from Stage 2.** The supervisor at the 20:00 tick caught an API drift that would have produced silent reconciliation otherwise. WORKPLAN's smoke command for Task 12 referenced `PersonaRegistry.from_dir(...)` - but the actual public method in the existing code is `.load(...)`. The supervisor noticed, flagged it in HANDOFF "Notes for next agent" *as a discrepancy to be explicitly resolved*, and refused to silently fix one side or the other. That's the pattern in its sharpest form: when evidence does not match the spec's letter, surface the gap as evidence for the next decision rather than reconciling it implicitly. A less rigorous supervisor would have either edited the WORKPLAN's smoke text to match the code (silent spec drift) or written the code to match the WORKPLAN's smoke (silent API addition). Both are silent reconciliation; both are how specs and code drift apart without anyone noticing.

---

## Lesson 6: Async beats sync; files beat sockets

The most striking design choice both projects share is **the absence of process coordination.** SimpleLoop's `CLAUDE.md` calls it out: "Asynchronous handoff: the absence of process coordination is the feature, not a gap. One agent writes, exits, the next tick reads. No locks, no races."

This eliminates entire classes of bugs. There's no IPC layer to fail. There's no coordinator to crash. There's no port to allocate, no protocol to version, no message format to extend. If you want to know what happened, you `cat HANDOFF.md`. If you want to recover from a corrupted state, you `vim HANDOFF.md`. If you want to step the system manually, you edit the STATUS field and run `~/bin/simpleloop-run.sh`. The system is debuggable from a tty.

The pattern compounds in nice ways:

- **Crash recovery is free.** If a tick dies mid-claude-run, the next cron firing reads STATUS and proceeds. No "is the previous session still alive?" probe; the question doesn't apply.
- **Time-travel debugging is built in.** Every tick writes a log file; every commit is a snapshot; HANDOFF history is preserved in git. Reconstructing a night's run is `git log` plus `cat .simpleloop/log/*.log`.
- **Schedule changes are trivial.** Want to halt the loop? Remove the cron line. Want to slow it? Change `*/15` to `*/30`. No service to restart, no daemon to reconfigure.

But there's a catch I discovered today, and it's the kind of catch that only shows up under real load. **The async assumption depends on each tick finishing before the next one starts.** SimpleLoop's original design assumed 15-minute intervals and 6-minute coder ticks - 9 minutes of margin. Today I shortened the cron interval to 5 minutes for speed, and Task 7 took 15 minutes. Without a lock, three claudes would have been running simultaneously against the same `HANDOFF.md`, racing on edits.

The fix was a five-line `flock` patch (D21). Within 30 minutes of deploying it, the lock caught its first real overlap (Task 7 ran 15 minutes; cron firings at 19:00 and 19:05 both hit the lock and exited cleanly). The lock made the async-via-cron assumption robust at faster intervals. Without it, the same shorter interval would have produced state corruption silently.

The lesson is not "async is bad" or "always use locks." It's: **the assumption that ticks finish within the cron interval is load-bearing. When you change the interval, you have to revisit the assumption.**

---

## Lesson 7: Test where complexity is; validate in prod where simplicity is

ccloop ships with zero automated tests. Its `CLAUDE.md` says, plainly: "No automated tests. Tested manually." The validation surface is `bash -n ccloop && bash -n lib/core.sh && bash -n lib/commands.sh && bash -n lib/scoring.sh` (syntax checking only). And yet ccloop ran successfully on real production projects - SparkCore Phase 1 (3 runs, 119 tests built) and the Portfolio Audit (2 iterations, 15 projects).

SimpleLoop ships with 58 bats-core tests across 13 files, ~5 second runtime. Every dispatch path, every halt status, every counter-increment behaviour, every `Check:` parsing edge case has a test.

Why the difference? **Complexity.** ccloop has one agent (the coder) doing one thing (run claude, check, commit, repeat). The state machine fits in your head. SimpleLoop has two agents (supervisor + coder) with five STATUS values, three counter mechanisms (fail, stagnation, supervisor-tick), four sweep/check features (D17, D18, D19, D20), and dispatch logic that has to handle each combination. The state machine doesn't fit in your head. Tests are the compensation.

This generalises to a useful heuristic: **test where state-space size exceeds what you can manually validate.** A small system with one branch can be validated by running it and watching. A larger system with N orthogonal mechanisms produces N! interactions that have to be checked individually, and tests are how you stay honest about which interactions you've actually exercised.

The corollary: **don't add tests as a default; add them as a response to size.** ccloop's lack of tests is not a bug - it's appropriate to its complexity. Adding tests would be tax without benefit. SimpleLoop's heavy test investment is appropriate to its complexity. Lighter testing would leave gaps that real users would find first.

---

## Lesson 8: Meta-review reveals what supervisors structurally cannot

This lesson came directly out of today's session, and I think it generalises to any LLM-supervised system.

The supervisor and the coder in SimpleLoop are the same model class (claude-opus-4-7), reading the same prompt family, with similar mental shortcuts. When the supervisor approves the coder's work, it's like a writer self-editing their own copy: some things leak through that a fresh pair of eyes would catch immediately. This is structural bias, not a flaw of any particular run.

I ran an audit pass over the first 4 tasks of today's voxmachina build using the session JSONLs (which Claude Code stores automatically at `~/.claude/projects/<encoded>/<uuid>.jsonl`, one per tick). Each audit category turned up at least one finding:

- **Evidence-vs-claim:** the supervisor cited "26 tests passing" for Task 5 - I checked the test file and confirmed they really existed. Supervisor's citations are accurate. (Positive finding; saves audit work.)
- **Spec-vs-letter drift:** Task 1's WORKPLAN line dropped one of the spec's four Done-when criteria. The coder noticed and added it back. The supervisor mislabelled the addition as "beyond-spec" rather than "spec-restored." Minor drift in framing.
- **Workaround creep:** the `tests/conftest.py` added in Task 1 papers over a permission gap. The 54 fake test failures on system pytest got framed as "pre-existing noise" instead of "wrong interpreter." This is the noise-floor problem from Lesson 4.
- **Bar erosion:** comparing Task 1's supervisor verdict to Task 4's, rigor stayed constant. (Positive finding.)
- **Permission-policy compounding:** every coder tick rediscovered the same workaround for the missing `Bash(./venv/bin/python -m pytest *)` allow rule, burning 5-15 tool calls per task. The cumulative cost across 4 tasks was substantial. The fix (one new allow-list rule) eliminated the entire class.

The biggest finding wasn't in any of those categories. It was structural: **the deployed orchestrator at `~/bin/simpleloop-run.sh` was 184 lines while the source at `~/simpleloop/bin/simpleloop-run.sh` was 421 lines.** The deploy step in SimpleLoop's install instructions is `cp source target`, a one-time copy with no version pinning. After several development sessions, the source moved forward (D17/D18/D19/D20 were added) and the deployed never caught up. The voxmachina loop had been running on the v1 orchestrator for the entire dogfood, missing four of the major features its own `CLAUDE.md` advertised as live. No single tick of the supervisor would have caught this; you only see it by stepping outside the loop and asking "is the system actually doing what we think it's doing?"

The fix was a one-line `cp` to redeploy, then a symlink to make drift structurally impossible going forward (`ln -s source target` cannot drift; the deployed IS the source). But the lesson is more general: **agents inside a loop have a constrained view. Periodic external review by a different model instance, or the human, or a checksum/diff, catches the things no internal supervisor can see.** The audit didn't find supervisor bugs; it found context-shaped blind spots.

---

## Lesson 9: Deployed-vs-source can drift silently

Sub-lesson of the above, worth pulling out separately because it's a generalisable failure mode I hadn't named before today.

When you deploy via `cp source target` and someone updates the source later, the deployed copy is frozen at install time. There's no version pinning, no checksum check, no "you have v0.4 deployed, source is v0.7" warning. The deployed copy is whatever was copied at first install, possibly months ago.

Three options to prevent this:

1. **Symlink (preventive).** `ln -s source target`. Updates flow through automatically. Drift is structurally impossible. The cost: any change to source is live on the next invocation, so a half-broken commit breaks all consumers. Mitigation: a test suite gating what lands in source.

2. **Checksum check at runtime (detective).** The deployed script compares its own SHA against the source on first invocation per session, logs a warning if they differ. Cheap, catches drift quickly, but requires the deployed script to know where the source is.

3. **Re-deploy hook in setup.sh (semi-preventive).** The setup script for new projects also re-checks the deployed copy and overwrites if stale. Helps for projects re-running setup; misses long-running projects.

I chose option 1 for SimpleLoop. The bats test suite (58 tests, ~5s) gates what lands in source. The cost-benefit is right: live updates are usually fine, the tests catch what isn't, and the symlink eliminates the entire silent-drift class.

The general principle: **when an artifact is being actively developed, prefer symlinks (or version-pinned references). When an artifact is intentionally frozen, prefer copies.** SimpleLoop's orchestrator is being actively developed; it should symlink. A versioned release artifact you've stamped 1.4.0 should be a copy with its version baked in.

---

## Lesson 10: Pace matters; idle time is waste

Today produced concrete numbers I didn't have before. Across four real coder runs, average wall-clock was ~5 minutes (range 3.5 - 6.5). Across five real supervisor runs, average was ~2 minutes. At a 15-minute cron interval, that's 66% idle time on coder ticks and 87% idle time on supervisor ticks.

If your task is "73 WORKPLAN tasks × ~2 ticks per task (coder + supervisor) × 15 minutes per tick," that's 36+ hours of wall clock to drive to completion. At 5 minutes per tick, with the concurrency lock from Lesson 6 making it safe, it's about 12 hours. The 3x speedup is real, and it cost almost nothing - one `flock` patch, one crontab edit.

The lesson is more general than "shorten the interval." It's: **measure what you're actually doing before you defend the cadence.** I'd defended 15-minute ticks based on "bounded blast radius per tick" and "less time for the human to intervene" - both real concerns at design time, but neither remained binding once I had data showing ticks finish in ~5 minutes. The original 15-minute interval was a guess made when no data existed. Once data existed, the guess became the bottleneck.

A related lesson worth naming: **the Anthropic prompt cache TTL is 5 minutes by default, but Claude Code explicitly opts into 1-hour TTL** by setting `cache_control: {"type":"ephemeral","ttl":"1h"}` on its system prompts and tool definitions. The 1-hour TTL costs 2x base for cache writes (vs 1.25x for the 5-minute default) but survives across many cron firings. You can confirm which TTL is in use by inspecting any tick's JSON output for `ephemeral_1h_input_tokens` vs `ephemeral_5m_input_tokens` - Claude Code today writes everything as 1-hour. That means the natural breakpoint analysis above generalises: under 5 minutes for the 5-min default, under an hour for explicit 1-hour caches. Anywhere SimpleLoop ends up sitting in cron cadence (the current */5 default included) is well inside the 1-hour cache window. Cache TTL is not the cadence bottleneck; tick duration is.

---

## Lesson 11: Token economics is part of the loop's contract

Tokens are the only resource an autonomous loop genuinely cannot replenish. CPU time is free; disk is free; an extra cron firing costs nothing if the work doesn't fire. But a Claude tick consumes irreplaceable subscription quota, and an unattended loop that burns through it has failed even if every individual tick was correct. Both ccloop and SimpleLoop v1.0-v1.6 were silent about this. **SimpleLoop v1.7 (2026-05-11) made token-accounting a first-class concern in the loop, after an overnight session against voxmachina pushed weekly quota usage from 0% to 89% before anyone noticed.**

Three sub-mechanisms landed together: **per-mode model selection** (Sonnet for coder work, Opus for supervisor and regrounding - cheaper per token than running Opus for everything, justified because coder ticks are mechanical-with-judgement while supervisor judgement is the highest-stakes work in the loop), **size-triggered context.md truncation** (40k char ceiling with bullet-boundary snap and a 500-byte pointer-line headroom for idempotency), and **per-tick token logging plus a daily quota cap** with `STATUS=NEEDS_HUMAN` halt and a markdown summary in HANDOFF.

The interesting work wasn't building the mechanisms - it was discovering the right metric to enforce them against. The first version of the parser had three bugs, all of which surfaced on the FIRST real tick after deployment:

1. **Double-counting via `iterations[]`.** Claude's `--output-format=json` emits a top-level `usage` block AND a nested `iterations` array, each with their own `input_tokens` / `output_tokens` fields. The naive `grep | awk '{s+=$1}'` pipeline summed both, double-counting the totals.
2. **Missing `cache_creation_input_tokens`.** Cache-write tokens count toward Max plan rate limits at 1.25x base (or 2x for 1-hour TTL). The first parser didn't capture this field at all - real coder ticks were silently leaking ~63k cache_creation tokens per tick that nobody was counting.
3. **Mis-handled assumption about `cache_read_input_tokens`.** When I first saw the 810k cache_read field in the JSON, I assumed it counted 1:1 toward quota and raised an alarm about "189x undercount." Web research into Anthropic's actual docs corrected this: **cache reads cost 10% in USD AND bypass ITPM entirely.** They should be logged for visibility but excluded from the budget.

The third bug was the costliest because it was a *framing* bug, not a math bug. I'd reached for emergency-mode language ("stop the bleed") immediately after the careful analysis had reached the opposite conclusion. The user's live dashboard observation - weekly went 89%→90% across the same ticks I was projecting as catastrophic - was the ground-truth signal that I was wrong. **The lesson: when the parser's projection diverges from the human's actual dashboard, the dashboard wins. The parser is a proxy.**

Picking the right budget metric mattered too. Three candidates were on the table:

- `total_tokens` (input + output, naive sum). Wrong: missed cache_creation entirely.
- `total_cost_usd` (extracted from the JSON's cost field). Wrong: USD pricing reflects enterprise-billing weights (output is 5x input price for margin/elasticity reasons), not the underlying GPU forward-pass cost that Max plan quotas track.
- **`quota_tokens` = input + cache_creation + output.** The three token types that count toward Anthropic Max plan rate limits per docs. Pure-bash extractable. Stable across model families. **This is the metric that landed.**

Cache hit ratio gets the same treatment: the analyst on this very project (a different LLM consulted via AI Studio) flagged that `cache_read / (cache_read + cache_creation)` is misleading when fresh `input_tokens` are large (e.g. a pasted error log), because it ignores the input contribution. The corrected formula `cache_read / (input + cache_creation + cache_read)` puts all input tokens in the denominator and correctly drops the ratio when uncached pastes appear. For typical ticks (low input, mostly cached) the two formulas agree to 4 decimals; the divergence only appears under specific load shapes that look fine until they don't. Worked example: Appendix G.

A per-mode usage summary tool (`bin/simpleloop-usage-summary.sh`) emerged from the same work: parses today's JSONL, aggregates by (mode, model_family), prints ticks + quota_tokens + cache_read + avg ratio + cost. Useful for spotting prefix drift (sudden cache_hit_ratio drop), comparing coder vs supervisor efficiency, and deciding whether the day's accumulated spend is near a dashboard threshold. The tool exists because production data is too rich to read by `cat`-ing JSONL lines; you need an aggregator.

The biggest practical surprise: **the "raise budget + reset STATUS" operational cycle is itself a forcing-function checkpoint.** The first 500k cap fired within ~1 tick of session restart (because today's morning ticks had already consumed 420k). The halt forced a manual decision: check the dashboard, decide whether headroom remains, edit run.sh, reset STATUS. Then it fired again at 750k, then at 1.5M. Each iteration added a few minutes of friction but kept the human in the loop on budget decisions. The alternative (no cap, or a very loose cap) is the loop running uninterrupted toward the *real* dashboard ceiling - which is exactly the failure mode this whole mechanism exists to prevent. **A tight safety net that fires often is more valuable than a generous net that fires once when it's too late.** Worked example walkthrough: Appendix G.

---

## What's still open

I'd be lying if I said I had everything figured out. Three open questions I'm still working through:

**WORKPLAN immutability vs replanning.** The current discipline assumes the human's initial plan is good enough that the agent should never revise it. In practice, plans need adjusting - new information surfaces, dependencies shift, scope changes. SimpleLoop handles this by halting and waiting for human revision, which is fine for overnight runs. But "the plan was wrong, and we discovered it at 3am" is a real case. A future SimpleLoop might allow agent-proposed WORKPLAN amendments that the human approves in batch in the morning, similar to how blockers are handled. Not in v1; possibly in v2.

**Multi-project parallel orchestration.** Today's deployment runs one SimpleLoop per project. If I have five projects, that's five crontabs, five `.simpleloop/` directories, five sets of logs. There's no aggregate dashboard. A future capability worth investigating: a "fleet" view where one orchestrator dispatches across multiple projects, surfacing which loops are blocked, which are progressing, which are idle. Not urgent; not in scope for v1 or v2.

**Cost / token budget transparency** ~~Both projects today are silent about LLM cost...~~ RESOLVED 2026-05-11 in SimpleLoop v1.7 - see Lesson 11 and Appendix G. The skeleton was indeed the existing counter pattern; the change was a per-mode model selection + context truncation + per-tick token logging + daily quota_tokens cap. The interesting work turned out to be picking the *right* metric (quota_tokens = input + cache_creation + output, NOT total tokens or USD), which required real-claude data to discover.

**Multi-loop budget coordination.** Now that one SimpleLoop tracks token spend against a daily cap, the next question surfaces: what happens when two SimpleLoops run against the same user's Max plan quota? The current design's global `~/.simpleloop/usage/` is correct for accounting, but two loops can each see "I'm under my cap" while collectively exceeding the user's weekly quota. Some kind of cross-loop coordination (shared budget file with file-locking? Aggregate cap that respects per-project allocation?) is the next frontier. Not yet a real problem because nobody runs two SimpleLoops concurrently, but the design space is open.

---

## Closing: the compounding pattern

The thing that surprised me most working through both projects is how much each one taught me about the *next* one. ccloop taught me that file-based coordination works at scale. That insight became SimpleLoop's load-bearing assumption. SimpleLoop's first dogfood on sparkforge taught me that cwd-anchoring and tracker-drift are real failure modes. Those insights became D14, D16, D18.

Today's session taught me that **the deployed binary can drift from the source silently**, that **noise floors normalise themselves**, and that **5-minute cron intervals require concurrency locks to be safe**. Those insights are now D21 and the symlink-deploy pattern, and they'll be load-bearing assumptions for whatever comes after SimpleLoop.

The discipline that makes this compounding work isn't any individual technique. It's the willingness to **dogfood the system against real projects** (not toy ones), **trace failures back to root causes** (not hide them with retries), and **document the decisions in a way the next project can read.** ccloop's `README.md "How It Evolved"` section is the model: each version listed its problem, its fix, and the rationale. SimpleLoop's spec D1-D21 follows the same pattern.

The cost of that documentation discipline is real - every decision takes longer to make if you have to write down the reasoning. The benefit is also real, and it doesn't show up until you're building project N+1 and you find yourself reaching for a pattern you wrote down a year ago. Today's session reached for ccloop's `check_stage_gates()` pattern (deterministic enforcement, not prompt-based) when designing SimpleLoop's Stage Gate behaviour. That move saved hours. It only worked because someone (me) had written down *why* `check_stage_gates()` existed and what failure mode it addressed, instead of just shipping the function.

So if there's one meta-lesson across the two projects, it's this: **the loop is software you can write in a weekend. The compounding value comes from the documented rationale that survives between weekends.** Both projects survived a year-plus of "I forgot why I did that" and the answer was always in the spec or the README.

That's the version of these lessons I'd want to read if I were starting fresh on a third project tomorrow.

---

**Source material:** `/tmp/simpleloop-ccloop-learnings.md` (raw survey, 39KB, 12 sections, ~100 verbatim quotes with file:line citations). Generated by a research subagent on 2026-05-10.

**Today's audit findings** that fed into Lessons 4, 6, 8, 9, 10 are preserved in `~/voxmachina/HANDOFF.md` git history (specifically the supervisor's 18:30 tick gate-readiness summary) and `~/voxmachina/context.md`.

**Follow-up tasks queued:**
- Verify the symlink/cp drift-prevention pattern works after a SimpleLoop release cycle (run setup on a fresh project, verify symlink lands).
- Add a `simpleloop-audit` script that automates Lesson 8's meta-review (the manual audit pass took ~10 minutes; a tool could batch it across recent ticks).
- Decide whether D21 (concurrency lock) becomes part of SimpleLoop v1.7 spec or stays as an informal addition.
- Insert a "fix `_discover_blog_posts` pagination categorisation" task in WORKPLAN before Stage 5 tools start consuming the cache.

---

## Appendix A: Anti-patterns - what was tried and rejected

Most design writeups document what was kept. The complement - what was tried or proposed and rejected, with rationale - is often higher-signal because it shows where the design space narrows. Both projects have explicit rejection sections worth pulling together.

### From SimpleLoop's design phase

Four major architectures were considered and rejected for v1, documented in README.md §6:

**Option A: Modify ccloop to inject a supervisor agent at stage gates.** Rejected because it "couples SimpleLoop to ccloop's internals and inherits its complexity." Status: "May revisit if ccloop integration becomes valuable later." The lesson: **avoid fork-and-modify when a fresh start is cheap.** Sometimes the existing system's coupling cost exceeds its borrowed value, especially when the new system has a different design centre (here: overnight unattended runs versus 2-3 hour driven runs).

**Option B: Two long-running daemons (coder daemon + supervisor daemon) with IPC.** Rejected because it "adds operational complexity (process management, restarts, port allocation) without solving any problem better than file-based coordination." The lesson: **operational complexity is real cost; if a simpler design solves the same problem, the simpler design wins.** The temptation to use "real" infrastructure (daemons, queues, sockets) is strong when you've built systems with them before. The discipline is to reject it when files and cron will do.

**Option D: Multiple coders working in parallel on different tasks.** Rejected because it "requires task-level locking, branch management, and merge resolution." The lesson is generalisable: **concurrent agents are a research problem masquerading as an engineering one.** Sequential agents on a single task surface produce reviewable diffs. Parallel agents on independent tasks produce merge conflicts you'd need supervised merging to resolve - at which point you're either doing more orchestration work than the parallelism saved you, or you're shipping merge conflicts.

**Option E (partial rejection): Replace the LLM supervisor with deterministic rules.** The proposal was to fully replace the LLM supervisor with hard-coded checks (tests pass, files exist, lint clean). Rejected as the *only* mechanism because "the value of an LLM supervisor is judgment about ambiguous cases." But adopted as a *complement*: "the supervisor prompt should defer to deterministic checks where they exist, and only exercise judgment where they do not." This is the cleanest version of Lesson 5's principle: **deterministic rules and LLM judgment are not alternatives; they layer.** The deterministic layer makes the LLM layer tractable.

### From ccloop's pre-mortem and dogfood

ccloop's v4 pre-mortem identified seven failure modes that were fixed before they could happen in production (Lesson 3 lists all seven). Less well-documented are the small subtle rejections in its source comments - the things that LOOK like bugs but are intentional:

- **`set -uo pipefail but NOT set -e`** - CC's non-zero exits must not kill the loop. Adding `set -e` would do the apparent-right-thing (error on failure) and the actual-wrong-thing (kill the loop on the very signal it's designed to handle).
- **`evaluate_score()` disables pipefail inside its eval subshell** - narrow exception to pipefail, deliberate. Pipeline-based SCORE_COMMANDs can have early-stage non-zero exits that don't actually indicate failure; pipefail would corrupt the output.
- **Don't quote `$delete_cmd` in `prune_items()`** - intentional word-splitting. Allows `"git tag -d"` as a delete command. Most bash style guides say "always quote variables"; this is a place where unquoting is the right call.
- **`grep -c ... || echo 0` is an antipattern.** `grep -c` always emits "N" to stdout (including zero). The `||` fallback never fires; instead it double-emits ("0\n0") when grep's exit is non-zero under pipefail. Use `|| true` outside the pipeline.

**The common thread across ccloop's micro-rejections:** they're the kind of things a code review would flag as "wait, isn't this wrong?" The author had to write comments justifying each one to prevent a well-meaning future agent (or human) from "fixing" the bug into existence.

### From SimpleLoop's CLAUDE.md "Things to Watch Out For"

- **Editing WORKPLAN.md or prompts/ from inside the loop breaks the design contract.** Enforced by prompt only - explicitly flagged as a "v2 candidate" for filesystem-level enforcement. The fact that this gap was identified and accepted as a known limitation is itself the lesson: **document where your enforcement is aspirational vs structural.** Aspirational enforcement can break under pressure (a confused agent edits the WORKPLAN despite the rule); structural enforcement cannot.
- **AskUserQuestion in an autonomous loop.** Surfaced today: a coder genuinely tried to call `AskUserQuestion` mid-tick, not realising there was no human in the read-loop at runtime. The harness rejected it, the coder pivoted, no harm done. Fix: a hard rule in both agent prompts forbidding it, with a pointer to the supported escalation channels (STATUS:BLOCKED for the coder; ESCALATE-NEEDS-HUMAN for the supervisor). Lesson: **agents need to be told explicitly what operating mode they're in.** "You are autonomous" cannot be assumed; it has to be in the prompt.

### The meta-lesson

What unites all these rejections is the same principle Lesson 3 names: **every safety rail addresses a real observed failure.** The corollary is sharper: **every rejected option avoids a specific failure mode you can name.** "We rejected daemons" is platitudes. "We rejected daemons because process-management adds restart-policy complexity without solving any problem that file-coordination doesn't" is engineering.

---

## Appendix B: A day in the life of a tick

Abstract descriptions of the loop are easy to write and hard to learn from. This section walks one real tick from cron-fire to commit, step by step. The tick is `20260510-195501` - the coder run that shipped Task 11 (persona registry update) on commit `fe66d84`. Time references are IST.

**19:55:01 - cron fires.**
The cron line `*/5 * * * * /home/user/voxmachina/.simpleloop/run.sh >/dev/null 2>&1` triggers. The cron daemon spawns `/bin/sh` to invoke the script (cwd defaults to `$HOME`). stdout and stderr are redirected to `/dev/null` - anything the orchestrator writes to those streams is discarded.

**19:55:01 - wrapper script runs.**
`.simpleloop/run.sh` is a 3-line wrapper that exports `SIMPLELOOP_PROJECT`, adds `$HOME/bin` to PATH, and `exec`'s the real orchestrator. The wrapper exists because cron doesn't load `.bashrc` and the orchestrator needs `$HOME/bin` on PATH to find `claude`. The `exec` replaces the shell process - one fewer process in the chain.

**19:55:01 - orchestrator starts, fail-fast checks.**
`set -euo pipefail` (line 14) puts the script in strict mode. PROJECT_DIR existence is verified. `cd "$PROJECT_DIR"` runs - this is the cwd anchor from D14, the line whose absence broke the v1 sparkforge dogfood. Without it, claude inherits `cwd=$HOME` and never finds the project's `.claude/settings.json` for permission grants.

**19:55:01 - flock acquired (D21).**
```
LOCK_FILE="$PROJECT_DIR/.simpleloop/run.lock"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then ... fi
```
Opens file descriptor 9 on `.simpleloop/run.lock` for write. Tries `flock -n` (non-blocking exclusive lock). The previous tick (19:50 supervisor) finished cleanly several minutes ago and released the lock when its process exited. So this tick acquires the lock immediately and proceeds.

**19:55:01 - log file created, tick start logged.**
`TIMESTAMP=$(date +%Y%m%d-%H%M%S)` produces `20260510-195501`. `LOG_FILE` is set. The tick-start header is `tee`'d into the log.

**19:55:01 - STATUS read and dispatched.**
`grep -m1 '^STATUS:' HANDOFF.md` → `READY`. Halt-dispatch case statement falls through (READY is not a halt status). D18 startup-sweep is checked - marker `.simpleloop/sweep_done` exists from the 18:55 tick, sweep skipped silently. D20 cites check runs its counter logic - counter increments, not yet at SIMPLELOOP_CITES_EVERY=10, skipped silently. D17 NEXT_TICK_AFTER absent, fall through. Mode selected: READY → coder. D19 regrounding check: this is a coder tick (not supervisor), regrounding doesn't apply.

**19:55:02 - claude invocation.**
```
claude \
    --append-system-prompt "$(cat "$PROMPT_FILE")" \
    --print \
    --model "$MODEL" \
    "Begin coding-agent work. Read HANDOFF.md, context.md, and WORKPLAN.md..."
    >>"$LOG_FILE" 2>&1 || EXIT_CODE=$?
```
Claude starts. The orchestrator's bash is now blocked at this line waiting for claude to exit. The lock on fd 9 is held throughout. If a second cron firing arrives during this window (it would at 20:00:01), it would try `flock -n 9`, fail, log the skip event to `skipped.log`, and exit cleanly. That's exactly what happens four times across today's longer-running coder ticks.

**19:55:02 to 19:59:14 - claude's coder turn.**
The coder reads HANDOFF.md (sees Current task = Task 11), reads WORKPLAN.md (locates Task 11's full text), reads context.md (sees the carry-forward gotchas including the harness-allow-list notes from earlier in the day), reads `git log -3 --oneline` (sees recent task commits). Reads `src/voxmachina/personas.py` to understand the current model. Reads `tests/test_personas.py` for the existing test surface. Writes the new code (adds `identity_policy` validation, `preferred_call_windows` field). Writes new tests. Runs `./venv/bin/python -m pytest tests/test_personas*.py -v` (now pre-approved per the venv-pytest allow rule we added in the audit pass). Sees 12/12 pass. Runs the full suite: 328/328 green. `git add` named files (never `-A`, never `.`). `git commit -m "feat: persona model accepts identity_policy=open + preferred_call_windows (Task 11)"`. Rewrites HANDOFF.md with STATUS: BLOCKED, completion claim citing commit fe66d84.

**19:59:14 - claude exits.**
Exit code 0 (success). Orchestrator's `|| EXIT_CODE=$?` captures it. The bash script is still running; lock on fd 9 is still held.

**19:59:14 - orchestrator post-claude logic.**
Logs `"Mode coding-agent exited with code 0"`. Three-strikes check: exit was 0, so `rm -f "$FAIL_COUNT_FILE"` (clear the counter). Stagnation check: MODE was coder, so the supervisor-only stagnation logic doesn't fire.

**19:59:14 - orchestrator exits.**
`exit 0`. Shell process terminates. Kernel closes fd 9. Lock released.

**The visible artifacts after this tick:**
- `.simpleloop/log/20260510-195501.log` (a few kilobytes of orchestrator log + claude's final-message text)
- `fe66d84` commit on the main branch (the actual code change)
- `HANDOFF.md` rewritten (Most recent action, Blocker as completion claim, STATUS: BLOCKED)
- `context.md` potentially appended (if the coder learned something new - this tick: no new entry)
- `WORKPLAN.md` unchanged (immutable to agents)

**Total elapsed wall-clock:** about 4 minutes 13 seconds. Of which the orchestrator's bash work was under a second; the rest was claude doing the actual coding turn.

**What did NOT happen on this tick:**
- No human intervention. (Whole point.)
- No file conflicts. (Async-via-files plus the lock.)
- No state lost. (HANDOFF persists between processes; nothing was held only in memory.)
- No retry. (Exit 0 means it worked; counters reset.)
- No prompt drift. (Prompt file is read fresh from `prompts/coding-agent.md` every tick.)

**What WILL happen next:**
- 20:00:01 cron fires. Orchestrator runs. STATUS=BLOCKED. Dispatches supervisor. Supervisor verifies fe66d84. APPROVE expected.
- 20:00ish supervisor exits with STATUS=READY, Current task advanced to Task 12.
- 20:05:01 cron fires. Coder dispatched on Task 12. Cycle repeats.

This is what running while you sleep actually looks like, one tick at a time. Multiply by ~73 tasks across an overnight, account for occasional stuck-blocker → supervisor-unblock cycles, and you have an eight-hour autonomous build.

---

## Appendix C: Design principles, distilled

> **FROZEN SNAPSHOT (as of 2026-05-11) - not maintained.** The canonical,
> maintained principle registry is
> [`DESIGN-PRINCIPLES.md`](DESIGN-PRINCIPLES.md) (37 principles, seven
> clusters as of v8/2026-05-18). The counts below (34 principles, six
> clusters) are preserved as the historical record of this run's
> distillation; do not reconcile them upward here - add new principles to
> the canonical card instead. Registry divergence resolved 2026-06-17:
> one canonical registry chosen, this in-essay copy explicitly frozen so
> no future agent mistakes it for the live list.

A condensed reference. Each principle is a one-line statement plus a brief gloss. Use as a checklist when designing future loops, or as a starting point for design conversations. The narrative essay above grounds each principle in incidents and rationale; this is the fridge-magnet version once you've internalised the narrative.

Principles are grouped into six thematic clusters (5 in v6, +1 in v7 for token economics) but retain their original numbering so all in-text cross-references stay stable. Number != position; rely on the bold prefix when scanning. 34 principles total as of 2026-05-11.

### Design forcing function and core architecture (1-4)

**1. The eight-hour question is the design forcing function.** "Does it survive being unattended for eight hours, and can the human reconstruct what happened from the files on disk?" If no, reject the design.

**2. File-based coordination over process coordination.** Files persist; processes crash. State on disk is recoverable; state in memory isn't. `cat` and `vim` beat dashboards.

**3. WORKPLAN is human-immutable; HANDOFF is agent-mutable.** The plan is sacred; the state is conversational. This split solves "fresh agent has no memory of what it was doing."

**4. STATUS field is the single decision point.** `grep -m1 '^STATUS:' HANDOFF.md` determines everything. No hidden state, no counters-only-in-logs.

### Failure modes, safety rails, and dispatch (5-11)

**5. Loud failure beats silent failure.** The default path is the path most users take. Make it the safe one. When in doubt, halt and escalate; never silently continue.

**6. Deterministic checks gate LLM judgment.** Tests, lints, file-exists checks must pass before LLM opinion is consulted. The supervisor cannot mark its own homework.

**7. Every safety rail addresses a real observed failure.** Pre-mortem is good; dogfood is better. Document the incident → decision chain so future maintainers see the trace.

**8. Cwd anchoring is load-bearing.** Cron sets cwd=$HOME by default. Without anchoring to PROJECT_DIR, project-scoped settings.json is never loaded. (See D14 for the full story.)

**9. Three-strikes circuit breaker.** Three consecutive non-zero exits → halt. Bounded retry beats unbounded retry.

**10. Stagnation detector.** Five consecutive supervisor ticks with zero closures → halt. Catches "pleasantly busy but not progressing."

**11. Asynchronous handoff is the feature, not a gap.** One agent writes, exits. Next tick reads. No locks, no races. (Add a lock only when ticks can outlive the cron interval; see D21.)

### Agent disciplines at tick time (12-17)

**12. Supervisor cites evidence.** Every APPROVE references a specific artifact: commit hash, file path, test name, output excerpt. "Looks good" is not approval.

**13. Coder writes candidates; supervisor picks one.** Blockers are conversations, not failures. The coder presents 2-5 options; the supervisor decides between them.

**14. Stage gates are human-only.** Agents never tick them. The supervisor's role at a stage gate is to halt and escalate, not to approve.

**15. Green-to-green only.** Every commit must leave the test suite passing. Multi-commit refactors must be split at WORKPLAN time.

**16. Test where complexity is; validate in prod where simplicity is.** ccloop (one agent, simple state machine) → manual testing in prod. SimpleLoop (two agents, five STATUS values, four feature mechanisms) → 58 bats tests.

**17. Symlinks beat cp for actively-developed tools.** `cp source target` freezes the deployed at install time. `ln -s` makes drift structurally impossible.

### Drift detection, audit, and operational discipline (18-24)

**18. Periodic meta-review beats per-tick review for cumulative drift.** D19 regrounding fires every 10 supervisor ticks. The same model that approved Task N has structural blind spots for cumulative trajectory; a fresh re-read catches them.

**19. External audit catches what supervisors can't.** A different model instance, the human, or a checksum/diff reviewing the trace from outside, catches things no inside-the-loop supervisor can see. Build the JSONL viewer; use it regularly.

**20. The noise floor is itself a bug.** When an agent normalises a category of failure as "expected noise to ignore" (e.g. "the 54 fake test failures are pre-existing"), that normalisation is the failure to investigate. Loud-failure defaults break down if the loud failure is reframed as expected.

**21. API drift surfaces as a discrepancy to be resolved, never reconciled silently.** If WORKPLAN's smoke text and code's actual public method disagree, flag the gap explicitly. Silently fixing either side is silent spec drift.

**22. The compounding pattern: build, dogfood, document, distil.** Each project teaches the next. The discipline that makes this work isn't any technique; it's writing down *why* you did things while the reasons are still fresh.

**23. An agent must be told explicitly that it is autonomous.** "You are autonomous" cannot be assumed from context; it has to be in the prompt, with the supported escalation channels named (STATUS:BLOCKED for blockers, ESCALATE-NEEDS-HUMAN for the supervisor, stage-gates for human review). Without that, agents will reach for interactive tools that have no human attached.

**24. Idle time is waste; measure before defending the cadence.** A 15-minute cron interval looks careful at design time. With observed task durations of 3-7 minutes, it produces 60-87% idle time. Shortening to 5 minutes (with a concurrency lock) is 3x speedup at near-zero risk. Measure what you actually do, then set the cadence.

### Human/agent boundary and verification-surface discipline (25-29)

**25. Human-authored amendments respect the same green-to-green rule as agent commits.** If you intervene mid-loop, run tests before `git commit`. The system's discipline is symmetric - the human-in-the-loop is not exempt from the rules written for the agents. (Worked example: Appendix D step 6 - I committed the Sparky→Amber rename before noticing that an existing test hardcoded the old opener string, then had to ship a follow-up commit to bring the suite back to green. A single test run before commit would have caught it.)

**26. Each verification layer must own a surface its operator can reach.** Coder verifies via pytest, file shape, ruff. Supervisor verifies via commit scope, cited evidence, test results. Human verifies via live systemd, real network with creds, hardware response. When a Done-when names a surface its nominal verifier cannot reach (e.g. coder-task asks for `systemctl --user is-enabled` but the cron-fired loop has no D-Bus), the answer is a new task class - INSTALL GATE - not more permissions for a verifier that lacks the environment. Three classes total: loop-verifiable (the default), STAGE GATE (subjective human review), INSTALL GATE (deployment verification on the human's machine). Worked example: Appendix E.

**27. Side-effect-producing tests must be opt-in via marker registration plus `addopts`, never opt-out via runtime skip.** A `@pytest.mark.integration` marker without a corresponding `addopts = "-m 'not integration'"` is decorative - the test still runs by default, and the only gate is whatever runtime env-var check the author remembered to add. That gate fails open whenever the env is present, which is most of the time in dev. A real-email-sending integration test ran on every default pytest invocation for weeks before this was noticed; the fix is one line of `pyproject.toml`. Discovered when an "integration smoke" email arrived during a routine local test run that nobody had asked for. Same shape as principle 5 (loud failure beats silent failure) applied to test collection.

**28. Pulled-forward integration smoke beats deferred batch integration test.** When a WORKPLAN concentrates end-to-end testing in a single batch stage near the end (typical signal: a stage labelled "scenarios", "demo flows", "synth tests", "full-flow validation"), insert a sanity-smoke task at the earliest stage where the substrate can run one end-to-end flow. One scenario, 2-4 turns, minimal assertions (tool was called, response non-empty). Cheap to author; surfaces wiring gaps before more stages stack on the same substrate. The smoke is a sanity check, not a substitute for the late batch tests. Codified as `~/.claude/rules/integration-smoke.md` and `simpleloop/templates/WORKPLAN.md` "Pulled-forward integration smoke" bullet. (Origin: voxmachina Stage 6 close - a single pulled-forward smoke found in 90 seconds that the receptionist persona was never being dispatched, despite Stages 2-6 all shipping green pytest contracts. The wiring deferral was documented in context.md but buried; without the pulled-forward smoke, the gap would have surfaced at Task 49 with eight more stages of substrate built on top. Worked example: Appendix F.)

**29. Human WORKPLAN amendments must commit BEFORE the next STATUS flip, not just be authored.** The "specific files only" coder discipline (`git add <file>`, never `git add -A`) protects against unrelated-file contamination but does NOT protect against same-file contamination when the file has uncommitted human edits the coder will absorb. The cleanest discipline: human edit → commit → verify `git status --porcelain` empty → only THEN flip STATUS. Corollary to principle 25: "respect green-to-green" is necessary but not sufficient; the commit must also exist before the next STATUS flip, otherwise the next coder's `git add <file>` absorbs the unstaged human edits alongside its own hunks and the supervisor's scope-rejection is the only thing standing between you and silent WORKPLAN drift. (Origin: voxmachina 2026-05-11 morning - I edited WORKPLAN.md to split Task 34 + insert Task 34a INSTALL GATE, did not commit, flipped STATUS to READY. The Task 37 closure commit `e604341` absorbed the unstaged edits; the supervisor REJECTed on scope; the coder retry `0e50c33` reverted only the wording while preserving the [x] flips, with the commit body explicitly inviting human ratification via a separate dated commit. Amendment re-applied at `d5cb93e`. The system caught the discipline failure exactly as designed; the lesson is the failure-mode name, not the existence of the discipline.)

### Token economics and budget discipline (30-34)

**30. Tokens are the only resource an autonomous loop cannot replenish.** CPU, disk, and cron cycles are free. Subscription quota is not. A loop that's correct but burns through weekly quota has failed even if every tick was correct. Token-accounting is a first-class concern of the orchestrator, not an afterthought. (Origin: SimpleLoop v1.0-v1.6 had no token visibility; voxmachina dogfood pushed weekly quota 0%→89% before anyone noticed. Lesson 11.)

**31. The budget metric must match the constraint, not the easiest extraction.** USD pricing reflects enterprise billing weights (output 5x input by margin choice) and diverges from the physical GPU-time that subscription quotas actually track. `total_tokens` (input + output) misses cache_creation entirely. **`quota_tokens` = input + cache_creation + output** is the closest pure-bash proxy for what Anthropic's Max-plan dashboard internally accounts. Pick the metric that matches the constraint your dashboard measures, not the one that's easiest to grep. (Origin: shipped wrong metric on first try; real-tick data exposed it within one tick. Lesson 11, Appendix G.)

**32. Cache reads are billing-distinct AND quota-distinct.** Anthropic docs confirm: `cache_read_input_tokens` cost 10% in USD AND bypass ITPM entirely on Sonnet/Opus. Logging them is useful (cache_hit_ratio is the single best signal of whether the loop's prompt architecture is working); summing them into the budget overcounts spend by 10x or more. The first SimpleLoop v1.7 parser made the mistake; the corrected one logs cache_read separately and excludes it from `quota_tokens`. (Origin: same false-alarm cycle that produced principle 31.)

**33. Token parsers must validate against real model output, not stubs.** Stubs verify regex correctness against an assumed schema; real claude reveals schema details no stub anticipates - top-level `usage` block vs nested `iterations[]` array (double-count trap), the `cache_creation_input_tokens` field's existence, the `ephemeral_5m` vs `ephemeral_1h` cache-TTL split, the `total_cost_usd` aggregation across all model families used in the tick (including any Haiku Claude Code dispatches internally). Pre-deployment smoke test against real claude (not just bats with stubs) is mandatory before relying on parser output for budget enforcement. (Origin: shipped parser passed 7 bats tests; failed against real claude immediately. Appendix G.)

**34. The user's billing dashboard is the ground truth; the loop's counter is a proxy.** Subscription accounting is opaque (Anthropic doesn't publish exact weighting per token type). Pure-bash parsers approximate it. Treat the loop's `quota_tokens` cap as a safety-net forcing function that produces decision checkpoints, not as a precise budget. When the parser's projection and the dashboard's reading diverge, the dashboard wins; investigate the parser, not the dashboard. (Origin: 2026-05-11 false alarm where parser-projected catastrophe disagreed with dashboard reality. Lesson 11.)

---

## Appendix D: The amendment cycle - when WORKPLAN immutability bites and the human intervenes

Lesson 2 makes a principled argument: WORKPLAN is human-immutable; agents flag issues they spot but cannot fix; the human owns the spec and can amend it. The Sparky→Amber rename earlier today walked the full cycle from agent-flag to human-amendment to clean-resume in about 25 minutes. It's the cleanest worked example I have of the discipline operating at every layer, including catching my own mistake as the human-in-the-loop. This appendix walks through it phase by phase in the order it actually happened.

### Phase 1: The agent detects the brand collision

**Time:** ~20:05, Task 12 coder run.

The coder reads WORKPLAN Task 12, which says verbatim:
> Author `config/personas/receptionist.toml` with the dictated opener ("Hello, you've reached Sparky, Alister's assistant at HumanSpark...")

The coder writes the file faithfully - the opener inside contains "Sparky" exactly as WORKPLAN specifies. While composing the persona prompt around that opener, the coder notices a subtle problem: the EA persona (`sparky.toml`, used when Alister calls in) and the new receptionist persona (used when anyone else calls in) would both have system prompts beginning "You are Sparky..." and both would speak openers carrying the Sparky brand. The EA's actual spoken opener doesn't surface the brand ("Morning Alister - what's up?") - but anyone reading both prompts side-by-side, or any future Stage-10 dispatch scenario testing "same input, different caller-ID → different opener," would see identical brand strings.

What the coder cannot do:
- Edit WORKPLAN.md to amend the dictated opener (WORKPLAN is immutable to agents)
- Skip Task 12 or refuse to ship (the task is well-formed and verifiable; refusing would burn the rejection counter)
- Silently rename the persona to something else (would diverge from WORKPLAN's literal text, supervisor would reject for scope drift)

What the coder does:
- Ships the file as WORKPLAN specifies, with "Sparky" in the receptionist opener.
- Adds an observation in the commit body and HANDOFF "Most recent action" section: *"Both personas speaking as 'Sparky' in their opener (the file is named `receptionist.toml` but the brand is the same) is the kind of thing that will trip up Stage-10 dispatch scenarios."*
- Sets `STATUS: BLOCKED`, exits cleanly.

This is the discipline in its cleanest form. The agent has reached the limit of its own authority. It flags the issue so the next reviewer (supervisor or human) sees it, but it does not paper over, expand scope, or replan unilaterally.

### Phase 2: The supervisor approves with the flag preserved

**Time:** ~20:10, supervisor tick.

The supervisor reads the coder's completion claim plus the brand-collision flag. The flag does NOT trigger a rejection because:
- The shipped file matches WORKPLAN's literal text (acceptance criterion satisfied).
- The Done-when conditions are met (file parses via PersonaRegistry, `allowed_tools` matches Decision A6's 7-tool subset, `identity_policy = "open"` is present, `preferred_call_windows` is set).
- The supervisor cannot fix the upstream issue any more than the coder could - WORKPLAN is immutable to it too.

The supervisor approves Task 12 (commit `bb4af58`). The coder's brand-collision flag is preserved verbatim in HANDOFF "Notes for next agent" so future regroundings (D19) and the human reviewer will see it. STATUS flips to READY, Current task advances to Task 13.

The supervisor did not over-reach. It did not silently insert a "Task 12.5: fix brand collision" line into WORKPLAN. It did not approve with a "looks fine to me, ignore the flag" framing. It carried the flag forward in HANDOFF for the next layer of authority to handle.

### Phase 3: The human notices

**Time:** ~20:18.

The user reads the coder's flag in HANDOFF and decides at the spec level: Sparky stays as the EA persona's internal name (Alister never hears the brand spoken because the EA opener is "Morning Alister - what's up?"). Amber is the new public-facing receptionist brand. The single sentence: *"the personal assistant must be called Sparky, we can change the receptionist persona to Amber."*

That's the human owning the spec doing what only the human can do.

### Phase 4: The amendment lands

**Time:** 20:18 to 20:25, coordinated steps.

1. **Halt the loop.** STATUS flipped to `NEEDS_HUMAN`. The next cron firing at 20:20 fires, reads the halt status, exits cleanly with a 221-byte log. No claude invocation during the amendment window.

2. **Edit the spec.** `docs/plans/2026-05-10-receptionist-persona-build-plan.md`: receptionist Demo Story 1 opener, the Trigger paragraph quote, and the lead-digest subject template all change `Sparky` → `Amber`. The EA-side references to Sparky (lines 97, 129, 136, 367, 460, 575, 580 in the original numbering) stay - those refer to the EA persona, the SparkCore library, the ~/sparky package, or historical Vapi firstMessage values being torn out, and they all remain correct.

3. **Edit WORKPLAN.md Task 12.** The opener quote becomes `Hello, you've reached Amber, Alister's assistant at HumanSpark...`. Task 12 stays ticked - the WORK was done, only the brand naming was amended.

4. **Edit `config/personas/receptionist.toml`.** "You are Sparky" → "You are Amber"; the opener line same change. The internal persona name (`name = "receptionist"`) is unchanged - only the brand surfaced in the system prompt changes.

5. **Run pytest.** ONE TEST FAILS: `tests/test_receptionist_persona_toml.py::test_receptionist_opener_dictated_text_present` hardcodes the Sparky version of the opener as the expected substring.

6. **Commit the rename anyway** (`2af0c20`) - **this was a discipline violation by the human-in-the-loop.** I committed before re-reading the test failure as a stop-the-line signal. The right move would have been: fix the test first, then commit as a single coherent change.

7. **Fix the test.** `tests/test_receptionist_persona_toml.py:95` hardcoded opener string updated to the Amber version.

8. **Re-test.** 336/336 pass.

9. **Commit the test follow-up** (`71efee4`), with a commit body that explicitly names the discipline violation in step 6: *"this is the green-to-green follow-up to 2af0c20 - the rename commit itself shouldn't have shipped without this test update, but it did because the test surface for the amendment wasn't checked in lockstep. Lesson logged for next time: human-authored amendments to shipped artefacts must run pytest before committing, same as agent commits."*

10. **Write the "Human amendment" section** to HANDOFF.md, near the top under "Last updated," explaining the rationale, listing the affected files, naming both commits, and reassuring future ticks that Task 12 stays ticked and Task 13 is unchanged.

11. **Append a dated decision entry to context.md.** Timestamped 20:25 IST. References the WORKPLAN-immutability tradeoff explicitly so future regrounding ticks see the lineage from Lesson 2 of this writeup to a real-world worked example.

12. **Flip STATUS back to READY.** The loop resumes on the next cron firing.

### Phase 5: The loop resumes cleanly

**Time:** 20:25:01 cron firing.

The orchestrator reads STATUS: READY. D18 startup-sweep marker is already set (sweep ran at 18:55 originally), skip. D20 cites check counter increments, not at the every-10 boundary, skip. D17 NEXT_TICK_AFTER absent. Dispatch coder mode for Task 13.

The Task 13 coder reads HANDOFF, sees the "Human amendment" section near the top, understands:
- Task 12's output was amended at the spec level.
- Task 12 stays ticked because the WORK was completed; only the brand naming changed.
- Task 13 is unchanged - the persona-selection branch in main.py routes Alister-numbers→sparky (the EA persona TOML, unchanged), others→receptionist (the receptionist persona TOML, brand-renamed but file name and internal persona name unchanged).

The coder proceeds with Task 13 normally. The cycle continues.

### What's preserved in the audit trail

- **Two git commits** (`2af0c20` rename + `71efee4` test follow-up) with descriptive messages explaining the why and the discipline lesson.
- **HANDOFF "Human amendment" section** that future regrounding ticks (D19) and the next human reviewer will read.
- **context.md decision entry** dated 20:25 IST, citing both commits and cross-referencing Lesson 2 of this writeup.
- **The original Task 12 commit** (`bb4af58`) preserved - that's the agent's faithful execution of WORKPLAN-as-written, before the amendment. It's important the rename is a separate commit from the agent's commit so the audit trail distinguishes agent-shipped-as-spec from human-amended-after.
- **The 20:20 skipped.log entry** - cron's lock-skip during the amendment window, proving the lock kept the loop quiet while the human was mid-amendment.

### What isn't in the audit trail (and shouldn't be)

- Any unauthorised WORKPLAN edit by an agent.
- Any silent rename in the persona file that hid the brand collision.
- Any test deletion or skip during the amendment.

### The discipline that made it work end to end

- **The agent flagged.** The coder noticed the brand collision, surfaced it explicitly in HANDOFF, did not silently fix and did not refuse to ship.
- **The supervisor preserved the flag.** Did not pretend the issue didn't exist, did not over-reach by inserting a fix task, did not approve with the flag erased.
- **The human intervened at the right level.** Edited the spec, not patched the code. The spec is the source of truth; everything else (WORKPLAN line, persona TOML, opener-pinning test) derives from it.
- **The audit trail is dense.** Three artifacts (commits, HANDOFF section, context.md entry) all point at the same event from different angles. A regrounding tick or morning review will see the lineage immediately.
- **The discipline caught its own violation.** I shipped the rename commit before testing - the system caught it (the test failed loudly), the follow-up commit named the lesson explicitly (`71efee4` body), and the design principles list got a new entry (principle 25).

A second instance of the same meta-pattern surfaced on 2026-05-11 morning while applying the INSTALL GATE fix from Appendix E. I edited voxmachina/WORKPLAN.md to amend Task 34's wording + insert a new Task 34a row, did *not* commit, flipped STATUS to READY. The next coder absorbed the uncommitted edits into its Task 37 closure commit because `git add WORKPLAN.md` stages the entire current file state, not just the coder's own hunks. The supervisor REJECTed on WORKPLAN-immutability scope; the coder retry preserved the [x] flips and reverted the wording, with the commit body inviting human ratification via a separate dated commit; the amendment was re-applied at `d5cb93e`. The system caught the discipline failure exactly as designed - same shape as the Sparky→Amber green-to-green violation, different failure mode. The corollary (principle 29) closes the contamination window that "respect green-to-green" alone does not address: **commit must exist before the next STATUS flip, not just at some point**. The two principles (25 and 29) together cover the human-amendment discipline: 25 says "don't break green when amending"; 29 says "don't leave amendments unstaged when STATUS resumes."

### The meta-point

Every layer of the system - agent, supervisor, human, audit trail - did its job, including catching the human's discipline violation as it happened. That's what "the system runs while the human sleeps" requires: discipline at every layer that doesn't fail in graceful ways the moment the human is woken up. The amendment cycle in 25 minutes is faster than most pull-request review cycles, and the audit trail is more complete than most PR descriptions. The cost is that you have to write down the lesson at every step, which I've done in this appendix and in the git commit bodies.

---

## Appendix E: The INSTALL GATE pattern - when verification surfaces don't match operator surfaces

Appendix D worked an example where the WORKPLAN was right and the agent surfaced a content-level collision the human had to resolve at the spec. Appendix E works a different shape: an example where the WORKPLAN was *wrong* in a specific, generalisable way - it named a verification surface the loop's cron-fired session could not structurally reach. The supervisor caught it, escalated cleanly, and the structural fix was to invent a new task class and codify it for every future occurrence. This is the cleanest example I have of the loop teaching the design via its own escalation.

### Phase 1: The literal Done-when collides with the loop's environment

Voxmachina's WORKPLAN Stage 6 includes Task 34: *"Install `~/.config/systemd/user/voxmachina-refresh-weather.{service,timer}` firing every 30 min, `Persistent=true`. Done when: `systemctl --user is-enabled voxmachina-refresh-weather.timer` returns `enabled`."*

The coder shipped a clean commit (`510edcb`): two unit files rendered from the Task-4 template skeleton, plus `tests/test_stage6_timer_unit.py` (10 passing + 1 skipif) pinning `OnCalendar=*:0/30`, `Persistent=true`, and the `[Install]` section shape. The skipif test was the live-install equivalence check; it skipped because `~/.config/systemd/user/voxmachina-refresh-weather.timer` did not exist yet.

When the supervisor tried to verify the literal Done-when, this happened:

```
$ systemctl --user is-enabled voxmachina-refresh-weather.timer
Failed to connect to bus: No medium found
(exit 1)
```

Cron sets a minimal environment. There is no `XDG_RUNTIME_DIR`, no user D-Bus session bus, and no `loginctl enable-linger` configured for the user user. The command in the WORKPLAN's Done-when cannot return `enabled` from inside the loop, regardless of how many permissions the supervisor has - the supervisor's environment is structurally missing the bus the command would talk to.

### Phase 2: The supervisor escalates cleanly (the anti-confabulation rule paying off)

The supervisor wrote:

> **Verdict: ESCALATE-NEEDS-HUMAN (not REJECT).**
>
> The literal Done-when cannot be evaluated from the loop session. Confirmed live this tick: `Failed to connect to bus: No medium found`. The harness allow-list DOES permit the command. The runtime D-Bus session is what's missing. This is environment-structural, not coder-fixable - REJECT would not hand the coder a different path forward.

It then cited two options for the human:

(A) Perform the live install on devhost (open a real terminal, `loginctl enable-linger` if needed, install, `is-enabled`).
(B) Sanction substituted pytest evidence as policy (tick Task 34 yourself with a deviation note, set a precedent for Stage 11's timer install tasks).

The supervisor refused to tick Task 34 on the coder's pytest evidence, citing a precise reason: *"The coder cites the Stage-1 precedent (`tests/test_stage1_matrix_verifier.py`) as authority for folding a CLI-verifier into pytest. The precedent does NOT carry to Task 34: that pytest queries the real live state (content_cache.db populated by Task 9's real crawl). Task 34's pytest queries repo artefacts at `systemd/voxmachina-refresh-weather.{service,timer}`, NOT the live install state at `~/.config/systemd/user/`. Different surfaces."*

That's the anti-confabulation rule paying off. The supervisor did not invent an orchestrator mechanism. It did not substitute its judgement for the literal Done-when. It cited the failing command verbatim, named the environmental cause, distinguished the precedent from the current case, and offered two paths with quoted commands. The escalation prose was a clean handoff.

### Phase 3: Recognising the class

Looking at the two options the supervisor offered, neither was a structural answer:

- Option (A) front-loads the install but leaves the next coder-task with the same WORKPLAN shape and the same wall. Stage 11 has four more `systemctl --user` Done-whens; each will escalate identically.
- Option (B) sanctions substituted evidence, which is exactly the loud-failure-reframed-as-expected anti-pattern from Lesson 4. Once "supervisor can tick coder-task Done-whens that don't pass" is policy, the audit trail loses meaning.

The actual class of bug isn't "the supervisor needs more permissions" or "the WORKPLAN needs a tolerance clause." It's **the verification surface named in the Done-when does not match the surface its nominal verifier can reach**. The coder verifies via pytest, file shape, ruff. The supervisor verifies via commit scope, cited evidence, test results. The human verifies via live systemd, real network with creds, hardware. Task 34's Done-when named a human-verifiable surface and asked a non-human verifier to evaluate it. That's the bug.

### Phase 4: The fix - INSTALL GATE as a new task class

Task 34 splits into two tasks:

```markdown
- [x] Task 34: Author voxmachina-refresh-weather.{service,timer} unit
  files firing every 30 min, `Persistent=true`. Done when:
  `pytest tests/test_stage6_timer_unit.py` passes (10 tests pinning
  OnCalendar=`*:0/30`, Persistent=true, [Install]
  WantedBy=timers.target shape).
  Check: pytest tests/test_stage6_timer_unit.py

- [x] Task 34a: INSTALL GATE - voxmachina-refresh-weather.timer.
  Human installs via `systemctl --user daemon-reload && systemctl
  --user enable --now voxmachina-refresh-weather.timer` and confirms
  `systemctl --user is-enabled voxmachina-refresh-weather.timer`
  returns `enabled` plus `systemctl --user list-timers | grep
  voxmachina-refresh-weather` shows a next-fire timestamp. Human
  review required.
```

INSTALL GATE is structurally identical to STAGE GATE (human-only tick, supervisor refuses to tick, the orchestrator's existing escalation rule fires when the next task is gate-class). It's semantically distinct: STAGE GATE is "is this work good?" (subjective review); INSTALL GATE is "did the deployment land?" (mechanical, but requires the human's environment). The split matters because it lets the supervisor confidently approve the coder task on the contract test alone, then escalate cleanly with the install command quoted for the human to run.

Three classes of Done-when, three operators:

| Class             | Operator              | Verification surface examples                            |
|-------------------|-----------------------|----------------------------------------------------------|
| Loop-verifiable   | Coder + supervisor    | pytest, file shape, parse, ruff, commit scope            |
| STAGE GATE        | Human (subjective)    | "does this prose say what we mean?", real-call quality   |
| INSTALL GATE      | Human (mechanical)    | systemctl, journalctl, real-network auth, hardware       |

### Phase 5: Codifying the rule

The same evening, the SimpleLoop template grew a new bullet under "Stage gates" in `templates/WORKPLAN.md`:

> **INSTALL GATES** for live-state verification the loop's cron-fired session cannot perform. Same structural shape as STAGE GATE (human ticks, supervisor never does), different purpose. Use whenever a Done-when's literal command requires a live user D-Bus session (`systemctl --user`, `journalctl --user`), real-network auth with production credentials, hardware (audio devices, USB peripherals), or any environment the cron tick doesn't have. Format: `- [ ] Task Na: INSTALL GATE - <command-to-run>. Human review required.` Pair every coder task that produces a live-state artefact with an INSTALL GATE that owns the deployment verification. The coder task verifies the artefact's *contract* (file shape, parse, invariants via pytest); the INSTALL GATE verifies its *deployment* (the live systemctl / network / hardware response).

Future SimpleLoop projects will get this rule by default. The voxmachina WORKPLAN had Task 34 retroactively split + ticked + closed; the cron-fired loop resumed at Task 35 (`weather.py`) and the coder shipped that task ~6 minutes after the structural fix was in place. The structural-fix to first-completed-coder-tick latency was about 16 minutes, of which most was diagnostic recognition work, not implementation.

### What this teaches that Appendix D does not

Appendix D's lesson: agents flag, the supervisor preserves the flag, the human amends the spec, the loop resumes. The spec was always going to need a particular content edit; the system's job was to surface that need quickly.

Appendix E's lesson: sometimes the WORKPLAN is wrong in a generalisable way that the project's author could not have anticipated until the loop ran against it. The voxmachina spec is well-written and Task 34's wording (`systemctl --user is-enabled ...`) is the natural way to phrase the verification - it's literally how a human would check it. The mismatch only surfaces when you watch the supervisor try to run that verification under cron's environment. The dogfood is the only way to find this class of bug; pre-mortem cannot.

The discipline that made the resolution clean wasn't any single feature. It was:

- **The supervisor's anti-confabulation rule** stopped it from substituting pytest evidence and ticking the task under loose semantics.
- **The supervisor's escalation prose was structured** (two named paths, quoted commands, cited code lines) so the human's decision space was clear in 60 seconds.
- **The "advance to next open task" supervisor rule** would have hit the INSTALL GATE post-split and escalated again cleanly - except in this case the human ticked the INSTALL GATE manually as part of the install, so the loop continued past it on the next tick.
- **The new class lives in the template**, not in voxmachina's prompts/. Future projects get it free; existing projects get it via `simpleloop-setup.sh --migrate` or a manual `cp`.

### The meta-point

The loop's job isn't to make the WORKPLAN never-wrong. It's to make wrong WORKPLANs *visible*, *blameless to the agent*, and *cheap to fix structurally*. Task 34 produced a clean coder commit, a clean supervisor escalation, a human-side recognition of the class, a one-bullet addition to the template, a retroactive split of the offending task, a live install in two terminal commands, and a tick that resumed the loop within minutes. The cost of being wrong about Task 34's verification surface was ~16 minutes of human attention; the benefit was a new pattern that resolves every future task of this class without re-deriving it.

Compare to the cost of doing the wrong thing here: granting the supervisor permission to run `systemctl --user` (which wouldn't have worked anyway, since the issue isn't permission - it's D-Bus availability), or sanctioning pytest substitution as policy (which would have weakened the audit trail every future supervisor tick relies on). The structural fix was cheaper than either workaround, and only visible because the supervisor refused to confabulate a path forward when one didn't exist.

The pagination bug from Stage 1 sits open until tomorrow's review because the human wasn't there at the time the agent flagged it. The Sparky→Amber rename was resolved in 25 minutes because the human was there. Both are correct outcomes for a system where WORKPLAN is immutable to agents but mutable to the human who owns it. The choice between deferred and resolved isn't made by the system; it's made by whether the human is awake.

---

## Appendix F: The pulled-forward integration smoke - voxmachina Stage 6, 2026-05-11

Appendix D's pattern is *human amends spec when agent flags*. Appendix E's pattern is *verification layer must match operator surface*. Appendix F's pattern is more upstream than either: **don't let the late integration stage be the first time anything runs end-to-end**. The lesson cost 10 minutes to learn and would have cost an unknown but multiplicatively-larger amount to find at Stage 10. It is the cheapest principle in this writeup, and it is also the one I almost did not do.

### The setup

Voxmachina at Stage 6 close: 38 tasks shipped across 7 stages. Receptionist persona TOML present (Stage 2). Caller-ID dispatch routing wired in main.py (Stage 2). Receptionist context builder branched (Stage 3). Book-call tool, lead store, email-sender, send-followup-email, send-email (Stage 4). Cache-reader tools for AI resources, HumanSpark overview, news, blog summarisation (Stage 5). Weather refresh, weather tool, web lookup (Stage 6). All 687 pytest tests green, all closure verifiers passing, all commits scoped to their tasks.

Synth scenarios - the ones that drive the LLM through realistic conversations and assert it calls the right tools - were scheduled for Stage 10 (Tasks 49-57). The WORKPLAN reasoned: build all the substrate, then test it end-to-end in one batch when everything is final. That's a defensible sequencing decision in the abstract; it minimises rewrite cost as each stage lands.

### The intervention

I asked the supervisor (in this session, on the human side) whether anything had been tested via synth conversation. Answer: no. Stage 0-6 had shipped without any LLM-driven test driving the assembled stack. I authored a single sanity-smoke scenario:

```toml
name = "stage6_smoke_receptionist"
description = "Receptionist routes between get_humanspark_overview, find_ai_resources, and web_lookup."
persona = "receptionist"
caller = "+353871234567"
dispatch = "dry"

[[turn]]
user = "Hi - could you tell me a bit about what HumanSpark does?"
[turn.expect]
tools_called = ["get_humanspark_overview"]
```

Three more turns in the same shape, one wind-down. Total authoring time: ~5 minutes. Total run time: 90 seconds.

### The result

Every turn returned the same response: `bot> You've reached the wrong number - goodbye`. `tools_called=[]` on every routing turn. The "wrong number" string was sparky's `IdentityRejected` path for non-whitelisted callers - the receptionist persona was never being dispatched.

The `persona = "receptionist"` field in the TOML was authoritative as intent but was silently ignored by `synth_call.py`'s wire-up. The harness was driving every scenario through sparky regardless of the field, because `main.py`'s production wiring of `ContextBuilder(persona=...)` had been deliberately deferred at Task 15 with a coder note in context.md:

> **2026-05-10 coder (Task 15):** main.py production wiring intentionally NOT updated to pass `persona=receptionist_persona` to the receptionist brain's ContextBuilder - that crosses Stage-3 scope into Task 17 / Stage-4 territory. ... Stage-10 synth scenarios (Tasks 49-57) will instantiate ContextBuilder directly with `persona=receptionist_persona`, exercising the branch end-to-end.

In other words: the wiring was known-incomplete, the gap was documented, and Stage 10 was the planned place where it would finally be exercised. The pulled-forward smoke just moved the discovery date forward by approximately eight stages.

### What this teaches that Appendices D and E do not

**Appendix D's pattern** (agent flags, supervisor preserves, human amends) presumes the agent finds the issue while doing its task. The integration wiring gap is structurally invisible to the agent doing Task 15, Task 17, Task 33, or Task 38 - none of those tasks would have surfaced it, because each was contract-verified against its own scope. The gap only exists *across* tasks, in the seam between them.

**Appendix E's pattern** (verification layer must match operator surface) presumes the verifier *tries* to run the verification and notices it can't. For the synth dispatch gap, nothing was trying to verify end-to-end dispatch until Stage 10. The wrong layer (pytest) was happily passing the wrong question (does the component behave correctly when called?) until a different layer asked the right question (does the LLM call the components correctly?).

**The pulled-forward smoke** addresses both blind spots. It forces an end-to-end run at the earliest stage where one is feasible, against the assembled wiring. It surfaces gaps in seams that no individual task touches. It is cheap because the smoke is a sanity check (one scenario, weak assertions), and it is high-leverage because the cost of finding the gap late is multiplied by every stage built on the unverified seam.

### What the smoke did with its 90 seconds

- Confirmed the receptionist's allowed_tools list works (the persona config loads).
- Confirmed the dispatch harness runs (`synth_call.py` exits 0 in dry-run mode).
- Surfaced that the dispatch routes through sparky regardless of the `persona =` field, because the wiring at Task 15 / Task 17 was deferred.
- Documented the gap in a deliberately-failing regression substrate (`tests/scenarios/stage6_smoke_receptionist.toml`) that will flip from FAIL to PASS when the wiring lands, with no further authoring required.

The smoke is the cheapest piece of CI you can run: it's a four-turn TOML file plus a `./venv/bin/python tools/synth_call.py` invocation. It costs ~10 minutes to author at the right moment in a WORKPLAN's lifecycle and runs in under two minutes. The benefit is that the late integration stage stops being the first place anything is tested end-to-end - which means it can be polish work rather than refactor work.

### The codification

Same evening, the rule went into `~/.claude/rules/integration-smoke.md` (always-loaded across all projects) and a one-bullet pointer was added to `simpleloop/templates/WORKPLAN.md` Conventions section. Any future SimpleLoop project initialised via `simpleloop-setup.sh` will see the discipline at WORKPLAN-authoring time. The rule self-gates: it only applies when the WORKPLAN concentrates end-to-end testing in one batch stage (typical signal: a stage labelled "scenarios" / "demo flows" / "synth tests"), so it doesn't add cognitive load to projects that already test continuously.

### The meta-point

I almost did not write this smoke. The defensible argument was "the WORKPLAN says Stage 10 owns synth scenarios; trust the plan." That argument was correct in form and wrong in consequence. The plan would have eventually surfaced the gap; it would just have surfaced it after eight more stages were built on top of the same unverified substrate, with no way to know which of those stages also relied on the buried wiring assumption.

The general pattern: when a discipline is cheap and its absence makes future failures expensive, the discipline should be the default. Pre-mortem says "what could go wrong here?"; pulled-forward smoke says "what is *already* wrong here that I haven't checked?". Both are valuable; the smoke is more concrete because it produces a binary pass/fail signal against the real system, not a hypothesised failure mode against an imagined one. The smoke is the natural complement to pre-mortem in any multi-stage build.

I asked the supervisor (the human one this time): should we codify this as a rule? The supervisor said yes. The rule is now durable across all future projects this machine works on. The cost of writing the rule was ~15 minutes; the cost of remembering to do this on every future project is now zero, because the rule is always-loaded. That's how disciplines compound: each one written down is one fewer that has to be re-discovered.

---

## Appendix G: Token economics, cache mechanics, and the parser-revision incident - 2026-05-11

This appendix walks through one afternoon's session in detail. The session shipped SimpleLoop v1.7's three token-awareness mechanisms (per-mode model selection, context.md truncation, daily token budget cap), discovered the first version of the parser was wrong in three distinct ways, corrected it in flight, and produced a generalisable understanding of Anthropic prompt-caching economics that the rest of the SimpleLoop design now leans on. The incidents in this section are why principles 30-34 exist and why Lesson 11 names token-accounting as a first-class concern.

### Phase 0: the inciting event

The user's Claude Max 20 weekly dashboard was at 89% by 10:15 IST after one day of voxmachina dogfood running at 5-minute cron cadence. Nobody had been watching token spend; the loop had simply run. With ~11% of weekly quota left and 5 days of week remaining, "just keep running" was not a viable path. The session began with a paused crontab and three open design questions:

1. Should the loop self-throttle on token consumption?
2. If so, what metric should it enforce against?
3. How should it surface usage to the operator?

### Phase 1: shipping v1.7 against assumptions

The first cut shipped in commits `69c2ff3` (per-mode model selection), `6d408d5` (context.md truncation), and `8a75a3c` (token awareness + daily budget). The parser captured `input_tokens` and `output_tokens` via:

```bash
INPUT_TOKENS=$( { grep -oE '"input_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" \
    | grep -oE '[0-9]+' | awk '{s+=$1} END {print s+0}'; } || true )
```

The grep sums *all* occurrences of `"input_tokens"` in the JSON. The budget metric was their sum, `total_tokens = input + output`. Default `SIMPLELOOP_DAILY_TOKEN_BUDGET=1000000`. The bats suite covered the parsing path against a JSON-emitting stub that emitted one usage block per tick, and all 7 tests passed. The mechanism shipped.

### Phase 2: real claude output exposed three bugs at once

The first restart fired three ticks. Inspecting the JSONL records, I noticed `input_tokens=17, output_tokens=4635` for a coder tick - which seemed implausibly low for the ~$0.55 cost field the same JSON reported. Pulling up the raw JSON output revealed:

```json
"usage": {
  "input_tokens": 17,
  "cache_creation_input_tokens": 63422,
  "cache_read_input_tokens": 810778,
  "output_tokens": 4415,
  "iterations": [
    {"input_tokens": 1, "output_tokens": 220, "cache_read_input_tokens": 62913, ...}
  ]
}
```

Three issues, in order of severity:

**Bug 1: Double-counting via `iterations[]`.** Claude's JSON has a top-level `usage` block AND a nested `iterations` array, each with their own field names. The naive `grep | awk` summed both - so the JSONL's `output_tokens=4635` was actually `4415 (top-level) + 220 (iterations[0])`. For multi-iteration ticks this could compound substantially.

**Bug 2: Missing `cache_creation_input_tokens` entirely.** The parser had no regex for this field, so it never captured cache-write tokens. Real coder ticks were leaking ~63k of cache_creation per tick into nowhere. Cache writes count toward Max plan rate limits (at 1.25x base for the 5-minute default TTL, 2x for 1-hour explicit TTL) - so this was real quota silently going unrecorded.

**Bug 3: Misinterpreting `cache_read_input_tokens`.** When I first saw the 810k cache_read field, I assumed it counted 1:1 toward quota and raised an alarm calling it a "189x undercount" and recommending the loop be killed mid-tick. The user pushed back with the dashboard data: weekly had moved 89%→90% across the same ticks I was projecting as catastrophic. That single observation reframed the entire diagnosis. Either (a) the dashboard updates with delay/coarseness, (b) cache reads cost much less than I assumed, or (c) my parser was somehow over-counting cache reads too. Web research clarified (b): **Anthropic docs confirm cache reads cost 10% in USD and bypass ITPM entirely on Sonnet/Opus.** Logging them is useful; summing them into a quota budget is wrong.

The third bug was the framing failure. I had reached for emergency language ("stop the bleed") after the careful analysis had reached the opposite conclusion. The user named it directly: *"have we not just agreed that this is not as bad as you thought it was, and that calling it bleed is making it sound significantly worse than the case actually is?"* That correction surfaces an important behavioral pattern: linguistic residue from an early miscalibration can leak past careful prose into action recommendations. **The action language I use should match the actual signal, not the original miscalibration.** Principle 34 ("the dashboard is ground truth; the parser is a proxy") emerged from this.

### Phase 3: the corrected parser

Three changes to the parsing block:

```bash
# `head -1` on each field defeats the double-count - the top-level
# `usage` block appears in the JSON before any `iterations[]` entries.
INPUT_TOKENS=$( { grep -oE '"input_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" 2>/dev/null \
    | head -1 | grep -oE '[0-9]+'; } || true )
CACHE_CREATION_TOKENS=$( { grep -oE '"cache_creation_input_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" 2>/dev/null \
    | head -1 | grep -oE '[0-9]+'; } || true )
CACHE_READ_TOKENS=$( { grep -oE '"cache_read_input_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" 2>/dev/null \
    | head -1 | grep -oE '[0-9]+'; } || true )
OUTPUT_TOKENS=$( { grep -oE '"output_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" 2>/dev/null \
    | head -1 | grep -oE '[0-9]+'; } || true )
COST_USD=$( { grep -oE '"total_cost_usd":[[:space:]]*[0-9.]+' "$CLAUDE_OUT" 2>/dev/null \
    | head -1 | grep -oE '[0-9.]+'; } || true )

QUOTA_TOKENS=$((INPUT_TOKENS + CACHE_CREATION_TOKENS + OUTPUT_TOKENS))
CACHE_HIT_RATIO=$(awk -v cr="$CACHE_READ_TOKENS" -v inp="$INPUT_TOKENS" \
    -v cc="$CACHE_CREATION_TOKENS" \
    'BEGIN { d = inp + cc + cr; if (d > 0) printf "%.4f", cr/d; else print "0" }')
```

The metric for enforcement: `quota_tokens = input + cache_creation + output`. Cache reads are excluded. The cache_hit_ratio formula puts `input_tokens` in the denominator - a sharpening contributed by a second LLM consulted via AI Studio that the user shared into the session. The naive formula `cache_read / (cache_read + cache_creation)` looks fine when input_tokens are tiny (true for most ticks) but misleads when input is large (e.g., a pasted error log goes straight to input_tokens and skips cache entirely). The corrected denominator includes all input tokens, so the ratio correctly drops when uncached fresh input grows. For the typical coder tick at 17 input + 63k cache_creation + 810k cache_read, both formulas agree to 4 decimals at 0.9274. For an input=100k tick, the naive formula stays at 0.9274 while the corrected drops to 0.8323 - the kind of divergence that looks fine in testing and silently misleads in production.

Default budget changed from 1,000,000 to **500,000 quota_tokens** - a safety-net cap allowing ~7 typical coder ticks (observed ~68k quota_tokens/tick on 2026-05-11) before the loop self-halts. The user's dashboard remains ground truth; the cap is a backstop for unattended runs.

### Phase 4: retroactive recompute

The four tick logs already accumulated today had been recorded with the broken schema. A one-off bash script (preserved as `/tmp/recompute-usage.sh` for the session, ephemeral after) parsed each tick log with the corrected logic and rewrote `~/.simpleloop/usage/2026-05-11.jsonl`. The pre-recompute file was backed up to `.pre-recompute-<epoch>` for audit. After recompute the day's totals were:

```
mode            family   ticks   quota_tokens   cache_read   avg_ratio   cost_usd
supervisor      opus       2          200742    3994074      0.9581      $3.77
coding-agent    sonnet     2          219119    5748581      0.9518      $2.95
TOTAL                      4          419861    9742655      0.9551      $6.72
```

The dashboard movement was 89%→90%, i.e. ~1% weekly per ~$7 API equivalent. That gave a rough conversion factor: 1% Max 20 weekly ≈ $7 API equivalent ≈ ~100k quota_tokens at typical coder/supervisor mix. Useful as a sanity check; not used for enforcement.

### Phase 5: the cache TTL discovery

While inspecting the JSON output, I noticed a structure I hadn't seen before:

```json
"cache_creation": {
  "ephemeral_1h_input_tokens": 63422,
  "ephemeral_5m_input_tokens": 0
}
```

All cache writes were 1-hour TTL, not 5-minute. The April 2026 "TTL nerf" article (xda-developers) had warned that Anthropic dropped the default cache TTL from 1h to 5min, which would matter for SimpleLoop's 5-minute cron cadence - if the cache expires between ticks, every tick pays full cache_creation cost. But the empirical data showed Claude Code is explicitly setting `cache_control: {"type":"ephemeral","ttl":"1h"}` on its system prompts and tool definitions. The cache survives across many cron firings; cache TTL is not our cadence bottleneck. **The right way to verify TTL behavior is to look at `ephemeral_1h_input_tokens` and `ephemeral_5m_input_tokens` in any tick's JSON output** - that's authoritative for what your invocations are actually using.

### Phase 6: mode-switch cache fragmentation

The user asked whether tightening the cron cadence to */3 or */4 would help cache survival. The answer required separating two structurally-different mode-switch costs:

1. **System prompt difference (~3000 tokens).** Coder and supervisor have different `--append-system-prompt` content. When STATUS flips, the appended portion of the cache prefix invalidates.
2. **Different model entirely (~50-100k tokens).** Coder runs on Sonnet, supervisor runs on Opus. Anthropic's prompt cache is keyed per-model. Sonnet and Opus literally cannot share cache lines.

Unifying system prompts only addresses (1). The bulk of mode-switch cache cost is (2), which cannot be fixed without going back to a single model for both modes - which would erase Phase 1's per-mode cost savings. The math for a 3-tick cycle (coder → supervisor → coder) showed the unified-prompt design slightly *worse* in absolute terms because the larger initial cache_creation outweighs the avoided mode-switch miss. **The cache fragmentation between Sonnet and Opus is architecturally locked by Phase 1's per-mode model choice. The benefit dominates the cost; live with the fragmentation.**

This is principle-32 territory: cache reads are billing-distinct and the parser should treat them as such, but it's also a reminder that the cache architecture itself has structural costs that no parser tweak can dissolve.

### Phase 7: why */5 cron cadence is correct

The cron cadence question came up explicitly:

> *"shouldn't the cache ttl encourage us to change our tick rate to every 3-4 minutes?"*

The answer: cadence isn't the throughput bottleneck. **Tick duration is.** Today's data:

- 25 ticks across ~5 hours = ~5 ticks/hour (effective)
- Coder tick average: ~7 minutes (range 3-30; the 14:30 outlier of 30 minutes pulls the mean)
- Supervisor tick average: ~3 minutes

A 7-minute coder tick spans multiple */5 cron boundaries. The orchestrator's flock at the top of the script means any cron firing during a running tick is skipped (no claude invoked, single-line skip log). So */3 vs */5 produces more flock-skip events without producing more actual ticks; effective throughput is `60min / avg_tick_duration` regardless of cadence (as long as cadence ≤ duration).

The only place tighter cadence would help: brief idle windows between when a tick ends and the next cron boundary fires. If a tick ends at 14:30:30, */5 waits until 14:35 (4.5 min idle); */3 waits until 14:33 (2.5 min idle). Over a long session this reclaims ~10-20 minutes/hour of idle - real but marginal. With the cache living in a 1-hour TTL, there's no cache-survival upside; the tighter cadence is purely a throughput optimisation against idle slack.

**Verdict: keep */5. The high-ROI improvements are elsewhere** - fixing permission gaps (the 14:30 tick wasted 7 turns on rejected `./venv/bin/ruff check` invocations because the project's `.claude/settings.json` didn't allow it), keeping tasks bounded in scope at WORKPLAN-authoring time (the 14:30 monster was 117 turns / 30 minutes / $5.69 in one tick because the task description bundled multiple components), and resolving prefix-stability dips by checking the `cache_hit_ratio` field in the JSONL.

### Phase 8: the budget-raise operational cycle

The 500k default cap was deliberately tight. Today's session had already consumed 419k by morning; the cap fired on the first tick after restart (cumulative crossed 500k at the 12:15 supervisor tick). The halt produced a NEEDS_HUMAN STATUS, a markdown summary table in HANDOFF including the cache_read explanation (so the operator wouldn't be confused by the disparity between cache_read totals and quota_tokens), and exit 0 without invoking claude.

The recovery cycle that emerged:

```bash
# Edit the cap (writes to project-scoped run.sh, NOT the orchestrator default)
sed -i 's/SIMPLELOOP_DAILY_TOKEN_BUDGET=.*/SIMPLELOOP_DAILY_TOKEN_BUDGET=750000/' \
    ~/voxmachina/.simpleloop/run.sh

# Clear the halt
sed -i 's/^STATUS: NEEDS_HUMAN$/STATUS: READY/' ~/voxmachina/HANDOFF.md

# Cron is already active; the next */5 firing picks up the new env automatically.
```

The cycle ran three times across the session: 500k → 750k → 1.5M → 3M. Each iteration was a forcing-function checkpoint: check the dashboard, decide whether headroom remains, raise the cap, reset STATUS. Three pause-and-check decisions across 5 hours. The alternative (no cap, or a very generous cap) would have let the loop run uninterrupted toward the *real* dashboard ceiling, which is the failure mode the entire mechanism exists to prevent. **A tight safety net that fires often is more valuable than a generous net that fires once when it's too late.**

A subtlety worth noting: the *third* raise (1.5M → 3M) was *proactive* - I edited the cap before the existing cap had fired, while a coder tick was mid-flight. That meant no STATUS reset was needed (the loop hadn't halted) and no NEEDS_HUMAN summary was appended to HANDOFF. Operationally smoother; one fewer audit-trail entry; but it skipped the forcing-function checkpoint that reactive raises produce. The trade-off is named in the appendix's closing summary: **proactive raises are cheaper for the operator and produce no halt summary; reactive raises force a dashboard check at each iteration.** Both are legitimate; the choice depends on whether you want operational smoothness or maximal checkpoint discipline.

### Phase 9: outlier ticks and what they tell us

The 14:30 coder tick stands out in the day's data: 117 turns, 30 minutes, 468,195 quota_tokens (5x the day's average), $5.69 (single-tick cost equal to a typical *hour* of looping). It completed Task 49 single-handed - registered 7 receptionist tools with stub implementations, fixed a `router_skip.py` bug where `read_tools=True` wasn't reaching the router LLM, fixed an `identity.py` policy bug where the receptionist's `"open"` policy was being default-denied, authored a 10-assertion demo scenario, and committed `1ceeafa`.

Two findings from the outlier:

**1. Permission-denial waste compounds.** The tick's JSON output showed 7 permission_denials for `./venv/bin/ruff check ...` attempts. Each denial cost tokens (claude has to read the error, decide to try a different form, and retry). The 7 denials add up to a meaningful fraction of the tick's input/output. **Concrete diagnostic: `grep -c 'tool_name":"Bash"' <tick_log>` against the permission_denials block tells you how many turns were wasted.** Fix: add a `Bash(./venv/bin/ruff:*)` rule to the project's `.claude/settings.json`.

**2. Task scope at WORKPLAN time directly determines tick size.** "Register 7 tools + author scenario + fix 2 bugs + run tests + commit" was a single WORKPLAN task (Task 49). A coder tick that has to do all of that internally will be 100+ turns and 30+ minutes. If the WORKPLAN had split this into Task 49a (register tools), 49b (fix router_skip), 49c (fix identity), 49d (author scenario), 49e (closure verifier), each tick would have been ~10-20 turns and 5-7 minutes. Same total work; same total cost; but better-bounded ticks with clearer commit history. Principle 15 ("green-to-green only") implies but doesn't explicitly state that task *granularity* matters; this outlier is the evidence that it does.

### Phase 10: what landed

By session end, SimpleLoop v1.7 had:

- Per-mode model selection: `SIMPLELOOP_MODEL_{CODER,SUPERVISOR,REGROUNDING}` env vars, defaults Sonnet/Opus/Opus, legacy `SIMPLELOOP_MODEL` retained as fallback.
- Context.md truncation: `SIMPLELOOP_CONTEXT_MAX_CHARS=40000` ceiling, bullet-boundary snap, 500-byte pointer-line headroom for idempotency.
- Token logging: 4 token fields + quota_tokens + cache_hit_ratio (corrected formula) + total_cost_usd + model_family per tick, appended to `~/.simpleloop/usage/YYYY-MM-DD.jsonl`.
- Daily quota cap: `SIMPLELOOP_DAILY_TOKEN_BUDGET=500000` enforced on quota_tokens, halts to NEEDS_HUMAN with summary.
- Per-mode breakdown tool: `bin/simpleloop-usage-summary.sh [YYYY-MM-DD]` aggregates by (mode, model_family) with ticks + quota + cache_read + avg_ratio + cost.
- Bats suite: 58 tests at session start → 88 tests at session end (+30 across the three mechanisms and the corrections).

The dashboard during the session moved from 89% → 92% across 25 ticks and ~$36 API equivalent. The loop closed 7 voxmachina tasks net (39 → 46 → 49 → progressing past Task 49 into Stage 10 work). The corrections to the parser landed within ~90 minutes of first deployment, and the corrected mechanism then ran cleanly for the rest of the day.

### The meta-point

The session's most generalisable lesson is one the user shouldn't have to have learned the hard way but did: **token economics is real engineering, not a footnote.** The first version of the mechanism was wrong on three counts simultaneously, and every one of them surfaced on the FIRST real tick after deployment. Stubs verify regex correctness; only real model output reveals schema. Pre-deployment smoke against actual claude is mandatory before relying on any parser for budget enforcement. Principle 33 ("token parsers must validate against real model output, not stubs") is now durable.

Equally durable: **the linguistic-residue failure mode is real.** I'd reached for catastrophic framing after the careful analysis had reached the opposite conclusion. Future sessions need the discipline that action language matches the actual signal, not the original miscalibration. The dashboard wins when it disagrees with the parser; investigate the parser, not the dashboard. The user's correction here - calling out the inconsistency directly - is exactly the kind of human-in-the-loop intervention that catches what the system cannot catch from inside.

The 5-hour session converted three open design questions into shipped mechanisms, a corrected parser, a new appendix in the principles list, and an operational pattern (raise + reset) that the operator now has muscle memory for. Most of the work was rework. None of the work was wasted.

## Appendix H: PersonalCFO greenfield economics - 2026-05-17/18

The cleanest economics dataset SimpleLoop has: a single loop, no concurrency, the permission-gap-tax tool dogfooded live, and a *refuted* hypothesis with falsifying evidence. The machine-readable form is `docs/loop-economics/dataset.jsonl` (schema: `docs/loop-economics/SCHEMA.md`); this appendix is the incident→lesson narrative, mirroring Appendix G.

### Phase 0: the run

A 13-task greenfield Phase-1 build (`~/personalcfo`), `*/15` then `*/3` cron, model defaults Sonnet/Opus. In-loop totals (live-log-derived; corroborates the independently-recorded figure): **$54.65, 4.12M quota_tokens, 37 billable ticks (19 coder / 18 supervisor), 15 NEEDS_HUMAN halt ticks.** Wall-clock 8h36m span; ~6h18m active after a ~2h bootstrapping gap.

### Phase 1: the per-task table (steady-state vs confounded)

Full rows in `dataset.jsonl`. The shape that matters:

| band | tasks | cost/task | note |
|---|---|---|---|
| **steady-state** | 6-10 (storage/rules/tools/cli) | **$2.90-$5.45** (avg ~$4.46) | the clean marginal prior |
| confounded | 1-5 | $9.54-$11.05 | bootstrap + v4-rebase + reject inflate 2-2.5x |
| inferred ~0 | 11-13 | n/a | supervisor-only; snapshot ended (recorded null, not guessed) |

Greenfield budgeting rule of thumb: **$5-8/task post-bootstrapping**, and treat tasks 1-5-equivalent as confounded until proven otherwise.

### Phase 2: the bootstrapping tax (a separate one-off line item)

Task 1 consumed **8 ticks / 779K / $9.65 / ~1.5h in-loop + ~2h out-of-loop human latency** because `Write` was not pre-approved in `.claude/settings.json` — the loop escalated, parked at NEEDS_HUMAN, waited for the human. This is a **one-off**, never amortised into marginal task cost (estimator Decision 2 → Principle 36). Mitigation: pre-approve Write/Edit/Bash in project settings *before* kicking the loop off (D14/D15).

### Phase 3: the confounder timeline

- **v4 mid-build rebase (~13-tick / ~6h tax):** a canonical design supersession landed at ~4/14; tasks 2-5 were redone under v4 (the human paused, rebased while one in-flight tick ran — cron-pause ≠ quiescent). The pivot shipped *better* code but inflated tasks 2-4 ~2.5x. Lesson: **detect-design-drift-late = compounding rework**; spend that scrutiny in pre-flight design, not mid-task cycles.
- **Task-5 supervisor reject+retry (~1 extra cycle):** the supervisor correctly rejected an out-of-scope mutation of a prior approved task; retry (`242160d`) approved. 1 reject in 13 task-verdicts; the breaker never fired.
- **Permission gauntlet:** Phase 2 above.

### Phase 4: the refuted cadence hypothesis (NEGATIVE KNOWLEDGE)

**Hypothesis:** a sub-5-minute cron cadence would keep the prompt cache warm *between ticks*, making each task-cycle cheaper via inter-tick cache reuse.

**Falsified.** Two observations: (1) the first personalcfo tick *ever* (14:49) hit a 0.947 cache_hit_ratio despite zero possibility of inter-tick inheritance; (2) a tick after a ~2h gap still hit ~0.95 — *higher* than some 15-min-gap ticks. `cache_read` is dominated by **intra-invocation** reuse (one claude call running 25+ agentic turns, all re-reading cached context within minutes). **Cron cadence is a wall-clock/latency lever ONLY; tightening it does not cut tokens.** This is recorded as negative knowledge in three places now (estimator Decision 3, `simpleloop-estimate.sh` banner, this appendix) so it is not re-proposed. (Confirmed independently by the v2 Stage-5 cache-TTL spike: `docs/plans/2026-05-18-cache-ttl-research-spike.md` — SimpleLoop's stateless-per-tick model means cross-tick cache never reuses regardless of TTL.)

### Phase 5: what this run also produced (v2 ground truth)

- **STAGE-GATE-bundling bug** (personalcfo Task 14: a gate referenced an acceptance script no task built) → the WORKPLAN-template 4th stage-gate sub-rule + memory `stage-gate-no-coder-deliverables` + the v2 gate-purity skill enforcement.
- **Loud-failure discipline validated incidentally:** no-config / no-booky / bad-arg all failed loud + hinted, never a silent wrong number — strong positive evidence for the deterministic-source-of-truth design.
- **Supervisor reliability baseline (1 reject in 13):** this exact decision series became the **v2 Overseer's ratified replay-corpus ground truth** (`tests/overseer_corpus/corpus_manifest.tsv`; finding `docs/plans/2026-05-18-overseer-corpus-finding.md` — the prose-verdict unparseability that vindicated the v2 structured-`VERDICT:` line was discovered here).
- **The economics friction this run exposed** — 5 reactive cap raises (500k→…→5.0M) + 1 cadence change for lack of an up-front estimate — is exactly what `bin/simpleloop-estimate.sh` + the v2 4-tier profiles now target.

### The meta-point

n=2, and **asymmetric**: personalcfo is per-task-verified; voxmachina (Appendix G era) is run-level only (pre-v1.7 logging absent). The estimator does not hide this — it states "n=2 weak ASYMMETRIC prior" and bands wide. The honest dataset that *says it is thin* is more useful than a confident one that isn't. Most of the personalcfo cost was confounder (bootstrap + rebase + reject); the durable signal is the ~$4.46 steady-state marginal task and the refuted cadence lever. Build, dogfood, document, distil (Principle 22) — the loop's economics are now a kickoff-time decision aid, not an anecdote.
