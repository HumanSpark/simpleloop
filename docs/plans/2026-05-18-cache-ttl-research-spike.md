# Research spike: 1h prompt-cache TTL for SimpleLoop — findings + go/no-go

**Status:** COMPLETE — recommendation **NO-GO**. v2 Stage 5 / Task 19.
**Date:** 2026-05-18
**Project:** simpleloop
**Ships:** nothing. No code, no config, no default. (Per the spec this
lever was *research-flagged, not a build commitment*; this note is the
deliverable and it explicitly does not become an implicit feature.)

**Why:** The v2 spec listed a 1h prompt-cache TTL as one of the "cheap
serial levers", flagged for investigation: SimpleLoop's cadence is
token-neutral but wall-clock-relevant, and the hypothesis was that a
longer cache TTL might let cross-tick prompt cache survive a slow cron
cadence and cut `cache_creation` cost. Before any build, the spec
required confirming the lever is even reachable from SimpleLoop's
invocation surface.

**Trigger:** v2 Stage 5 Task 19 (the spec's `Out:` /
"research-flagged" item; spec
`docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md`,
"Cheap serial levers ... 1h prompt-cache-TTL (research-flagged:
investigate the Claude Code cache-control surface; not a build
commitment)"). Researched 2026-05-18 via the `claude-code-guide`
agent against current docs (evidence-derived per Rule 7.13, not
asserted from memory).

## The question

Can a process that ONLY shells out to the `claude` CLI
(`claude --print --output-format=json ...`, once per cron tick — never
the Anthropic Messages API directly; SimpleLoop is D4 bash-only/CLI-
only by design) obtain a 1-hour prompt-cache TTL, and would it help
SimpleLoop's cross-tick economics?

## Findings (evidence-cited)

1. **No CLI knob for cache TTL — firm, not roadmap.** The `claude`
   binary exposes no flag, no `settings.json` field, and no env var
   for prompt-cache TTL. Confirmed against the CLI reference and the
   open feature request
   [anthropics/claude-code#16442](https://github.com/anthropics/claude-code/issues/16442)
   (Jan 2026), which explicitly notes the API supports
   `cache_control.ttl` but the CLI does not surface it. No announced
   beta/roadmap to expose it.
2. **Default TTL is 5 minutes** (silently regressed from 1h in early
   March 2026 —
   [#46829](https://github.com/anthropics/claude-code/issues/46829)).
   Max-plan subscribers get 1h server-side automatically, but it is
   **uncontrollable and unverifiable from the CLI** (no flag to
   request or confirm it).
3. **The decisive finding — cross-invocation cache reuse does not
   happen for SimpleLoop's model, independent of TTL.** Claude Code's
   prompt cache is *session-local* (tied to a session under
   `~/.claude/projects/`), not network-persistent. SimpleLoop fires a
   *fresh, independent* `claude -p` invocation per cron tick — a new
   session each time, no prior cache context. So even a 1h TTL would
   not produce cross-tick prompt-cache reuse: the architecture, not
   the TTL, is the binding constraint.
4. Reliable per-invocation 1h-cache control would require calling the
   Anthropic SDK/Messages API directly with explicit
   `cache_control: {type: ephemeral, ttl: "1h"}` — which contradicts
   D4 (bash-only/CLI-only at runtime) and is out of scope.

## Recommendation: NO-GO

Do not implement, and do not add a placeholder/default for it. Two
independent blockers, either alone sufficient:

- **Unreachable:** no CLI surface to set/verify it (#16442).
- **Inapplicable:** SimpleLoop's per-tick independent-session model
  means cross-tick prompt cache never reuses regardless of TTL.

This **refutes the spec's hypothesis**, not merely "couldn't find a
knob." The note worth carrying forward (sharpens the loop-economics
finding that "cache_read is intra-invocation dominant; cadence is
token-neutral"): cadence is token-neutral **because each tick is a
fresh session with zero cross-process cache** — TTL is not even the
operative reason. The real (large) cache benefit is and remains
*intra-invocation* (the within-tick `cache_read`), which SimpleLoop
already gets for free and TTL does not affect.

## What is NOT changed by this note

No file in `bin/`, `templates/`, `tests/`, or any config. The 4-tier
profile system gained no cache toggle. The spec's other levers
(neutral gate, supervisor tiering, terser output, profiles) are
unaffected — this was always the one explicitly-not-committed item.

## Revisit trigger (conditional, not dated)

Reopen only if BOTH hold: (a) #16442 ships a CLI/env knob for cache
TTL, AND (b) SimpleLoop adopts a persistent/reused-session invocation
model (a fundamental architecture change, contradicting the current
stateless-per-tick design philosophy). Neither is imminent; absent
both, this stays NO-GO.
