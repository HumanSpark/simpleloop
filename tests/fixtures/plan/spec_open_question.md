# Spec - Add a smoke script

Why: nothing proves the fixture wiring end to end.
Trigger: owner request, 2026-09-30.

## Goal
A smoke script exists.

## Scope
**In:** tools/smoke.sh. **Out:** everything else.

## Decisions Made
- Bash, not Python (assumed).

## Constraints
- Side-effect free.

## Prior Art
None.

## Dependencies
None.

## Acceptance Criteria
- tools/smoke.sh exits 0.

## Open Questions

- Should this run nightly?
