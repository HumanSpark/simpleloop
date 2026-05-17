# SimpleLoop Outstanding Work

Ideas surfaced during real-world dogfood that aren't urgent enough to spec
immediately but valuable enough to keep on the radar. Each entry has a
`Why:` (rationale) and a `Trigger:` (the incident or observation that
produced the idea), per the project's CLAUDE.md discipline rules.

Items with no `Why:` + `Trigger:` are candidates for immediate close
during sweep. Don't add anything here without both.

---

## Token-economics observability

### Permission-gap tax aggregator

- [x] Build a tool that aggregates `permission_denials` across the day's
  tick logs and reports a "permission-gap tax" per-project. Surface the
  count of denials grouped by `tool_name` + `command` pattern, and
  estimate token cost waste per pattern (rough: input + output of the
  turns containing denials).

  **Why:** Permission gaps don't surface as failures - the coder iterates
  around the denial, each iteration costing input + output tokens, and
  the tick exits 0 with the work done. The waste is silent. The
  voxmachina 2026-05-11 14:30 monster tick wasted ~7 turns on rejected
  `./venv/bin/ruff check` invocations because the project's
  `.claude/settings.json` didn't allow ruff. At ~50-100k quota_tokens per
  denial-iteration cycle, that's a $1-2 silent leak per affected tick.
  Across an overnight run, this is a real and recurring cost class with
  no current visibility surface.

  **Trigger:** voxmachina tick `20260511-143001.log` showed 7
  `permission_denials` for ruff variations; the user added a ruff allow
  rule the same day in response. Documented in
  `docs/2026-05-10-autonomous-loops-learnings.md` Appendix G Phase 9
  ("Outlier ticks and what they tell us") and in this conversation
  (chat reference: "ruff rule added to avoid that in future" exchange).

  **Done when:**
  - `bin/simpleloop-permission-gap-tax.sh [YYYY-MM-DD]` exists and is
    executable, follows the same conventions as
    `bin/simpleloop-usage-summary.sh`.
  - Parses `permission_denials` JSON arrays from the day's tick logs
    (`~/<project>/.simpleloop/log/<date>-*.log`).
  - Aggregates by `tool_name` + the first ~40 chars of `command`.
  - Reports counts + per-pattern estimated waste (turn count × avg
    per-turn token cost).
  - 2-3 bats tests covering: no denials in tick → no output;
    denials present → aggregated count + estimated waste; ignores
    closed-loop (allowed-after-rule-added) patterns.

  **Out of scope for v1 of this tool:** wiring it into the orchestrator
  as a periodic check, or auto-suggesting `.claude/settings.json` rules.
  Both are reasonable v2 extensions; the immediate value is operator
  visibility.

  **Done (2026-05-17):** Shipped as `bin/simpleloop-permission-gap-tax.sh`
  + `tests/permission_gap_tax.bats` (6 tests; suite 88 → 94). Pure
  awk/bash JSON scanner (no jq, per D4/D15) since `permission_denials`
  is a nested array buried in the tick log's raw `claude
  --output-format json` blob, not clean JSONL.

  Deviation note (interpretation, not a scope change): the spec's
  "ignores closed-loop (allowed-after-rule-added) patterns" cannot be
  implemented as written, because the `json` result records denials
  *only* — a *successful* post-rule tool call is never in the data, so
  "ruff succeeded after the rule was added" is unobservable. Closed-loop
  is therefore *inferred from absence*: a pattern denied in earlier logs
  but absent from the day's latest tick log is treated as resolved and
  excluded from ACTIVE TAX (still listed for visibility). This matches
  the trigger story (operator added the ruff rule the same day) and is
  the only signal derivable from the available data.

  Also added a `SIMPLELOOP_AVG_TURN_TOKENS=75000` fallback (safe-default
  review in the script header + commit message): used only when a day's
  logs have no parseable usage; every run prints the `avg turn cost
  basis:` line so the assumption is loud, not silent.

---

## Multi-loop budget coordination

- [ ] Decide how multiple concurrent SimpleLoops should coordinate token
  budget against a single user's Max-plan weekly quota.

  **Why:** SimpleLoop v1.7's daily quota cap is global-per-user
  (`~/.simpleloop/usage/` not per-project), which is correct for
  accounting. But two SimpleLoops running concurrently on different
  projects each see "I'm under my cap" while collectively exceeding the
  user's weekly quota - because they read the same usage log but only
  consult their own daily cap. The current safety net is the dashboard
  (human-monitored) and the daily cap (per-loop), neither of which
  catches cross-loop overlap.

  **Trigger:** Identified as the "next frontier" in
  `docs/2026-05-10-autonomous-loops-learnings.md` "What's still open"
  section, replacing the now-resolved "token budget transparency" item.
  Surfaced 2026-05-11 as a consequence of shipping v1.7.

  **Done when:** a spec exists in `docs/plans/` describing the chosen
  coordination mechanism (options to consider: shared budget file with
  file-locking, aggregate cap with per-project allocation, supervisor-
  side claim/release protocol, or explicit operator decision "only one
  SimpleLoop runs concurrently"). No implementation required for this
  item; the decision is the deliverable.

  **Out of scope:** Implementation. The decision needs to happen before
  implementation; this item closes when the spec lands.

---

## How to add an entry to this file

1. State the work as a `- [ ]` checkbox bullet with a clear title.
2. **Why:** one paragraph. What problem does this solve? Why isn't the
   current state acceptable in the long run?
3. **Trigger:** the specific incident, chat reference, commit, log file,
   or observation that produced the idea. If you can't cite the
   trigger, this idea hasn't earned a place here yet.
4. **Done when:** verifiable acceptance criteria, ideally
   greppable/runnable.
5. **Out of scope (optional):** explicit non-deliverables to prevent
   scope creep when the work is picked up later.
