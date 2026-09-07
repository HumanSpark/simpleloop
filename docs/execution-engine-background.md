<!--
File: docs/execution-engine-background.md
Purpose: Versioned design/R&D background for the SimpleLoop v3 argument - NOT the runtime contract.
Project: simpleloop | Date: 2026-09-07
-->

> # ⚠️ STATUS: DESIGN / R&D BACKGROUND - NOT THE AUTHORITATIVE CONTRACT
>
> **This document is an argument, not a specification.** It was written as
> background reasoning toward a possible SimpleLoop v3 and is kept because the
> argument is worth preserving. It is **not** a description of how the shipped
> loop behaves.
>
> **The authoritative account of runtime behaviour is, in order:**
>
> 1. the shipped code (`bin/simpleloop-run.sh` and friends);
> 2. the test suite (`tests/*.bats`), which is what actually pins behaviour;
> 3. any explicit v3 spec created later under `docs/plans/`.
>
> Where this document and the code disagree, **the code wins and this document is
> wrong.** Parts of it were written against an older reading of v2 and have since
> been corrected in place - see the `CORRECTED` notes inline, each of which names
> what the shipped behaviour actually is.
>
> **Read the three labels carefully.** Claims here are tagged:
>
> - **`[VERIFIED CURRENT GAP]`** - checked against the code on the stated date and
>   genuinely absent. Actionable.
> - **`[PROPOSED V3 CHANGE]`** - a design proposal. Nothing is committed to and
>   nothing is built. Do not cite as intent.
> - **`[BACKGROUND]`** - historical reasoning and comparison. Context only, and
>   the most likely to have decayed.
>
> Verification pass 2026-09-07 checked the GATE_RELAX and retry/stagnation claims
> against `bin/simpleloop-run.sh`; both were describing an older v2 state and are
> corrected below. Other claims in this document have **not** been re-verified.

---

## Claim classification index

Every substantive claim in this document falls into one of three buckets. This
index is the fast path; the inline tags are authoritative.

### `[VERIFIED CURRENT GAP]` - checked against the code 2026-09-07, genuinely absent

| Gap | Evidence | Status |
|---|---|---|
| **Reviewed-SHA invariant** - a verdict does not record which tree it reviewed, so an approval survives edits made after it | `grep -rn 'REVIEWED_SHA\|reviewed_sha\|candidate_sha' bin/ templates/ tests/` returned nothing | **BEING BUILT 2026-09-07** - this is the one implementation objective taken from this document |
| **Worktree isolation** - the loop installs into the project checkout, capping it at one concurrent job | `grep -rn 'worktree' bin/*.sh` returned nothing | Not built. Not scheduled. |

### `[PROPOSED V3 CHANGE]` - design proposals. Nothing is committed to; do not cite as intent

- Splitting state into shared / builder-notebook / **review packet**, so the
  reviewer does not inherit the builder's rationale (epistemic separation).
- Replacing the 5-state `STATUS` with the richer 10-state set
  (`BUILDING`, `AWAITING_REVIEW`, `NEEDS_REPAIR`, `NEEDS_DEPLOY`, `EXHAUSTED`, …).
- Separating `topology: A|B|C` from `effort:` and `authority:`, rather than one
  profile implicitly deciding all behaviour.
- Immediate self-paced dispatch (`while simpleloop-next; do …`) instead of cron latency.
- A thin fleet dispatcher above SimpleLoop; a companion JSON machine-state file.
- Bounded repair cycles per task (see the corrected retry section - this is a
  proposal, not a shipped behaviour).
- Whether relaxed gates should ever be permitted for production work (open **policy**
  question; the mechanism is already sound - see the corrected `GATE_RELAX` section).

### `[BACKGROUND]` - historical reasoning and comparison. Context only, most likely to have decayed

- The Experiment 01A/B/C framing and the A/B/C topology argument.
- The Ralph / Symphony / Gas Town comparison.
- The "SimpleLoop was already proto-Arm-B" lineage argument.
- The May v1 design quotes, including the two-rejection rule that never shipped.
- The Experiment 02 acceptance-test sketch.

### Corrections applied to this document

Two sections described an older v2 state and were rewritten in place on
2026-09-07. Both are marked `✅ CORRECTED` inline and state what the shipped code
actually does:

1. **`GATE_RELAX`** - it is already two-signal and non-silent; the surviving issue
   is policy, not mechanism.
2. **Retry logic** - the shipped loop has stagnation (default 5, zero-closure
   ticks → `NEEDS_HUMAN`) and three-strikes (non-zero exits → `FATAL`). Neither
   counts rejections, and nothing bounds repair cycles.

---

Yes. **SimpleLoop is the thing I was about to tell you to build.** More precisely, it is already the **inner execution engine** of the production agent system.

What Experiment 01 and the external research have added is a clearer answer about what should sit *inside* SimpleLoop and what should sit *above* it.

Your May design already contains most of the important ideas: immutable human plan, autonomous coding/review loop, deterministic checks before LLM judgement, bounded retries, explicit human escalation, durable state outside the conversation, local commits, and morning review. 

## Where SimpleLoop fits now

I would draw the eventual system like this:

```text
                         ALASTAIR
                            |
                     goals / priorities
                            |
                            v
                   FLEET WORK LEDGER
                  tasks + dependencies
                            |
                       Dispatcher
                /           |           \
               /            |            \
              A             B             C
          bounded work   serious work   investigation
               |            |             |
               |            |       parallel specialists
               |            |             |
               |            |          synthesis
               |            |             |
               |            |       owner decision?
               |            |             |
               |            |       emits bounded B task
               |            |             |
               +------------+-------------+
                            |
                            v
                       SIMPLELOOP
                 per-task execution engine
                            |
                     isolated worktree
                            |
                       Claude Code
                            |
                   deterministic gates
                            |
                     evidence package
                            |
                ACCEPT / NEEDS OWNER / etc.
                            |
                            v
                       OWNER INBOX
```

So I would **not build a new `spark-agent-runner` alongside SimpleLoop**.

I would evolve SimpleLoop into that runner.

Then later build only a **thin fleet dispatcher above it**.

---

# `[BACKGROUND]` SimpleLoop was already proto-Arm-B

Your original tight loop is:

```text
coder
  ↓
commit + make check
  ↓
BLOCKED
  ↓
supervisor
  ↓
approve / reject
  ↓
coder
```

That's recognisably the ancestor of Experiment 01B. 

What Experiment 01 taught us is that there is one crucial upgrade:

```text
OLD SIMPLELOOP

coder
  ↓
supervisor
  ↓
coder
  ↓
supervisor
```

should become:

```text
NEW SIMPLELOOP B

builder
  ↓
deterministic gate
  ↓
FRESH adversarial reviewer
  ↓
material defect?
   |
   yes
   ↓
builder repair
   ↓
FRESH final verifier
   ↓
ACCEPT
```

The word **fresh** is important.

Your May supervisor reads `context.md`, which contains accumulated discoveries, decisions and shared understanding from both agents. 

That is useful for continuity, but it is not ideal for independent verification.

Experiment 01B showed us that reviewer value comes partly from **epistemic separation**:

> don't inherit the builder's rationale; inspect the goal, candidate tree, diff, tests and measured reality yourself.

So I'd split SimpleLoop state into:

```text
shared operational state
    WORKPLAN
    task state
    owner decisions

builder notebook
    implementation discoveries
    reasoning / context

review packet
    original goal
    base SHA
    candidate SHA
    diff
    raw gate results
    acceptance criteria
```

The reviewer gets the third set, not necessarily the builder's entire notebook.

---

# `[PROPOSED V3 CHANGE]` A, B and C now fit around SimpleLoop cleanly

## A becomes SimpleLoop's cheap mode

Experiment 01A tells us that not every task needs the supervisor loop.

For a bounded task:

```text
SimpleLoop A

fresh worker
    ↓
implement
    ↓
deterministic gate
    ↓
evidence
    ↓
candidate complete
```

Potentially with blind review sampled afterwards rather than mandatory.

Your original architecture already has profiles trading speed against scrutiny. 

But I would now separate **topology** from **performance profile**.

Instead of:

```text
thorough
balanced
fast
max
```

implicitly determining all behaviour, use:

```yaml
topology: A | B | C
effort: thorough | balanced | fast
authority: local-safe | privileged-required
```

That is much clearer.

---

# `[PROPOSED V3 CHANGE]` C should sit partly outside SimpleLoop

Your May document deliberately excluded parallel coders because they introduce locking, branch management and merge conflicts. 

I think that was the right instinct.

Experiment 01C reinforces it.

Don't make SimpleLoop into:

```text
5 agents all editing one worktree
```

Instead C should be:

```text
parallel READ-ONLY specialists
          ↓
      synthesis
          ↓
demonstrated findings only
          ↓
      freeze scope
          ↓
  hand task to SimpleLoop B
```

So SimpleLoop remains principally the **delivery engine**.

The C-style investigation layer can use Claude native teams/workflows or several separate invocations, but once it has determined the actual work:

> it creates a WORKPLAN and hands that to SimpleLoop.

That is almost beautifully consistent with your original principle:

> **Human owns step zero. WORKPLAN is locked.**

The only extension is that sometimes an investigation team helps you create step zero.

---

# `[BACKGROUND]` Your WORKPLAN idea is still excellent

In fact, this is one of the strongest parts of SimpleLoop.

You wrote:

> The human owns step zero. WORKPLAN.md is created in collaboration with a planning agent, then locked. No agent rewrites the WORKPLAN. 

I would keep that.

It gives you:

```text
intent authority
       |
       v
immutable WORKPLAN
       |
       v
agents may implement
but cannot redefine success
```

That's extremely compatible with the HumanSpark North Star.

I would add a little structure to it, rather than replacing Markdown with YAML entirely.

For example:

```markdown
# CAL-017

Topology: B
Base: 98a47c3
Max repair cycles: 2
Runtime acceptance layer: code

## Goal

Implement authoritative calendar search...

## Acceptance

- [ ] ...
- [ ] ...
```

with perhaps a companion machine-state file:

```json
{
  "task": "CAL-017",
  "state": "REVIEW",
  "base_sha": "98a47c3",
  "candidate_sha": "4e69b12",
  "reviewed_sha": null,
  "repair_cycle": 1
}
```

Markdown remains the human contract.

JSON holds machine state.

---

# `[PROPOSED V3 CHANGE]` HANDOFF is also right, but STATUS needs upgrading

Your existing:

```text
READY
BLOCKED
NEEDS_HUMAN
FATAL
COMPLETE
```

was elegantly minimal. 

But `BLOCKED` currently deliberately means two different things:

* work completed and awaiting review;
* coder genuinely stuck.

That was clever for a five-state loop, but Experiment 01 shows that we now care about the distinction.

I'd evolve it to:

```text
READY
BUILDING
AWAITING_REVIEW
NEEDS_REPAIR
NEEDS_OWNER
NEEDS_DEPLOY
FAILED_GATE
EXHAUSTED
COMPLETE
FATAL
```

Then the runner can reason mechanically.

For example:

```text
candidate has unresolved deployment action
        ↓
COMPLETE is illegal
        ↓
NEEDS_DEPLOY
```

This directly fixes the weakness the blind judge identified in Arm B, where it said **ACCEPT** despite still needing a privileged service restart.

---

# `[VERIFIED CURRENT GAP]` Add one field that SimpleLoop currently lacks: reviewed SHA

> **Verified absent 2026-09-07** - no `REVIEWED_SHA` / `reviewed_sha` /
> `candidate_sha` anywhere in `bin/`, `templates/` or `tests/`. This is the one
> item from this document taken forward into implementation.

This is probably the single most important implementation change.

Every review should record:

```text
REVIEWED_SHA=abc123
VERDICT=PASS
```

Then:

```text
current SHA == reviewed SHA
       ↓
verdict valid
```

but:

```text
current SHA != reviewed SHA
       ↓
VERDICT INVALID
       ↓
fresh verification required
```

Experiment 01C exposed this exact orchestration bug.

The final verifier found five things; those five things were fixed; but the verifier did not subsequently inspect the final tree.

A deterministic reviewed-SHA invariant would make that impossible.

---

# `[BACKGROUND]` Your deterministic-gate instinct was exactly right

This sentence from May now looks especially prescient:

> The supervisor cannot mark its own homework. Where possible, deterministic rules and system-specific output checks gate approval, not the supervisor's opinion alone. 

Keep it.

Expand it.

I'd now say:

```text
agent judgement
      cannot
override deterministic red
```

Ever.

### ✅ CORRECTED 2026-09-07: `GATE_RELAX` already has the structural protection

**This section originally argued that `GATE_RELAX=1` in the `max` profile should
be retired or renamed something unmistakably unsafe, on the grounds that a
performance profile could silently change what "green" means. That criticism was
written against an older reading of v2 and does not describe the shipped code.**

What is actually shipped, verified at `bin/simpleloop-run.sh:476-500`:

- **Relaxation requires TWO independent signals**, not one. Both
  `SIMPLELOOP_GATE_RELAX=1` (set *only* by `profile=max`; no other profile sets
  it) **and** the exact ack token `SIMPLELOOP_MAX_ACK=i-accept-relaxed-gate`.
- **Either one missing or mistyped falls back to STRICT**, and `profile=max`
  without the ack emits a loud line saying the gate stayed strict and naming the
  token needed to relax it.
- **The relaxed banner cannot lie.** `TIER=relaxed` is set only when a tiered
  command *actually runs* - never merely because relaxation was requested.
  Requested-but-no-tiered-target falls back to strict and reports on a distinct
  loud line.

So relaxation is neither silent nor single-signal, which is what the original
objection was about. The safe-defaults review is recorded in the code comment at
the branch, and it names this as the single most safety-critical default in the
system.

#### 🔶 STILL OPEN - the policy question survives the correction

The mechanism is sound; **the policy is not decided.** The original recommendation
had a second half that the shipped code does not address:

> and prohibit it for production work.

Nothing today distinguishes an experimental run from a production one. An operator
who can set `profile=max` and type the ack token can relax the gate on production
work, loudly and deliberately - but nothing *refuses* it. Whether a relaxed gate
should ever be permitted for production work is an **open owner-level policy
question**, not a code defect. Recorded here so the correction above does not read
as "fully resolved".

The underlying doctrine stands unchanged and is worth keeping:

> Experiment 01 did not tell us *expensive checks are wasteful.*
> It told us *strong agents can be economical, but **false greens are expensive**.*

Performance profiles can reasonably alter model, thinking effort, review
frequency, batching and verbosity. They should not **silently** alter what "green"
means - and per the above, in the shipped code they do not.

---

# ✅ CORRECTED 2026-09-07: the retry discussion described the MAY DESIGN, not the shipped loop

**This section originally read the shipped loop as "after two rejections on the
same task, escalate to `NEEDS_HUMAN`", and called Experiment 01B's "maximum two
repair cycles" an independent confirmation of it. That quote is from the May v1
design document. It is not what runs.**

The shipped loop has **two separate mechanisms**, neither of which counts
rejections, verified at `bin/simpleloop-run.sh`:

**1. Stagnation → `NEEDS_HUMAN`** (`:1501-1530`)

`SIMPLELOOP_STAGNATION_THRESHOLD`, **default 5**. It counts consecutive
*zero-closure* ticks - ticks that closed no work - not rejections. Any closure
resets the counter to zero. At 5 it rewrites `STATUS: NEEDS_HUMAN` and clears both
the counter and the last-closures file.

**2. Three-strikes → `FATAL`** (`:1476-1488`)

Three consecutive **non-zero exits** rewrite `STATUS: FATAL`. This is about the
orchestrator failing, not about work quality, and `FATAL` is reserved for it -
the Overseer and every other halt path write `NEEDS_HUMAN` instead, deliberately.

## Why the distinction matters

The two are not interchangeable, and the difference is the point:

| | counts | trigger | terminal state |
|---|---|---|---|
| Stagnation | zero-closure ticks | no progress | `NEEDS_HUMAN` (clean halt) |
| Three-strikes | non-zero exits | the loop is broken | `FATAL` (circuit breaker) |
| *May design (never shipped)* | *rejections* | *repeated bad work* | *`NEEDS_HUMAN`* |

**Nothing in the shipped loop bounds repair cycles per task.** A builder can be
rejected repeatedly and, so long as each tick closes *something*, neither counter
fires. So Experiment 01B's "maximum two repair cycles" is **not** confirmed by the
shipped code - it is an unbuilt proposal that happens to match an unbuilt part of
the May design.

**`[PROPOSED V3 CHANGE]`** Bounded repair cycles per task, distinct from both
counters above. **`[BACKGROUND]`** The May two-rejection rule, which was specified
and never implemented.

This correction is the reason the status banner at the top of this file exists: the
original text drew an empirical-confirmation conclusion from a comparison between
two things that were both only ever proposals.

---

# `[BACKGROUND]` File-based coordination survives too

I would not rush to replace SimpleLoop's filesystem architecture.

Your original constraints were:

> No daemon processes, no message queues, no RPC. Markdown files and lock files are the entire coordination layer. 

For **one SimpleLoop run**, I still like that enormously.

Maybe:

```text
.simpleloop/
    state.json
    events.jsonl
    evidence/
    roles/
```

plus your human-readable Markdown.

But you do not need Postgres, Redis or a message bus.

The moment you get to **fleet-wide scheduling**, a tiny SQLite task index might become justified. But that sits above SimpleLoop.

---

# `[PROPOSED V3 CHANGE]` I would reconsider cron, though

Cron made perfect sense for v1 because the goal was "absolutely minimal automation".

But your document itself notes that the production code has since acquired `NEXT_TICK_AFTER` self-pacing and other improvements beyond the original sketch. 

For the new role, I'd probably want:

```text
dispatch agent
    ↓
agent exits
    ↓
read resulting state
    ↓
immediately dispatch next role
```

rather than:

```text
agent exits
    ↓
wait up to 15 minutes
    ↓
cron notices
```

The durability model can still be:

> every invocation is discrete and state lives on disk.

You don't need a resident daemon to get an immediate shell-driven loop.

Something like:

```bash
while simpleloop-next; do
    simpleloop-dispatch
done
```

with systemd able to restart the whole operation if needed.

That could dramatically improve throughput while preserving your original debugging simplicity.

---

# `[VERIFIED CURRENT GAP]` The other major missing piece is worktree isolation

> **Verified absent 2026-09-07** - no `worktree` in any `bin/*.sh`. Explicitly NOT
> being built in the reviewed-SHA change; listed here as a real gap, not as work in
> progress.

May SimpleLoop assumes it is installed **into the project checkout itself**. 

That's fine for one overnight project.

It becomes problematic when you want:

```text
10 concurrent fleet jobs
```

So I'd change setup from:

```text
SimpleLoop lives inside ~/project
```

to:

```text
task CAL-017
     ↓
create worktree
~/.local/share/simpleloop/runs/CAL-017/worktree
     ↓
run entire loop there
```

Then ten SimpleLoops can operate safely across repos or even multiple tasks in one repo.

The normal checkout stays untouched.

And each run has an exact base SHA.

---

# `[PROPOSED V3 CHANGE]` SimpleLoop should become the execution substrate beneath a new fleet layer

The part you *haven't* built is relatively small.

Call it whatever you like:

```text
SimpleLoop Fleet
AgentOps
SparkAgent
```

but its role is only:

```text
task ledger
    ↓
choose / accept topology
    ↓
allocate worktree
    ↓
start SimpleLoop
    ↓
watch result
    ↓
aggregate owner decisions
```

It should not know how to code.

SimpleLoop knows how to execute engineering work.

That gives you this clean separation:

### Fleet orchestrator owns

* tasks;
* priorities;
* dependencies;
* concurrency;
* which repo;
* which topology;
* morning summary;
* owner inbox.

### SimpleLoop owns

* one bounded engineering objective;
* fresh builder/reviewer roles;
* repair cycles;
* deterministic gates;
* candidate commits;
* evidence;
* task-level result.

### Repository owns

* its domain;
* its tests;
* its deployment mechanisms;
* its contracts.

### Human owns

* goals;
* architecture/authority decisions;
* privileged effects;
* final policy.

That's an excellent separation of concerns.

---

# `[BACKGROUND]` External research now maps almost directly onto SimpleLoop

The amusing part is that SimpleLoop sits roughly halfway between several systems we just researched.

Conceptually:

```text
Ralph
  |
  | fresh iterations + disk state
  |
SimpleLoop
  |
  | adds supervisor / deterministic gate
  |
Arm-B style delivery
  |
  | fleet work queue + isolated workspaces
  |
Symphony-like orchestration
```

And your original design predates our current conversation by months.

So the correct response is definitely **not**:

> throw SimpleLoop away and install whatever people on GitHub are doing.

It is:

> use those systems to pressure-test and upgrade SimpleLoop.

---

# `[PROPOSED V3 CHANGE]` I would make SimpleLoop v3 the productionisation project

Not a new runner.

The specification would roughly be:

```text
SimpleLoop v3

KEEP
✓ immutable WORKPLAN
✓ durable disk state
✓ discrete fresh agent invocations
✓ deterministic gates
✓ local commits
✓ bounded rejection loops
✓ NEEDS_HUMAN escalation
✓ no automatic production deployment
✓ morning handoff

CHANGE
△ supervisor → independent reviewer/verifier
△ reviewer does not inherit builder reasoning
△ explicit A/B topology
△ richer result states
△ exact candidate/reviewed SHA
△ any post-review edit invalidates verdict
△ evidence bundle per run
△ evidence-layer claims
△ run inside isolated worktree
△ immediate self-paced loop instead of timer latency
△ structural authority restrictions

ADD LATER
+ C read-only specialist investigation
+ fleet dispatcher
+ dependency-aware task ledger
+ owner inbox
+ batch scheduling
```

And I would specifically **not** add:

```text
× parallel coding agents in one project
× general agent chat
× message broker
× distributed scheduler
× web dashboard
× auto-deploy
× auto-push
```

yet.

---

# `[BACKGROUND]` Then Experiment 02 becomes a SimpleLoop v3 acceptance test

This is almost too neat.

Take the `cal-mcp` search/get feature.

Same base commit.

Then have SimpleLoop create:

```text
02A worktree
topology=A

02B worktree
topology=B
```

Run both autonomously.

SimpleLoop itself captures:

```text
goal
base SHA
candidate SHA
reviewed SHA
diff
gate outputs
agent reports
evidence layer
tokens
elapsed
final state
```

Then feed both evidence bundles to the blind judge.

That simultaneously tests:

1. the A/B hypothesis on the same feature;
2. SimpleLoop v3 itself;
3. worktree isolation;
4. evidence packaging;
5. fresh-review enforcement.

If that succeeds, **SimpleLoop has earned the right to become your standard engineering executor.**

---

## The biggest reframing

You were asking:

> "How do I productionise this new multi-agent idea?"

But having read SimpleLoop, I think the better answer is:

> **You already productionised the basic idea in May. What you lacked was empirical calibration and fleet-level orchestration.**

Experiment 01 has now given you that calibration.

External projects like Symphony, Ralph, Gas Town and the various Claude orchestrators give you patterns to compare against.

So I would not start another project.

I would **reopen SimpleLoop, treat Experiment 01 as its R&D evidence, and evolve it from an overnight supervisor/coder loop into the canonical HumanSpark engineering execution engine.**
