# Building Autonomous Coding Loops: Lessons from ccloop and SimpleLoop

**Version:** v3 (2026-05-10 evening)
**Author:** Alastair McDermott (HumanSpark)
**Subject:** Two years of building infrastructure to run Claude unattended overnight, and what the projects taught me

**v3 changes vs v2:** added Appendix D - a full worked example of the amendment cycle (the Sparky→Amber rename), tracing how the agent flagged a brand collision it couldn't fix, the supervisor preserved the flag without over-reaching, the human intervened at the spec level, and the loop resumed cleanly. Updated Lesson 2 to point to Appendix D for the resolved-case example. Added a 25th principle to the distillation (human amendments must respect the same green-to-green rule as agent commits - I violated it once today and had to ship a follow-up commit).

**v2 changes vs v1:** added three new sections at the end - an anti-patterns companion piece, a "day in the life of a tick" walkthrough, and a one-page design principles distillation. Also folded in additional live evidence from the Stage 1 close + Stage 2 work that happened while v1 was being written (Lessons 2 and 5 updated).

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

A related lesson worth naming: **the Anthropic prompt cache TTL is 5 minutes.** Sleeping past 300 seconds means the next wake-up reads your full conversation context uncached - slower and more expensive. So the natural breakpoints for any kind of cron-fired LLM tool are: under 5 minutes (cache stays warm) or over 30 minutes (one cache miss buys a long wait). 15 minutes is the worst-of-both: you pay the cache miss without amortising it.

---

## What's still open

I'd be lying if I said I had everything figured out. Three open questions I'm still working through:

**WORKPLAN immutability vs replanning.** The current discipline assumes the human's initial plan is good enough that the agent should never revise it. In practice, plans need adjusting - new information surfaces, dependencies shift, scope changes. SimpleLoop handles this by halting and waiting for human revision, which is fine for overnight runs. But "the plan was wrong, and we discovered it at 3am" is a real case. A future SimpleLoop might allow agent-proposed WORKPLAN amendments that the human approves in batch in the morning, similar to how blockers are handled. Not in v1; possibly in v2.

**Multi-project parallel orchestration.** Today's deployment runs one SimpleLoop per project. If I have five projects, that's five crontabs, five `.simpleloop/` directories, five sets of logs. There's no aggregate dashboard. A future capability worth investigating: a "fleet" view where one orchestrator dispatches across multiple projects, surfacing which loops are blocked, which are progressing, which are idle. Not urgent; not in scope for v1 or v2.

**Cost / token budget transparency.** Both projects today are silent about LLM cost. Each tick burns tokens; over an 8-hour overnight, the bill can be substantial. There's no per-tick cost log, no daily aggregate, no "you've spent $X tonight" warning. A future capability: capture token usage per tick (Claude's API returns it), aggregate to a daily budget, halt the loop if the budget is exceeded. The skeleton of this is the existing fail-counter pattern; the change is a different counter mechanism. Not in v1; possibly v2.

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

A condensed reference. Each principle is a one-line statement plus a brief gloss. Use as a checklist when designing future loops, or as a starting point for design conversations. The narrative essay above grounds each principle in incidents and rationale; this is the fridge-magnet version once you've internalised the narrative.

1. **The eight-hour question is the design forcing function.** "Does it survive being unattended for eight hours, and can the human reconstruct what happened from the files on disk?" If no, reject the design.

2. **File-based coordination over process coordination.** Files persist; processes crash. State on disk is recoverable; state in memory isn't. `cat` and `vim` beat dashboards.

3. **WORKPLAN is human-immutable; HANDOFF is agent-mutable.** The plan is sacred; the state is conversational. This split solves "fresh agent has no memory of what it was doing."

4. **STATUS field is the single decision point.** `grep -m1 '^STATUS:' HANDOFF.md` determines everything. No hidden state, no counters-only-in-logs.

5. **Loud failure beats silent failure.** The default path is the path most users take. Make it the safe one. When in doubt, halt and escalate; never silently continue.

6. **Deterministic checks gate LLM judgment.** Tests, lints, file-exists checks must pass before LLM opinion is consulted. The supervisor cannot mark its own homework.

7. **Every safety rail addresses a real observed failure.** Pre-mortem is good; dogfood is better. Document the incident → decision chain so future maintainers see the trace.

8. **Cwd anchoring is load-bearing.** Cron sets cwd=$HOME by default. Without anchoring to PROJECT_DIR, project-scoped settings.json is never loaded. (See D14 for the full story.)

9. **Three-strikes circuit breaker.** Three consecutive non-zero exits → halt. Bounded retry beats unbounded retry.

10. **Stagnation detector.** Five consecutive supervisor ticks with zero closures → halt. Catches "pleasantly busy but not progressing."

11. **Asynchronous handoff is the feature, not a gap.** One agent writes, exits. Next tick reads. No locks, no races. (Add a lock only when ticks can outlive the cron interval; see D21.)

12. **Supervisor cites evidence.** Every APPROVE references a specific artifact: commit hash, file path, test name, output excerpt. "Looks good" is not approval.

13. **Coder writes candidates; supervisor picks one.** Blockers are conversations, not failures. The coder presents 2-5 options; the supervisor decides between them.

14. **Stage gates are human-only.** Agents never tick them. The supervisor's role at a stage gate is to halt and escalate, not to approve.

15. **Green-to-green only.** Every commit must leave the test suite passing. Multi-commit refactors must be split at WORKPLAN time.

16. **Test where complexity is; validate in prod where simplicity is.** ccloop (one agent, simple state machine) → manual testing in prod. SimpleLoop (two agents, five STATUS values, four feature mechanisms) → 58 bats tests.

17. **Symlinks beat cp for actively-developed tools.** `cp source target` freezes the deployed at install time. `ln -s` makes drift structurally impossible.

18. **Periodic meta-review beats per-tick review for cumulative drift.** D19 regrounding fires every 10 supervisor ticks. The same model that approved Task N has structural blind spots for cumulative trajectory; a fresh re-read catches them.

19. **External audit catches what supervisors can't.** A different model instance, the human, or a checksum/diff reviewing the trace from outside, catches things no inside-the-loop supervisor can see. Build the JSONL viewer; use it regularly.

20. **The noise floor is itself a bug.** When an agent normalises a category of failure as "expected noise to ignore" (e.g. "the 54 fake test failures are pre-existing"), that normalisation is the failure to investigate. Loud-failure defaults break down if the loud failure is reframed as expected.

21. **API drift surfaces as a discrepancy to be resolved, never reconciled silently.** If WORKPLAN's smoke text and code's actual public method disagree, flag the gap explicitly. Silently fixing either side is silent spec drift.

22. **The compounding pattern: build, dogfood, document, distil.** Each project teaches the next. The discipline that makes this work isn't any technique; it's writing down *why* you did things while the reasons are still fresh.

23. **An agent must be told explicitly that it is autonomous.** "You are autonomous" cannot be assumed from context; it has to be in the prompt, with the supported escalation channels named (STATUS:BLOCKED for blockers, ESCALATE-NEEDS-HUMAN for the supervisor, stage-gates for human review). Without that, agents will reach for interactive tools that have no human attached.

24. **Idle time is waste; measure before defending the cadence.** A 15-minute cron interval looks careful at design time. With observed task durations of 3-7 minutes, it produces 60-87% idle time. Shortening to 5 minutes (with a concurrency lock) is 3x speedup at near-zero risk. Measure what you actually do, then set the cadence.

25. **Human-authored amendments respect the same green-to-green rule as agent commits.** If you intervene mid-loop, run tests before `git commit`. The system's discipline is symmetric - the human-in-the-loop is not exempt from the rules written for the agents. (Worked example: Appendix D step 6 - I committed the Sparky→Amber rename before noticing that an existing test hardcoded the old opener string, then had to ship a follow-up commit to bring the suite back to green. A single test run before commit would have caught it.)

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

### The meta-point

Every layer of the system - agent, supervisor, human, audit trail - did its job, including catching the human's discipline violation as it happened. That's what "the system runs while the human sleeps" requires: discipline at every layer that doesn't fail in graceful ways the moment the human is woken up. The amendment cycle in 25 minutes is faster than most pull-request review cycles, and the audit trail is more complete than most PR descriptions. The cost is that you have to write down the lesson at every step, which I've done in this appendix and in the git commit bodies.

The pagination bug from Stage 1 sits open until tomorrow's review because the human wasn't there at the time the agent flagged it. The Sparky→Amber rename was resolved in 25 minutes because the human was there. Both are correct outcomes for a system where WORKPLAN is immutable to agents but mutable to the human who owns it. The choice between deferred and resolved isn't made by the system; it's made by whether the human is awake.
