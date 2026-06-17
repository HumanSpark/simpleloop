# SimpleLoop Reference Gotchas

Subsystem-specific mechanics and edge cases extracted from `CLAUDE.md` to keep
the always-loaded file within its token budget. Load this when working *in* the
relevant subsystem (token economics, the v1.7 mechanisms, citation-rot
detection, the trap-prone bash patterns). `CLAUDE.md` carries one-line pointers
back here.

Per `.claude/rules/claude-md-discipline.md`: reference gotchas for specific
subsystems belong here, not in the always-loaded `CLAUDE.md`. Extracted
2026-06-17 during the small→medium budget re-baseline.

---

## v1.7 token-awareness mechanisms (full detail)

These three are summarised as one bullet in `CLAUDE.md` "Key Patterns" (with the
env-var names and defaults); the operational detail lives here.

### Per-mode model selection (v1.7 §2)

Three env vars `SIMPLELOOP_MODEL_{CODER,SUPERVISOR,REGROUNDING}` with defaults
`claude-sonnet-4-6` / `claude-opus-4-7` / `claude-opus-4-7`. Precedence: per-mode
wins, legacy `SIMPLELOOP_MODEL` is fallback, built-in default last. The
regrounding-tick decision is computed BEFORE model selection so a regrounding
tick uses `SIMPLELOOP_MODEL_REGROUNDING` (not the supervisor default). Coder
default is Sonnet because all coder work involves judgement calls; Haiku is
reserved for callers who explicitly opt in for tightly-specced mechanical tasks.

### Size-triggered context.md truncation (v1.7 §1)

Pre-dispatch, if `context.md` exceeds `SIMPLELOOP_CONTEXT_MAX_CHARS` (default
40000), archive the older portion to
`.simpleloop/context-archive/YYYY-MM-DD-HHMM.md` and replace with a one-line
pointer. Cut point uses 500-byte headroom (the pointer itself costs ~150 bytes,
so without headroom the post-truncation file stays just over threshold and
re-truncates on every tick). Snaps forward to the next bullet (`^- `) within 30
lines when present, preserving entry coherence. Setting
`SIMPLELOOP_CONTEXT_MAX_CHARS=0` disables entirely.

### Daily token budget enforcement (v1.7 §3)

Per-tick: claude is invoked with `--output-format=json`; four token fields
(`input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`,
`output_tokens`) plus `total_cost_usd` are parsed pure-bash via
`grep -oE | head -1 | grep -oE '[0-9]+'` (the `head -1` avoids double-counting
between top-level `usage` and nested `iterations[]`). The derived
`quota_tokens = input + cache_creation + output` is the budget metric;
`cache_read_input_tokens` is logged but excluded because Anthropic docs confirm
cache reads bypass ITPM and cost 10% in $.
`cache_hit_ratio = cache_read / (input + cache_creation + cache_read)` - the
denominator includes input_tokens so large uncached pastes correctly drop the
ratio. Records appended to `~/.simpleloop/usage/YYYY-MM-DD.jsonl`. Pre-tick: sum
today's `quota_tokens`; if over `SIMPLELOOP_DAILY_TOKEN_BUDGET` (default 500_000,
a safety-net cap allowing ~7 typical coder ticks at observed rate), rewrite
STATUS to `NEEDS_HUMAN`, exit 0. Scope is GLOBAL (user-home, not per-project).
`SIMPLELOOP_DAILY_TOKEN_BUDGET=0` disables enforcement while keeping logging
active. The user's claude.ai dashboard remains the ground truth; this default is
a backstop. Per-mode breakdown via `bin/simpleloop-usage-summary.sh`.

---

## Cross-tracker citation rot detection (D20, full detail)

Opt-in `Cites: <path>[#<task-id>]` syntax under WORKPLAN tasks. Four rot reasons
checked first-match-wins: missing-file, file-archived
(`> **ARCHIVED YYYY-MM-DD` header in first 20 lines), task-id-missing,
task-already-closed. Cadence: startup-once (marker
`.simpleloop/cites_checked_once`, force re-run via `SIMPLELOOP_FORCE_CITES=1`)
plus periodic (every `SIMPLELOOP_CITES_EVERY=10` ticks; `0` disables periodic).
On rot: `STATUS: NEEDS_HUMAN` plus a "Cross-tracker citation rot detected"
markdown table appended to HANDOFF. Loud-failure default per
`.claude/rules/safe-defaults.md`.

---

## Trap-prone patterns (the bugs that bit us)

Each of these is summarised as a one-line warning in `CLAUDE.md` "Things to Watch
Out For"; the reproduction and rationale live here.

### Stage-gate verification matches on category, not identity

Stage-gate verification on the human side fails the same way ad-hoc human checks
always fail: humans pattern-match on category, not identity. A gate that says
"confirm the test email arrived" can match an unrelated test email already in the
inbox. WORKPLAN stage gates must (a) include a unique signature in the evidence
(UUID, timestamped subject) and (b) prefer machine-verified-then-human-ack over
human-performs-the-test. Authoring discipline lives in `templates/WORKPLAN.md`
under "Stage gates". Trigger: voxmachina 2026-05-11 dogfood — a Jane Doe @
example.com test email was conflated with a voxmachina smoke that had not
actually been sent.

### Supervisor confabulation has a specific shape

It explains state changes (STATUS flips, counter resets) by invoking
plausible-sounding orchestrator mechanisms the supervisor did not actually
observe. 2026-05-11 session: supervisor explained STATUS=NEEDS_HUMAN → BLOCKED
via the regrounding mechanism, which `bin/simpleloop-run.sh:102-107` cannot do —
halt fires before regrounding. The supervisor prompt now forbids inventing
mechanisms; unknowns must be stated as unknowns.

### LOG_FILE second-resolution collision

`LOG_FILE` is timestamped with second resolution. Two ticks firing in the same
second share the same log file (append mode) - latent since 2026-05-07 but
harmless when only humans read logs. Surfaces hard the moment any code grep's the
log expecting per-tick output (v1.7 §3 token parsing). Fix in place: claude's
stdout is captured to a per-invocation `mktemp` file (CLAUDE_OUT), parsed there,
then appended to LOG_FILE. Same trap awaits any future feature that needs "the
output of THIS tick" - don't grep LOG_FILE for it.

### set -euo pipefail + grep-in-command-substitution

`set -euo pipefail` interacts dangerously with `grep` exit codes inside command
substitution. A pipeline like `VAR=$(grep PATTERN file | awk ...)` where `grep`
finds no matches returns non-zero under `pipefail`, which propagates through
command substitution and trips `set -e`, killing the script. Wrap any
grep-in-pipeline-in-substitution in `{ ... ;} || true`. The v1.7 token-parser
tripped every existing bats test until this guard landed; the budget-check sum
has the same shape.
