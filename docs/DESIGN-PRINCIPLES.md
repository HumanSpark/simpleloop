# SimpleLoop Design Principles

A condensed reference for the disciplines that make autonomous coding loops
operate without continuous supervision, with bounded authority and inspectable evidence. Each principle is a one-line rule
plus a brief gloss; the narrative essay grounding each principle in real
incidents lives at
[`2026-05-10-autonomous-loops-learnings.md`](2026-05-10-autonomous-loops-learnings.md).
Read that when you need to know *why*, not just *what*.

**Principles originally revised:** 2026-05-18; editorial framing updated 2026-12-10.

> Historical principle numbers are preserved. Later execution contracts refine or supersede implementation details, especially principles 3–4, 6, 11 and 14. See the [current architecture](ARCHITECTURE-OVERVIEW.md) for the authoritative contract chain.

38 principles in eight thematic clusters. Numbers are stable; ranges in
each cluster header are non-contiguous because principles were added in
discovery order, not topic order. v7 (2026-05-11) added cluster 6 for
token-economics and budget discipline (30-34); v8 (2026-05-18) added
cluster 7 for loop-economics estimation (35-37).

(Registry note: this is THE canonical principle registry, decided
2026-06-17. The `2026-05-10-autonomous-loops-learnings.md` Appendix C is
a separate, date-stamped in-essay distillation that stopped at 34/six on
2026-05-11; it is now explicitly frozen as a historical snapshot carrying
a banner that points here. Add new principles only to this card. The
divergence was a pre-existing artefact, not introduced by v8; the
OUTSTANDING-WORK reconciliation item is now closed.)

---

## Design forcing function and core architecture (1-4)

**1. Bounded, inspectable autonomy is the design forcing function.** Can the
loop operate without continuous supervision, stop when it lacks evidence or
authority, and let the human reconstruct what happened from the files on disk?
If not, reject the design.

**2. File-based coordination over process coordination.** Files persist;
processes crash. State on disk is recoverable; state in memory isn't.
`cat` and `vim` beat dashboards.

**3. WORKPLAN is human-immutable; HANDOFF is agent-mutable.** The plan is
sacred; the state is conversational. This split solves "fresh agent has no
memory of what it was doing."

**4. Authoritative STATUS is the single dispatch decision point.** Since
contract v4, the runner reads `STATUS=` in `.simpleloop/state`; HANDOFF.md
is a narrative rendering, not execution authority. No hidden state.

---

## Failure modes, safety rails, and dispatch (5-11)

**5. Loud failure beats silent failure.** The default path is the path
most users take. Make it the safe one. When in doubt, halt and escalate;
never silently continue.

**6. Deterministic checks gate LLM judgment.** Tests, lints, file-exists
checks must pass before LLM opinion is consulted. The supervisor cannot
mark its own homework.

**7. Every safety rail addresses a real observed failure.** Pre-mortem is
good; dogfood is better. Document the incident → decision chain so future
maintainers see the trace.

**8. Cwd anchoring is load-bearing.** Cron sets cwd=$HOME by default.
Without anchoring to PROJECT_DIR, project-scoped settings.json is never
loaded. (See D14 in the spec for the full incident.)

**9. Three-strikes circuit breaker.** Three consecutive non-zero exits →
halt. Bounded retry beats unbounded retry.

**10. Stagnation detector.** Five consecutive supervisor ticks with zero
closures → halt. Catches "pleasantly busy but not progressing."

**11. Asynchronous handoff is the feature, not a gap.** One agent writes,
exits. Next tick reads. A per-project lock prevents overlapping ticks.

---

## Agent disciplines at tick time (12-17)

**12. Supervisor cites evidence.** Every APPROVE references a specific
artifact: commit hash, file path, test name, output excerpt. "Looks good"
is not approval.

**13. Coder writes candidates; supervisor picks one.** Blockers are
conversations, not failures. The coder presents 2-5 options; the
supervisor decides between them.

**14. Stage gates are human-only.** Agents never tick them. The
supervisor's role at a stage gate is to halt and escalate, not to approve.

**15. Green-to-green only.** Every commit must leave the test suite
passing. Multi-commit refactors must be split at WORKPLAN time.

**16. Test where complexity is; validate in prod where simplicity is.**
ccloop (simple state machine) → manual testing in prod. SimpleLoop (two
agents, five STATUS values, four feature mechanisms) → 58 bats tests.

**17. Symlinks beat cp for actively-developed tools.** `cp source target`
freezes the deployed at install time. `ln -s` makes drift structurally
impossible.

---

## Drift detection, audit, and operational discipline (18-24)

**18. Periodic meta-review beats per-tick review for cumulative drift.**
D19 regrounding fires every 10 supervisor ticks. The same model that
approved Task N has structural blind spots for cumulative trajectory; a
fresh re-read catches them.

**19. External audit catches what supervisors can't.** A different model
instance, the human, or a checksum/diff reviewing the trace from outside,
catches things no inside-the-loop supervisor can see.

**20. The noise floor is itself a bug.** When an agent normalises a
category of failure as "expected noise to ignore," that normalisation is
the failure to investigate. Loud-failure defaults break down if the loud
failure is reframed as expected.

**21. API drift surfaces as a discrepancy to be resolved, never reconciled
silently.** If WORKPLAN's smoke text and code's actual public method
disagree, flag the gap explicitly. Silently fixing either side is silent
spec drift.

**22. The compounding pattern: build, dogfood, document, distil.** Each
project teaches the next. The discipline that makes this work isn't any
technique; it's writing down *why* you did things while the reasons are
still fresh.

**23. An agent must be told explicitly that it is autonomous.** "You are
autonomous" cannot be assumed from context; it has to be in the prompt,
with the supported escalation channels named. Without that, agents will
reach for interactive tools that have no human attached.

**24. Idle time is waste; measure before defending the cadence.** A
15-minute cron interval looks careful at design time but produces 60-87%
idle time against 3-7 minute task durations. Shortening to 5 minutes (with
a concurrency lock) is 3x speedup at near-zero risk.

---

## Human/agent boundary and verification-surface discipline (25-29)

**25. Human-authored amendments respect the same green-to-green rule as
agent commits.** If you intervene mid-loop, run tests before `git commit`.
The system's discipline is symmetric - the human-in-the-loop is not exempt
from the rules written for the agents. Worked example: Appendix D.

**26. Each verification layer must own a surface its operator can reach.**
Coder verifies via pytest, file shape, ruff. Supervisor verifies via
commit scope, cited evidence, test results. Human verifies via live
systemd, real network with creds, hardware. When a Done-when names a
surface its nominal verifier cannot reach, the answer is a new task class
(INSTALL GATE), not more permissions for a verifier that lacks the
environment. Worked example: Appendix E.

**27. Side-effect-producing tests must be opt-in via marker registration
plus `addopts`, never opt-out via runtime skip.** A `@pytest.mark.X`
without a corresponding `addopts = "-m 'not X'"` is decorative; the test
still runs by default. Same shape as principle 5 applied to test
collection.

**28. Pulled-forward integration smoke beats deferred batch integration
test.** When a WORKPLAN concentrates end-to-end testing in a single batch
stage near the end (signal: a stage labelled "scenarios" / "demo flows" /
"synth tests"), insert a sanity-smoke task at the earliest stage where the
substrate can run one end-to-end flow. One scenario, 2-4 turns, minimal
assertions. Codified as `~/.claude/rules/integration-smoke.md`. Worked
example: Appendix F.

**29. Human WORKPLAN amendments must commit BEFORE the next STATUS flip,
not just be authored.** The "specific files only" coder discipline
(`git add <file>`, never `git add -A`) protects against unrelated-file
contamination but does NOT protect against same-file contamination when
the file has uncommitted human edits the coder will absorb. Discipline:
human edit → commit → verify `git status --porcelain` empty → only THEN
flip STATUS. Corollary to principle 25.

---

## Token economics and budget discipline (30-34)

**30. Tokens are the only resource an autonomous loop cannot
replenish.** Subscription quota is irreplaceable. A loop that's correct
but burns through weekly cap has failed even if every tick was correct.
Token-accounting is first-class, not a footnote.

**31. The budget metric must match the constraint.** USD is enterprise
billing weight. `total_tokens` (input + output) misses cache_creation.
**quota_tokens = input + cache_creation + output** is the
pure-bash-extractable proxy for what Max plan rate limits track.

**32. Cache reads are billing-distinct AND quota-distinct.** They cost
10% in $ AND bypass ITPM. Log them for `cache_hit_ratio` analysis;
exclude them from the budget. The first SimpleLoop v1.7 parser
conflated them; the corrected one separates them.

**33. Token parsers must validate against real model output, not
stubs.** Stubs verify regex; real claude reveals schema (top-level
`usage` vs nested `iterations[]`, the `cache_creation` /
`cache_read` / `ephemeral_5m` / `ephemeral_1h` field structure).
Pre-deployment smoke against real claude is mandatory.

**34. The user's billing dashboard is ground truth; the loop's
counter is a proxy.** Subscription accounting is opaque; the parser
approximates. When projection and dashboard diverge, the dashboard
wins; investigate the parser, not the dashboard.

## Loop-economics estimation (35-37)

**35. An economic prior carries its data-quality, not just its
numbers.** n is weak; *asymmetric* n is the real signal. The
loop-economics dataset (Appendix H) is n=2 where one build is
per-task-verified and the other run-level-only (pre-v1.7 logging
absent). Encode a `quality` flag per row, weight/exclude by it, and
make the estimator *say* "n=2 weak ASYMMETRIC prior, bands wide" out
loud. An unrecoverable figure is recorded as null, never a guessed
number — false precision is the failure mode (estimator spec). The
honest dataset that says it is thin beats a confident one that isn't.

**36. The bootstrapping tax is a one-off line item, never amortised
into marginal cost.** personalcfo Task 1 cost 8 ticks / 779K / $9.65
+ ~2h human latency purely because `Write` was not pre-approved —
that is setup tax, not the cost of a task. Amortising it poisons the
per-task prior. Budget it separately; mitigate by pre-approving
permissions before kickoff (Appendix H Phase 2).

**37. Cron cadence is a wall-clock lever, NOT a token lever (refuted
hypothesis, negative knowledge).** "Tighten the cadence to keep the
prompt cache warm between ticks and cut tokens" was tested and
falsified: the first-ever personalcfo tick hit 0.947 cache_hit with
zero possibility of inter-tick inheritance; a 2h-gap tick still hit
~0.95. `cache_read` is intra-invocation-dominated and cadence-
independent. Confirmed twice over by the v2 cache-TTL spike
(SimpleLoop's stateless-per-tick model never reuses cross-tick cache
regardless of TTL). Do not re-propose tightening cadence for token
savings; there are none to harvest. (Appendix H Phase 4.)

---

## Planning authority (38)

**38. Planning authority is explicitly constructed, never inherited from the
interactive coding environment - and the property is proven, not the flags.**
A planner launched with Claude Code's defaults inherits the user's and the
project's allow-lists and every configured MCP server. Measured 2026-09-30:
with default setting sources a supposedly read-only `-p` planner COMMITTED
through a user-level `Bash(git *)` grant, and `--tools` left mail, calendar and
repo-write MCP tools in place. The flags that close this today
(`--setting-sources ''`, `--strict-mcp-config`, an explicit read-only allow-list,
no write tool) state the INTENT and will drift with Claude Code. The asset is
`tools/planner_contract_preflight.sh`: it runs the production argv against real
claude, with a positive control showing the leak exists without the flags. Re-run
it after every Claude Code upgrade. The same rule applies to any future role
that gets less authority than the operator's own session. Known boundary: the
repository snapshot cannot see writes outside the repository. Accepted for an
operator-invoked planner, and not accepted for anything unattended.

---

## See also

- [`2026-05-10-autonomous-loops-learnings.md`](2026-05-10-autonomous-loops-learnings.md) -
  the full writeup with Lessons 1-10, anti-patterns (Appendix A), a
  daily-tick walkthrough (Appendix B), and the worked-example appendices
  D/E/F referenced above.
- [`../CLAUDE.md`](../CLAUDE.md) - SimpleLoop project-specific rules,
  gotchas, and the Things-to-Watch-Out-For section.
- `~/.claude/rules/integration-smoke.md`,
  `~/.claude/rules/safe-defaults.md`,
  `~/.claude/rules/development-discipline.md` - always-loaded global rules
  that complement these principles.
