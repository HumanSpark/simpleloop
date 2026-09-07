#!/usr/bin/env bash
# File: bin/simpleloop-run.sh
# Purpose: Single tick of the SimpleLoop autonomous development loop.
# Project: simpleloop | Date: 2026-05-07
#
# Overview: One invocation per cron tick. Reads the STATUS field in
# HANDOFF.md and dispatches one mode (supervisor or coder) of the
# Claude binary with the appropriate system prompt, captures exit
# code, and updates failure and stagnation counters. Exits 0 on halt
# states (NEEDS_HUMAN, FATAL, COMPLETE) without invoking claude. This
# file is the v1 skeleton: env, paths, fail-fast, log file. Dispatch
# logic lands in WORKPLAN Tasks 8-11.

set -euo pipefail

# --- Configuration (env-overridable) ---
# Model selection moved to per-mode dispatch (see "Per-mode model
# selection" block below). The three SIMPLELOOP_MODEL_{CODER,SUPERVISOR,
# REGROUNDING} env vars override the per-mode defaults; the legacy
# SIMPLELOOP_MODEL env var is honoured as a fallback for unmigrated
# installs (see docs/plans/2026-05-11-simpleloop-token-optimisation.md).
PROJECT_DIR="${SIMPLELOOP_PROJECT:-$HOME/project}"
STAGNATION_THRESHOLD="${SIMPLELOOP_STAGNATION_THRESHOLD:-5}"

# --- Derived paths ---
PROMPTS_DIR="$PROJECT_DIR/prompts"
LOG_DIR="$PROJECT_DIR/.simpleloop/log"
HANDOFF="$PROJECT_DIR/HANDOFF.md"
WORKPLAN="$PROJECT_DIR/WORKPLAN.md"
FAIL_COUNT_FILE="$PROJECT_DIR/.simpleloop/fail_count"
STAGNATION_COUNT_FILE="$PROJECT_DIR/.simpleloop/stagnation_count"

# --- Fail fast if project not set up ---
# The orchestrator should only run against a project that has been
# scaffolded via simpleloop-setup.sh. Silently creating .simpleloop/
# under the default $HOME/project path leaves stray state after
# exploratory runs and violates the principle of least surprise. See
# context.md (2026-05-07 entry) for the full rationale.
if [ ! -d "$PROJECT_DIR" ]; then
    echo "Error: PROJECT_DIR=$PROJECT_DIR does not exist." >&2
    echo "Run simpleloop-setup.sh first or set SIMPLELOOP_PROJECT." >&2
    exit 2
fi

# --- Anchor cwd to PROJECT_DIR before any claude invocation ---
# Cron sets cwd to $HOME by default. Without this cd, the cron-fired
# claude inherits cwd=$HOME and:
#   (a) cannot find PROJECT_DIR/.claude/settings.json (project-scoped
#       permissions are never loaded);
#   (b) the user message "Read HANDOFF.md" looks in $HOME, not the
#       project;
#   (c) auto-discovery may walk into sibling projects under $HOME,
#       cross-contaminating context.
# This cd is the briefing's §8 sketch ("cd "$PROJECT_DIR""); it was
# dropped during the v1 implementation and the v1 dogfood on sparkforge
# surfaced the consequences (see context.md 2026-05-08 entry on
# permission-denied + cross-project context leak).
cd "$PROJECT_DIR"

mkdir -p "$LOG_DIR"

# --- Concurrency lock (D21) ---
# Cron fires on a fixed interval; if a tick's claude invocation runs
# longer than the interval, the next cron firing would otherwise
# dispatch a second claude against the same HANDOFF/STATUS, racing on
# Edits and producing inconsistent state. Acquire an exclusive
# non-blocking flock on .simpleloop/run.lock for the script's lifetime;
# if a previous tick is still running, exit cleanly so the next cron
# firing tries again. Originally not needed at the 15-min cadence
# (coder ticks finish in 3-7 min); required once SIMPLELOOP_INTERVAL
# drops below the worst-case mode-execution time (~7 min observed).
LOCK_FILE="$PROJECT_DIR/.simpleloop/run.lock"
SKIPPED_LOG="$LOG_DIR/skipped.log"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
    # Append to a stable file (cron's `2>&1 >/dev/null` discards stderr,
    # so without this the skip event would be invisible). One line per
    # skip; cheaper than creating per-tick log files for events where
    # claude was never invoked.
    echo "[$(date)] Previous tick still running; skipping this firing." >> "$SKIPPED_LOG"
    exit 0
fi

TIMESTAMP=$(date +%Y%m%d-%H%M%S)
LOG_FILE="$LOG_DIR/$TIMESTAMP.log"

# --- Tick start ---
# MODEL is intentionally omitted here — it is selected per dispatch
# mode after STATUS is read (see "Per-mode model selection" below)
# and logged at that point as `model=<name>`.
{
    echo "[$(date)] SimpleLoop tick start"
    echo "  PROJECT_DIR=$PROJECT_DIR"
    echo "  STAGNATION_THRESHOLD=$STAGNATION_THRESHOLD"
} | tee -a "$LOG_FILE"

# --- Runner-authoritative state (contract v4 — docs/RUNNER-AUTHORITY.md) ---
# The four categories this file keeps distinct, deliberately:
#   AGENT PROPOSAL         untrusted input (HANDOFF STATUS text, VERDICT,
#                          COMPLETED_TASK) — never a transition by itself
#   DETERMINISTIC OBSERVE  bash-measured facts (candidate-bound gate result)
#   RUNNER TRANSITION      the only writer of authoritative state
#   OPERATOR ACTION        explicit, audited authority (simpleloop-control.sh)
#
# HANDOFF.md is operator NARRATIVE. Its STATUS line is RENDERED from this
# state and read only as a proposal. Editing it by hand no longer transitions
# anything — see docs/RUNNER-AUTHORITY.md for the supported operator path.
STATE_FILE="$PROJECT_DIR/.simpleloop/state"
CONTROL_LOG="$PROJECT_DIR/.simpleloop/control.log"

_state_get() { { grep -m1 "^$1=" "$STATE_FILE" 2>/dev/null | cut -d= -f2-; } || true; }
# Identity of the authoritative state, for the during-dispatch guard.
_state_identity() { sha256sum < "$STATE_FILE" 2>/dev/null | cut -d" " -f1 || true; }

# The ONLY authoritative writer. Every call is a runner transition.
_runner_transition() {
    local _new="$1" _phase="${2:-}" _reason="${3:-}" _task="${4:-}"
    local _prev; _prev=$(_state_get STATUS)
    mkdir -p "$(dirname "$STATE_FILE")"
    {
        echo "STATUS=$_new"
        echo "PHASE=$_phase"
        echo "REASON=$_reason"
        echo "TASK_KEY=$_task"
        echo "SPEC_ID=${SPEC_ID:-}"
        echo "SPEC_GENERATION=${SPEC_GENERATION:-}"
        echo "CANDIDATE_ID=${CANDIDATE_ID_PRE:-}"
        echo "CANDIDATE_GENERATION=${CANDIDATE_GENERATION:-}"
        echo "CANDIDATE_POLICY_ID=${CANDIDATE_POLICY_ID:-}"
        echo "PREVIOUS_STATUS=$_prev"
        echo "UPDATED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z')"
        echo "UPDATED_BY=runner"
    } > "$STATE_FILE"
    _render_handoff_status "$_new"
}

# HANDOFF's STATUS line is a RENDERING of authoritative state, never its source.
_render_handoff_status() {
    [ -f "$HANDOFF" ] || return 0
    if grep -q '^STATUS:' "$HANDOFF" 2>/dev/null; then
        sed -i "s/^STATUS:.*/STATUS: $1/" "$HANDOFF"
    else
        printf 'STATUS: %s\n' "$1" | cat - "$HANDOFF" > "$HANDOFF.tmp" && mv "$HANDOFF.tmp" "$HANDOFF"
    fi
}

# STAGE 2 of the migration: seed from the existing HANDOFF status, ONCE, only
# when authoritative state does not yet exist. An install upgrading from v3
# has a live STATUS in HANDOFF and must keep running.
if [ ! -f "$STATE_FILE" ]; then
    _seed=$( { grep -m1 '^STATUS:' "$HANDOFF" 2>/dev/null | awk '{print $2}'; } || true )
    case "$_seed" in
        READY|BLOCKED|NEEDS_HUMAN|FATAL|COMPLETE) : ;;
        *) _seed="UNKNOWN" ;;
    esac
    _runner_transition "$_seed" "migration" "seeded_from_handoff"
    echo "authoritative state seeded from HANDOFF: STATUS=$_seed (one-time)" | tee -a "$LOG_FILE"
fi

STATUS=$(_state_get STATUS)
[ -z "$STATUS" ] && STATUS="UNKNOWN"
# The HANDOFF line is re-rendered every tick, so a hand edit is visibly
# reverted rather than silently ignored.
_render_handoff_status "$STATUS"
echo "  STATUS=$STATUS (authoritative: .simpleloop/state)" | tee -a "$LOG_FILE"

# --- Halt dispatch ---
# NEEDS_HUMAN, FATAL, COMPLETE all exit 0 without invoking claude.
# UNKNOWN falls through to the active-dispatch placeholder; Task 9
# will decide whether to halt or escalate it.
case "$STATUS" in
    NEEDS_HUMAN|FATAL|COMPLETE)
        echo "Halt status detected: $STATUS. Skipping this tick." | tee -a "$LOG_FILE"
        exit 0
        ;;
esac

# --- Startup-tick Done-when sweep (spec Decision 18) ---
# Runs once per installation (marker: .simpleloop/sweep_done) to detect
# tracker drift on the first tick: open `- [ ]` tasks in WORKPLAN.md
# whose optional `Check:` command already passes — i.e. the work was
# done outside the loop and the box was never ticked. Trigger: 2026-05-08
# sparkforge dogfood found 8 of 10 Stage 2b boxes shipped-but-unticked
# and a naive autonomous loop would have wasted ticks "implementing"
# already-shipped work. WORKPLAN format: an optional line after a task,
# indented by two spaces, of the form `  Check: <bash command>`. The
# command is run via `timeout 30 bash -c ...` with cwd=PROJECT_DIR; an
# exit code of 0 means "the work appears done, please reconcile".
# Re-run on demand via SIMPLELOOP_FORCE_SWEEP=1 or by deleting the
# marker. Skip silently on halt states or missing WORKPLAN.
SWEEP_MARKER="$PROJECT_DIR/.simpleloop/sweep_done"
# NOTE: "has the loop run before?" is deliberately NOT the signal for whether
# progress adoption already happened. An install upgrading FROM contract v2
# has run many times and has no progress file, and must still adopt. Adoption
# is gated on its own marker (.simpleloop/progress_adopted) instead.
case "$STATUS" in
    READY|BLOCKED)
        if [ ! -f "$SWEEP_MARKER" ] || [ "${SIMPLELOOP_FORCE_SWEEP:-0}" = "1" ]; then
            if [ -f "$WORKPLAN" ]; then
                echo "Running startup-tick Done-when sweep..." | tee -a "$LOG_FILE"
                drift_lines=()
                current_task=""
                while IFS= read -r line; do
                    if [[ "$line" =~ ^-\ \[\ \]\ (Task[^.:]*) ]]; then
                        current_task="${BASH_REMATCH[1]}"
                    elif [[ "$line" =~ ^[[:space:]]+Check:[[:space:]]*(.+)$ ]] && [ -n "$current_task" ]; then
                        check_cmd="${BASH_REMATCH[1]}"
                        if timeout 30 bash -c "$check_cmd" >/dev/null 2>&1; then
                            drift_lines+=("- ${current_task}: \`${check_cmd}\` exited 0")
                            echo "  drift: ${current_task} — check passed: ${check_cmd}" | tee -a "$LOG_FILE"
                        fi
                        current_task=""
                    elif [[ "$line" =~ ^- ]]; then
                        # Any other top-level list item ends the previous task block.
                        current_task=""
                    fi
                done < "$WORKPLAN"

                if [ "${#drift_lines[@]}" -gt 0 ]; then
                    _runner_transition "NEEDS_HUMAN" "halt" "sweep_drift"
                    {
                        echo ""
                        echo "## Tracker drift detected ($(date '+%Y-%m-%d %H:%M:%S'))"
                        echo ""
                        echo "The startup-tick sweep found that the following open \`- [ ]\` tasks"
                        echo "in WORKPLAN.md have \`Check:\` commands that pass without the loop"
                        echo "having done any work. Reconcile before resuming:"
                        echo ""
                        printf '%s\n' "${drift_lines[@]}"
                        echo ""
                        echo "Reconcile the drift: record the task closed in runner"
                        echo "progress, or remove the \`Check:\` line if it was"
                        echo "over-eager. (Do NOT tick the WORKPLAN box - WORKPLAN is"
                        echo "the specification and is immutable; ticking it changes"
                        echo "SPEC_ID and invalidates any standing review.) Then delete"
                        echo "\`.simpleloop/sweep_done\` or set \`SIMPLELOOP_FORCE_SWEEP=1\`"
                        echo "to re-verify, and resume with:"
                        echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
                    } >> "$HANDOFF"
                    touch "$SWEEP_MARKER"
                    echo "Tracker drift detected. STATUS rewritten to NEEDS_HUMAN. ${#drift_lines[@]} task(s) flagged." | tee -a "$LOG_FILE"
                    exit 0
                fi
                touch "$SWEEP_MARKER"
                echo "Sweep complete: no drift detected." | tee -a "$LOG_FILE"
            fi
        fi
        ;;
esac

# --- Cross-tracker citation rot check (spec Decision 20) ---
# Verifies that opt-in `Cites: <path>[#<task-id>]` lines under WORKPLAN
# tasks point at live work, not at archived plans or completed tasks.
# Four rot modes (first match wins): missing-file, file-archived,
# task-id-missing, task-already-closed. Runs once at install (marker:
# .simpleloop/cites_checked_once; force re-run via
# SIMPLELOOP_FORCE_CITES=1) and periodically thereafter (every
# SIMPLELOOP_CITES_EVERY ticks, default 10; counter:
# .simpleloop/cites_check_count; 0 disables periodic but startup-once
# still runs). On rot: STATUS=NEEDS_HUMAN, drift table appended to
# HANDOFF, exit 0 (skip-style, no fail-count bump). Trigger:
# 2026-05-10 user feedback re sparkforge 18i/18j/18k surviving as
# fake blockers across 2-3 sessions despite supersession.
CITES_MARKER="$PROJECT_DIR/.simpleloop/cites_checked_once"
CITES_COUNT_FILE="$PROJECT_DIR/.simpleloop/cites_check_count"
CITES_EVERY="${SIMPLELOOP_CITES_EVERY:-10}"
[[ "$CITES_EVERY" =~ ^[0-9]+$ ]] || CITES_EVERY=10
case "$STATUS" in
    READY|BLOCKED)
        run_cites_check=0
        if [ ! -f "$CITES_MARKER" ] || [ "${SIMPLELOOP_FORCE_CITES:-0}" = "1" ]; then
            run_cites_check=1
        elif [ "$CITES_EVERY" -gt 0 ]; then
            CCOUNT=$(cat "$CITES_COUNT_FILE" 2>/dev/null || echo 0)
            [[ "$CCOUNT" =~ ^[0-9]+$ ]] || CCOUNT=0
            CCOUNT=$((CCOUNT + 1))
            if [ "$CCOUNT" -ge "$CITES_EVERY" ]; then
                run_cites_check=1
                mkdir -p "$(dirname "$CITES_COUNT_FILE")"
                echo "0" > "$CITES_COUNT_FILE"
            else
                mkdir -p "$(dirname "$CITES_COUNT_FILE")"
                echo "$CCOUNT" > "$CITES_COUNT_FILE"
            fi
        fi

        if [ "$run_cites_check" -eq 1 ] && [ -f "$WORKPLAN" ]; then
            echo "Running cross-tracker citation rot check..." | tee -a "$LOG_FILE"
            rot_lines=()
            current_task=""
            while IFS= read -r line; do
                if [[ "$line" =~ ^-\ \[\ \]\ (Task[^.:]*) ]]; then
                    current_task="${BASH_REMATCH[1]}"
                elif [[ "$line" =~ ^[[:space:]]+Cites:[[:space:]]*(.+)$ ]] && [ -n "$current_task" ]; then
                    cite_raw="${BASH_REMATCH[1]}"
                    cite_path="${cite_raw%%#*}"
                    cite_path="${cite_path/#\~/$HOME}"
                    cite_tid=""
                    if [[ "$cite_raw" == *"#"* ]]; then
                        cite_tid="${cite_raw#*#}"
                    fi
                    rot=""
                    if [ ! -f "$cite_path" ]; then
                        rot="missing-file"
                    elif head -20 "$cite_path" 2>/dev/null | grep -qE '^> \*\*ARCHIVED [0-9]{4}-[0-9]{2}-[0-9]{2}\b'; then
                        rot="file-archived"
                    elif [ -n "$cite_tid" ] && ! grep -qF "$cite_tid" "$cite_path"; then
                        rot="task-id-missing"
                    elif [ -n "$cite_tid" ] && grep -E "^- \[x\].*\b${cite_tid}\b" "$cite_path" >/dev/null 2>&1; then
                        rot="task-already-closed"
                    fi
                    if [ -n "$rot" ]; then
                        rot_lines+=("| ${current_task} | \`${cite_raw}\` | ${rot} |")
                        echo "  rot: ${current_task} -> ${cite_raw} (${rot})" | tee -a "$LOG_FILE"
                    fi
                elif [[ "$line" =~ ^- ]]; then
                    current_task=""
                fi
            done < "$WORKPLAN"

            if [ "${#rot_lines[@]}" -gt 0 ]; then
                _runner_transition "NEEDS_HUMAN" "halt" "cites_rot"
                {
                    echo ""
                    echo "## Cross-tracker citation rot detected ($(date '+%Y-%m-%d %H:%M:%S'))"
                    echo ""
                    echo "The following \`Cites:\` dependencies are no longer live:"
                    echo ""
                    echo "| WORKPLAN task | Cites | Rot reason |"
                    echo "|---------------|-------|------------|"
                    printf '%s\n' "${rot_lines[@]}"
                    echo ""
                    echo "Reconcile (close the task, retarget the citation, or remove"
                    echo "the \`Cites:\` line) and reset STATUS to READY. Re-run the"
                    echo "check ahead of schedule with \`SIMPLELOOP_FORCE_CITES=1\` for"
                    echo "the next tick."
                } >> "$HANDOFF"
                mkdir -p "$(dirname "$CITES_MARKER")"
                touch "$CITES_MARKER"
                echo "Citation rot detected. STATUS rewritten to NEEDS_HUMAN. ${#rot_lines[@]} cite(s) flagged." | tee -a "$LOG_FILE"
                exit 0
            fi
            mkdir -p "$(dirname "$CITES_MARKER")"
            touch "$CITES_MARKER"
            echo "Cites check: no rot detected." | tee -a "$LOG_FILE"
        fi
        ;;
esac

# --- Self-regulating skip (NEXT_TICK_AFTER, spec Decision 17) ---
# Agents may write `NEXT_TICK_AFTER: <epoch-seconds>` anywhere in
# HANDOFF.md to request a longer wait than the cron interval (long
# compile, awaiting external IO, "check back in 30 min"). Cron is the
# floor: agents can request *longer* waits, never shorter. Absent or
# unparseable field falls through to v1 behaviour. The skip path does
# NOT bump fail-count or stagnation-count — it is a deliberate quiet.
NEXT_TICK_AFTER=$(grep -m1 '^NEXT_TICK_AFTER:' "$HANDOFF" 2>/dev/null | awk '{print $2}' || true)
if [[ "$NEXT_TICK_AFTER" =~ ^[0-9]+$ ]]; then
    NOW=$(date +%s)
    if [ "$NOW" -lt "$NEXT_TICK_AFTER" ]; then
        WAIT_TS=$(date -d "@$NEXT_TICK_AFTER" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$NEXT_TICK_AFTER")
        echo "Skipping: agent requested wait until $WAIT_TS" | tee -a "$LOG_FILE"
        exit 0
    fi
fi

# --- Context.md truncation (spec 2026-05-11 token-optimisation §1) ---
# context.md grows unboundedly across an overnight run; every tick
# re-uploads it as input to claude. Without bounding, the token cost
# per tick rises monotonically with session length. Strategy:
# size-triggered archive of older entries on a per-tick basis.
#
# SIMPLELOOP_CONTEXT_MAX_CHARS=40000 is the default ceiling (~10-12k
# tokens). When context.md exceeds the threshold, find the line at or
# after (file_size - threshold), snap forward to the nearest bullet
# (`^- `) within 30 lines if one exists (preserves entry coherence),
# archive everything before that line to
# .simpleloop/context-archive/YYYY-MM-DD-HHMM.md, and replace the
# archived portion with a one-line pointer the agents can see and
# follow when they need pre-truncation history.
#
# Setting SIMPLELOOP_CONTEXT_MAX_CHARS=0 disables truncation
# entirely (useful for short test runs).
#
# Why char-count and not entry-count: entries are free-form,
# entry boundaries are not authoritatively marked, char-count is
# deterministic via `stat -c%s`. Why snap to a bullet boundary:
# context.md's "Decisions made during the loop" section uses bullet
# entries, so a bullet boundary preserves entry integrity in the
# common case. If no bullet is within reach, the line boundary
# already preserves line integrity (no half-cut lines).
CONTEXT_MD="$PROJECT_DIR/context.md"
CONTEXT_MAX_CHARS="${SIMPLELOOP_CONTEXT_MAX_CHARS:-40000}"
[[ "$CONTEXT_MAX_CHARS" =~ ^[0-9]+$ ]] || CONTEXT_MAX_CHARS=40000
if [ -f "$CONTEXT_MD" ] && [ "$CONTEXT_MAX_CHARS" -gt 0 ]; then
    CONTEXT_SIZE=$(stat -c%s "$CONTEXT_MD" 2>/dev/null || echo 0)
    if [ "$CONTEXT_SIZE" -gt "$CONTEXT_MAX_CHARS" ]; then
        # Reserve 500 bytes of headroom for the inserted pointer line +
        # blank line. Without this, the post-truncation file size is
        # threshold + pointer_size, which immediately re-triggers
        # truncation on the next tick. 500 bytes is generous against
        # the ~150-byte pointer line and the value is small relative
        # to the 40000-default ceiling.
        CUT_BYTE=$((CONTEXT_SIZE - CONTEXT_MAX_CHARS + 500))
        SPLIT_LINE=$(awk -v cp="$CUT_BYTE" '
            { if (running >= cp) { print NR; exit } running += length($0) + 1 }
        ' "$CONTEXT_MD")
        if [ -n "$SPLIT_LINE" ] && [ "$SPLIT_LINE" -gt 1 ]; then
            # Snap forward to the next bullet line within 30 lines, if any.
            SNAP=$(awk -v sl="$SPLIT_LINE" '
                NR >= sl && NR <= sl + 30 && /^- / { print NR; exit }
            ' "$CONTEXT_MD")
            [ -n "$SNAP" ] && SPLIT_LINE="$SNAP"

            ARCHIVE_DIR="$PROJECT_DIR/.simpleloop/context-archive"
            mkdir -p "$ARCHIVE_DIR"
            ARCHIVE_NAME="$(date '+%Y-%m-%d-%H%M').md"
            ARCHIVE_FILE="$ARCHIVE_DIR/$ARCHIVE_NAME"
            # If the per-minute archive already exists (e.g. two ticks
            # in the same minute somehow), append a suffix to avoid
            # silently overwriting prior archive content.
            SUFFIX=2
            while [ -f "$ARCHIVE_FILE" ]; do
                ARCHIVE_FILE="$ARCHIVE_DIR/$(date '+%Y-%m-%d-%H%M')-${SUFFIX}.md"
                SUFFIX=$((SUFFIX + 1))
            done

            head -n $((SPLIT_LINE - 1)) "$CONTEXT_MD" > "$ARCHIVE_FILE"
            TAIL_TMP="$CONTEXT_MD.simpleloop-tail.$$"
            tail -n +"$SPLIT_LINE" "$CONTEXT_MD" > "$TAIL_TMP"
            {
                echo "*(Earlier context archived to \`.simpleloop/context-archive/$(basename "$ARCHIVE_FILE")\` on $(date '+%Y-%m-%d %H:%M'). \`cat\` it directly if you need pre-truncation history.)*"
                echo ""
                cat "$TAIL_TMP"
            } > "$CONTEXT_MD"
            rm -f "$TAIL_TMP"
            echo "Context truncated: archived $((SPLIT_LINE - 1)) line(s) to $(basename "$ARCHIVE_FILE") (was $CONTEXT_SIZE chars, threshold $CONTEXT_MAX_CHARS)." | tee -a "$LOG_FILE"
        fi
    fi
fi

# --- SIMPLELOOP_PROFILE resolver (v2 Stage 1 Task 1) ---
# Expands SIMPLELOOP_PROFILE into the four pillar toggles, then logs
# them loudly every tick. Explicit per-toggle env vars win over the
# profile preset (same first-non-empty-wins idiom as per-mode model
# selection above). Absent/empty -> balanced (the documented safe
# default; spec Decision 5 safe-default review). An UNKNOWN profile
# fails LOUD with exit 2 (the orchestrator's operator-misconfiguration
# code, same as a missing PROJECT_DIR/prompt) BEFORE any claude
# invocation: per .claude/rules/safe-defaults.md the worst silent
# failure here is a typo'd profile silently degrading the quality
# floor, so it must be loud, not a silent fallback. Toggle CONSUMERS
# arrive in Stages 2-4; Stage 1 only resolves, exports, and logs.
# Spec: docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md
# (Decisions 4-5). Toggle table: README "Speed profiles".
PROFILE="${SIMPLELOOP_PROFILE:-balanced}"
case "$PROFILE" in
    thorough) _p_gate=0 _p_batch=0 _p_terse=0 _p_overseer=frequent ;;
    balanced) _p_gate=0 _p_batch=0 _p_terse=1 _p_overseer=periodic ;;
    fast)     _p_gate=0 _p_batch=1 _p_terse=1 _p_overseer=rare ;;
    max)      _p_gate=1 _p_batch=1 _p_terse=1 _p_overseer=rare ;;
    *)
        echo "Error: unknown SIMPLELOOP_PROFILE='$PROFILE'." >&2
        echo "Valid profiles: thorough, balanced, fast, max. Refusing to dispatch — a wrong profile would silently change the quality floor (safe-defaults.md)." >&2
        exit 2
        ;;
esac
# Per-toggle override wins (empty string counts as unset, per :- ).
SIMPLELOOP_GATE_RELAX="${SIMPLELOOP_GATE_RELAX:-$_p_gate}"
SIMPLELOOP_SUPERVISOR_BATCH="${SIMPLELOOP_SUPERVISOR_BATCH:-$_p_batch}"
SIMPLELOOP_TERSE="${SIMPLELOOP_TERSE:-$_p_terse}"
SIMPLELOOP_OVERSEER_CADENCE="${SIMPLELOOP_OVERSEER_CADENCE:-$_p_overseer}"
export SIMPLELOOP_GATE_RELAX SIMPLELOOP_SUPERVISOR_BATCH \
       SIMPLELOOP_TERSE SIMPLELOOP_OVERSEER_CADENCE
echo "profile=$PROFILE" | tee -a "$LOG_FILE"
echo "profile_toggles=GATE_RELAX=$SIMPLELOOP_GATE_RELAX SUPERVISOR_BATCH=$SIMPLELOOP_SUPERVISOR_BATCH TERSE=$SIMPLELOOP_TERSE OVERSEER_CADENCE=$SIMPLELOOP_OVERSEER_CADENCE" | tee -a "$LOG_FILE"

# --- Experiment arm selector (manual A/B, no auto-classification) ---
# Exists so an experiment's two arms differ on ONE named axis and on nothing
# else. Three env vars set by hand across two long unattended runs is how arms
# drift on a dimension nobody recorded, and a comparison that differs on an
# unrecorded dimension is not a comparison.
#
#   A  one strong worker + deterministic gates. No independent verification:
#      BLOCKED routes to the CONTINUITY supervisor, which accepts on the
#      recorded gate verdict and cited evidence (the pre-v5 topology).
#   B  builder -> deterministic gate -> fresh ISOLATED adversarial verifier
#      -> repair if required -> fresh verifier. Bounded at 2 repair cycles.
#
# Unset means "no arm declared" and changes nothing - the ordinary defaults
# apply, which are B-shaped. Selecting an arm makes the choice explicit and
# RECORDED; it does not invent behaviour that was not already reachable.
# Per-variable overrides still win, on the profile resolver's idiom, so an
# arm is a documented preset and never a lock.
ARM="${SIMPLELOOP_ARM:-}"
case "$ARM" in
    ''|A|B) ;;
    *)
        echo "Error: SIMPLELOOP_ARM='$ARM' is not A or B." >&2
        echo "A = worker + deterministic gates, no independent verification." >&2
        echo "B = builder -> gate -> fresh isolated verifier -> bounded repair." >&2
        echo "Unset it to run the ordinary defaults. Refusing to dispatch - a typo'd arm would silently run the wrong topology for a whole night." >&2
        exit 2 ;;
esac
case "$ARM" in
    A)  SIMPLELOOP_VERIFIER="${SIMPLELOOP_VERIFIER:-0}" ;;
    B)  SIMPLELOOP_VERIFIER="${SIMPLELOOP_VERIFIER:-1}"
        SIMPLELOOP_VERIFIER_WORKSPACE="${SIMPLELOOP_VERIFIER_WORKSPACE:-1}"
        SIMPLELOOP_MAX_REPAIR_CYCLES="${SIMPLELOOP_MAX_REPAIR_CYCLES:-2}" ;;
esac
export SIMPLELOOP_VERIFIER SIMPLELOOP_VERIFIER_WORKSPACE SIMPLELOOP_MAX_REPAIR_CYCLES
ARM_LOG_FILE="$PROJECT_DIR/.simpleloop/arm_log"
mkdir -p "$(dirname "$ARM_LOG_FILE")"
# APPEND-ONLY, one line per tick. The evidence packet reports the DISTINCT
# arms seen across a run: an arm that changed mid-run is detected and stated
# rather than prevented, because a mid-run reconfiguration can be legitimate
# and halting on it would brick a recoverable night.
printf 'ARM=%s VERIFIER=%s VERIFIER_WORKSPACE=%s MAX_REPAIR_CYCLES=%s PROFILE=%s AT=%s\n' \
    "${ARM:-unset}" "${SIMPLELOOP_VERIFIER:-1}" "${SIMPLELOOP_VERIFIER_WORKSPACE:-1}" \
    "${SIMPLELOOP_MAX_REPAIR_CYCLES:-2}" "$PROFILE" "$(date '+%Y-%m-%dT%H:%M:%S%z')" \
    >> "$ARM_LOG_FILE"
echo "arm=${ARM:-unset} verifier=${SIMPLELOOP_VERIFIER:-1} workspace=${SIMPLELOOP_VERIFIER_WORKSPACE:-1} repair_cycles=${SIMPLELOOP_MAX_REPAIR_CYCLES:-2}" | tee -a "$LOG_FILE"

# --- Gate REQUIREMENT policy (contract v5) ---
# Validated here, beside the profile resolver, so an unknown value is loud
# on the first tick rather than at the moment it would silently weaken a
# completion claim. Same disposition as an unknown profile: exit 2.
#
#   auto      (default) a discoverable gate means one is required. See the
#             stickiness rule in the gate block: once a project has HAD a
#             gate, its later absence is UNAVAILABLE, never NOT_REQUIRED.
#   required  a gate must exist and pass. No gate -> UNAVAILABLE -> no
#             completion. For projects that must never complete ungated.
#   none      this project deliberately has no deterministic gate. It may
#             complete, and the record says NOT_REQUIRED - a policy claim,
#             never an observation about a run that did not happen.
GATE_REQUIREMENT_CFG="${SIMPLELOOP_GATE_REQUIREMENT:-auto}"
case "$GATE_REQUIREMENT_CFG" in
    auto|required|none) ;;
    *)
        echo "Error: SIMPLELOOP_GATE_REQUIREMENT='$GATE_REQUIREMENT_CFG' is not one of auto|required|none." >&2
        exit 2 ;;
esac

# --- Active dispatch ---
# READY -> coder, BLOCKED -> supervisor. Anything else (including
# UNKNOWN from an unparseable STATUS) halts here without invoking
# claude. Do not write FATAL — that is reserved for three-strikes
# failures handled in Task 10.
#
# BLOCKED splits two jobs that were previously one agent (contract v5):
#
#   supervisor  CONTINUITY. Coder blockers, ambiguity inside already
#               authorised scope, choosing between bounded alternatives,
#               escalation. May read context.md - that shared narrative
#               is what makes it useful for unblocking.
#   verifier    ADVERSARIAL ACCEPTANCE. Fresh context, runner-built
#               evidence packet, no builder rationale. Tries to reject.
#
# Routing is on the coder's explicit `REVIEW_REQUEST:` line, recorded by
# the runner into .simpleloop/review/request. Absent (a legacy install,
# a stuck-coder blocker, a hand-set BLOCKED) it falls back to the
# supervisor - the pre-v5 behaviour, so nothing that worked stops working.
REVIEW_DIR="$PROJECT_DIR/.simpleloop/review"
REVIEW_REQUEST_FILE="$REVIEW_DIR/request"
GATE_OUT_FILE="$REVIEW_DIR/gate.out"
GATE_STICKY_FILE="$PROJECT_DIR/.simpleloop/gate_requirement"
case "$STATUS" in
    READY)
        MODE="coding-agent"
        PROMPT_FILE="$PROMPTS_DIR/coding-agent.md"
        ;;
    BLOCKED)
        _rq_kind=$( { grep -m1 '^KIND=' "$REVIEW_REQUEST_FILE" 2>/dev/null | cut -d= -f2; } || true )
        if [ "${SIMPLELOOP_VERIFIER:-1}" = "1" ] && [ "$_rq_kind" = "review" ] && [ -f "$PROMPTS_DIR/verifier.md" ]; then
            MODE="verifier"
            PROMPT_FILE="$PROMPTS_DIR/verifier.md"
        else
            MODE="supervisor"
            PROMPT_FILE="$PROMPTS_DIR/supervisor.md"
        fi
        ;;
    *)
        echo "Unparseable STATUS=$STATUS. Halting tick." | tee -a "$LOG_FILE"
        exit 0
        ;;
esac

# Both BLOCKED roles consume the deterministic gate and may record a
# review outcome; only one of them is the acceptance authority.
case "$MODE" in
    supervisor|verifier) IS_REVIEWER=1 ;;
    *)                   IS_REVIEWER=0 ;;
esac

# --- Dispatch proposal protocol (contract v7 — docs/PROPOSAL-PROTOCOL.md) ---
# Everything the runner ACTS ON now arrives through a file the agent writes,
# never through its prose. Three production defects in one day came from
# reading conversational output as a machine interface:
#
#   the permission environment was not the assumed environment;
#   the JSON envelope was not the assumed envelope;
#   `--print` returns the FINAL assistant message, so a `VERDICT:` line stated
#   before a tool call simply does not exist as far as the runner is concerned.
#
# The last one is the reason this is a file and not a better regex. A
# supervisor did correct work, said so, and the tick recorded nothing: no task
# could close and one arm of an A/B experiment could not record acceptance at
# all. Prose placement is not a protocol - "put the line last" is an
# instruction the model may follow, and a protocol is something it cannot
# accidentally satisfy or accidentally miss.
#
# The proposal is still UNTRUSTED agent input. It is a structured way to make a
# claim, not a way to make it true; every consequential transition is still
# checked against the spec/candidate/generation/policy/gate/review invariants.
DISPATCH_ID="${TIMESTAMP}-${MODE}-$$-${RANDOM}${RANDOM}"
DISPATCH_DIR="$PROJECT_DIR/.simpleloop/dispatch"
mkdir -p "$DISPATCH_DIR"
# Outside candidate identity by construction: .simpleloop/ is gitignored, so a
# proposal can never become part of the thing under review. The verifier's path
# is overridden to sit inside its isolated workspace, so writing a proposal
# never requires it to reach into the project it is not supposed to see.
PROPOSAL_FILE="$DISPATCH_DIR/$DISPATCH_ID.proposal"
PROPOSAL_ACCEPTED=0
PROPOSAL_TYPE=""
PROPOSAL_VERDICT=""
PROPOSAL_TASK=""
PROPOSAL_SUMMARY=""
PROPOSAL_REFUSAL=""

# Legal proposal types per role. A verdict from a coder, or a review_request
# from a verifier, is a wrong-role proposal and is refused.
case "$MODE" in
    # `noop` is legal for every role and means "this dispatch reached no
    # decision". Without it the protocol would force a reviewer that could not
    # decide to invent a verdict, which is the false-green pressure the rest of
    # this system exists to remove. A noop proposes nothing and transitions
    # nothing; it is still a proposal, so silence remains a protocol violation.
    coding-agent) PROPOSAL_LEGAL_TYPES="review_request blocker in_progress noop"
                  PROPOSAL_LEGAL_VERDICTS="" ;;
    supervisor)   PROPOSAL_LEGAL_TYPES="verdict noop"
                  PROPOSAL_LEGAL_VERDICTS="APPROVE REJECT UNBLOCK ESCALATE-NEEDS-HUMAN" ;;
    verifier)     PROPOSAL_LEGAL_TYPES="verdict noop"
                  PROPOSAL_LEGAL_VERDICTS="APPROVE MATERIAL_DEFECTS" ;;
    *)            PROPOSAL_LEGAL_TYPES=""
                  PROPOSAL_LEGAL_VERDICTS="" ;;
esac

# The instruction the agent receives. Deliberately terse and mechanical: it
# describes a file format, not a style.
_proposal_instruction() {
    local _path="$1"
    # The three machine tokens are space-delimited and appear ONLY here, never
    # in a prompt template. An earlier version told the agent the path inside a
    # sentence; the path then ended in the sentence's full stop, and a
    # placeholder `DISPATCH_ID=` in the system prompt matched before the real
    # one. Both are the same lesson as the rest of this contract: if something
    # is meant to be parsed, give it an unambiguous token.
    printf '%s' "PROPOSAL_PATH=$_path PROPOSAL_DISPATCH_ID=$DISPATCH_ID PROPOSAL_ROLE=$MODE
MACHINE PROTOCOL — REQUIRED. Before you finish, write your structured proposal to the file named by PROPOSAL_PATH above. That file is the ONLY thing the orchestrator reads from you: your prose is narrative and is never parsed, so a decision stated only in conversation does not exist. Write it exactly once, as plain KEY=VALUE lines and nothing else. Required keys: PROPOSAL_PROTOCOL=1, DISPATCH_ID=$DISPATCH_ID, ROLE=$MODE, TYPE=<one of: ${PROPOSAL_LEGAL_TYPES// /, }>, SUMMARY=<one line, no newlines>.$(
        case "$MODE" in
            supervisor) printf '%s' " Also required: VERDICT=<one of: APPROVE, REJECT, UNBLOCK, ESCALATE-NEEDS-HUMAN>. When VERDICT=APPROVE and a task is complete, add COMPLETED_TASK=<the task line's text, enough to match it uniquely>." ;;
            verifier)   printf '%s' " Also required: VERDICT=<one of: APPROVE, MATERIAL_DEFECTS>. When VERDICT=MATERIAL_DEFECTS, put your concrete findings in SUMMARY and in your narrative." ;;
            coding-agent) printf '%s' " Use TYPE=review_request when the task is finished and committed, TYPE=blocker when you are stuck and have written candidate solutions, TYPE=in_progress when the task is genuinely unfinished. A missing proposal halts the loop." ;;
        esac
    )"
}

if [ ! -f "$PROMPT_FILE" ]; then
    echo "Error: prompt file $PROMPT_FILE missing. Run simpleloop-setup.sh." >&2
    exit 2
fi

echo "Running mode: $MODE" | tee -a "$LOG_FILE"

# Identity is resolved BEFORE the deterministic gate, so the gate can record
# WHICH candidate it measured. A gate verdict with no candidate binding is a
# green light that outlives the thing it was green about.
SIMPLELOOP_USAGE_DIR="${SIMPLELOOP_USAGE_DIR:-$HOME/.simpleloop/usage}"

# --- Specification authority + runner-owned progress (contract v3) ---
# Contract: docs/SPEC-AUTHORITY.md
#
# Restores the original SimpleLoop doctrine: WORKPLAN.md is HUMAN-OWNED
# SPECIFICATION and agents do not write it. Execution progress moves to
# runner-owned state, because progress living in the specification file is
# what forced WORKPLAN out of CANDIDATE_ID in contract v2 and left the
# known gap (a human editing acceptance criteria did not invalidate a
# standing review).
#
#   WORKPLAN.md      -> SPEC_ID              (what success means)
#   implementation   -> CANDIDATE_ID         (what was built)
#   progress         -> .simpleloop/progress (runner-owned execution state)
#
# WORKPLAN stays OUT of CANDIDATE_ID on purpose: SPEC_ID owns that
# dimension, and one file participating in two identities for two reasons
# is exactly the confusion this split removes.
SPEC_FILE="$WORKPLAN"
PROGRESS_FILE="$PROJECT_DIR/.simpleloop/progress"
SPEC_GEN_FILE="$PROJECT_DIR/.simpleloop/spec_generation"
SPEC_LAST_ID_FILE="$PROJECT_DIR/.simpleloop/spec_last_id"

# SPEC_ID: the blob OID of the exact WORKPLAN bytes. MEASURED: `hash-object`
# without -w does NOT write to the object database and works on an
# uncommitted, untracked file, so the specification needs no commit to have
# an identity. rc 1 (never a fallback) when it cannot be determined.
_spec_id() {
    [ -f "$SPEC_FILE" ] || return 1
    git -C "$PROJECT_DIR" hash-object "$SPEC_FILE" 2>/dev/null || return 1
}

# Stable per-task key: the task text with the checkbox stripped. A key must
# survive a completion flip, so it is derived from the REQUIREMENT, never
# from the box state or the line number.
_task_key() {
    printf '%s' "$1" | sed 's/^- \[[ xX]\][[:space:]]*//' | sha1sum | cut -d' ' -f1
}

SPEC_ID=$(_spec_id || true)

# SPEC_GENERATION. Bumps whenever an OBSERVED SPEC_ID differs from the last
# observed one. NOTE THE ASYMMETRY WITH CANDIDATE_GENERATION, and it is a
# real limit rather than an oversight: the loop OWNS the writer turn for the
# candidate, so that counter closes A->B->A by construction. The spec's
# writer is the HUMAN, editing asynchronously between ticks, and the loop
# has no hook on that event - so this counter is sampled, and a human
# A->B->A entirely between two ticks is not observed. That residual is only
# reachable when NOTHING was built against the intermediate spec, because
# any work needs a coder tick and a coder tick bumps CANDIDATE_GENERATION
# independently. Documented in the contract, not hidden.
SPEC_GENERATION=$(cat "$SPEC_GEN_FILE" 2>/dev/null || true)
[[ "$SPEC_GENERATION" =~ ^[0-9]+$ ]] || SPEC_GENERATION=0
if [ -n "$SPEC_ID" ]; then
    _spec_last=$(cat "$SPEC_LAST_ID_FILE" 2>/dev/null || true)
    if [ -n "$_spec_last" ] && [ "$_spec_last" != "$SPEC_ID" ]; then
        SPEC_GENERATION=$((SPEC_GENERATION + 1))
        echo "spec generation -> $SPEC_GENERATION (WORKPLAN changed: ${_spec_last:0:12} -> ${SPEC_ID:0:12})" | tee -a "$LOG_FILE"
    fi
    mkdir -p "$(dirname "$SPEC_GEN_FILE")"
    echo "$SPEC_GENERATION" > "$SPEC_GEN_FILE"
    echo "$SPEC_ID" > "$SPEC_LAST_ID_FILE"
fi

# --- One-time adoption of historical checkbox state ---
# Existing WORKPLANs carry [x] boxes written by past supervisors. Ignoring
# them would make finished tasks look open and risk re-executing them, so
# they are ADOPTED ONCE as initial runner progress - explicitly, recorded,
# and never written back.
#
# IDEMPOTENCE AND FAIL-CLOSED. The progress file IS the adoption marker, so
# the marker cannot be separated from the data it guards. If progress is
# missing but the loop has demonstrably run before (the first-tick sweep
# marker exists), adoption already happened and the file was LOST - re-
# seeding then would silently resurrect stale completion state and overwrite
# newer runner progress. That case halts instead of guessing.
PROGRESS_ADOPTED_MARKER="$PROJECT_DIR/.simpleloop/progress_adopted"
if [ ! -f "$PROGRESS_FILE" ]; then
    if [ -f "$PROGRESS_ADOPTED_MARKER" ]; then
        {
            echo ""
            echo "## ⚠ PROGRESS STATE MISSING ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
            echo ""
            echo "\`.simpleloop/progress\` is absent, but adoption has already"
            echo "happened (\`.simpleloop/progress_adopted\` exists). Runner-owned"
            echo "progress is authoritative for task completion, so it cannot be rebuilt"
            echo "from WORKPLAN checkboxes without risking the resurrection of"
            echo "stale state and the loss of newer progress."
            echo ""
            echo "Adoption is a ONE-TIME compatibility operation and this is not"
            echo "the first run. Restore \`.simpleloop/progress\` from backup, or"
            echo "if you are certain the WORKPLAN boxes are current, delete"
            echo "\`.simpleloop/progress_adopted\` to authorise a fresh adoption."
            echo "Then resume with:"
            echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
            echo "Contract: docs/SPEC-AUTHORITY.md"
        } >> "$HANDOFF"
        _runner_transition "NEEDS_HUMAN" "halt" "permission_mode_refused"
        echo "PROGRESS STATE MISSING after a prior run; refusing to re-seed. STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
        exit 0
    fi
    mkdir -p "$(dirname "$PROGRESS_FILE")"
    {
        echo "# Runner-owned execution progress. AUTHORITATIVE for task completion."
        echo "# WORKPLAN.md is the specification and is never written by SimpleLoop."
        echo "SEED_SOURCE=WORKPLAN"
        echo "SEED_SPEC_ID=${SPEC_ID:-unknown}"
        echo "SEED_ADOPTED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z')"
    } > "$PROGRESS_FILE"
    _seeded=0
    if [ -f "$SPEC_FILE" ]; then
        while IFS= read -r _line || [ -n "$_line" ]; do
            case "$_line" in
                '- ['[xX]']'*) echo "DONE=$(_task_key "$_line")" >> "$PROGRESS_FILE"; _seeded=$((_seeded + 1)) ;;
            esac
        done < "$SPEC_FILE"
    fi
    {
        echo "ADOPTED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z')"
        echo "ADOPTED_SPEC_ID=${SPEC_ID:-unknown}"
        echo "SEEDED_TASKS=$_seeded"
    } > "$PROGRESS_ADOPTED_MARKER"
    echo "progress adopted from WORKPLAN: $_seeded completed task(s) seeded once (spec ${SPEC_ID:0:12})" | tee -a "$LOG_FILE"
fi

_progress_done_count() { { grep -c '^DONE=' "$PROGRESS_FILE" 2>/dev/null; } || true; }

# --- Candidate identity (contract v2 — docs/CANDIDATE-IDENTITY.md) ---
# Supersedes the v1 bespoke sha256 digest, same day. Two defects forced it:
# the identity was named SHA but was not a Git object, and "which files are
# the candidate" depended on a hard-coded exclusion list with no authority.
#
# CANDIDATE_ID is now a real Git TREE OID, produced from a TEMPORARY index so
# the project's own index, HEAD, refs and working files are never touched
# (measured — see the contract's "Git behaviour, measured" table):
#
#   HEAD -> git read-tree (temp index) -> git add -A -> policy rm --cached
#        -> git write-tree -> tree OID
#
# `git add -A` honours .gitignore BY CONSTRUCTION, which is what replaces the
# old hard-coded list: infrastructure noise is excluded because the project
# ignores it, not because this script names it.
_CI_EMPTY_TREE=4b825dc642cb6eb9a060e54bf8d69288fbee4904
CANDIDATE_POLICY_FILE="$PROJECT_DIR/.simpleloop-candidate-policy"

# Blob OID of the candidate policy, or the literal "none". Part of the
# identity tuple: the policy DEFINES what the candidate is, so changing it
# changes the assurance claim. Without this, "same source bytes + changed
# exclusion policy" would read as the same verdict — another false green.
_ci_policy_id() {
    if [ -f "$CANDIDATE_POLICY_FILE" ]; then
        git -C "$PROJECT_DIR" hash-object "$CANDIDATE_POLICY_FILE" 2>/dev/null || return 1
    else
        printf 'none'
    fi
}

# Emit policy-excluded paths. Refuses (rc 1) on an entry with no reason, and
# on any attempt by the policy to exclude ITSELF — a policy that can hide
# itself from the tree can silently redefine the candidate.
_ci_policy_paths() {
    [ -f "$CANDIDATE_POLICY_FILE" ] || return 0
    local _p _rest
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        _p=$(printf '%s' "$_line" | awk '{print $1}')
        _rest=$(printf '%s' "$_line" | awk '{$1=""; print}' | sed 's/^ *//')
        [ -n "$_p" ] || continue
        if [ -z "$_rest" ]; then
            echo "candidate-policy: entry '$_p' has no reason — refusing (every exclusion must state why)" >&2
            return 1
        fi
        case "$_p" in
            .simpleloop-candidate-policy|./.simpleloop-candidate-policy)
                echo "candidate-policy: the policy may not exclude itself — refusing" >&2
                return 1 ;;
        esac
        printf '%s\n' "$_p"
    done < "$CANDIDATE_POLICY_FILE"
}

# CANDIDATE_ID, or rc 1 (never a fallback value). Unknown is not verified.
_ci_candidate_id() {
    local _idx _tree _rc
    git -C "$PROJECT_DIR" rev-parse --git-dir >/dev/null 2>&1 || return 1
    # HEAD must resolve. MEASURED HAZARD: in a repo with no commits
    # read-tree fails but write-tree then SUCCEEDS with the empty-tree OID,
    # so skipping this check yields a valid-looking id for no content.
    git -C "$PROJECT_DIR" rev-parse --verify HEAD >/dev/null 2>&1 || return 1
    # The policy must not be able to hide from the tree it governs.
    if [ -f "$CANDIDATE_POLICY_FILE" ] \
       && git -C "$PROJECT_DIR" check-ignore -q .simpleloop-candidate-policy 2>/dev/null; then
        echo "candidate-policy: the policy file is gitignored — refusing (it must be part of the candidate)" >&2
        return 1
    fi
    _idx=$(mktemp -u "${TMPDIR:-/tmp}/simpleloop-cidx.XXXXXX")
    GIT_INDEX_FILE="$_idx" git -C "$PROJECT_DIR" read-tree HEAD >/dev/null 2>&1 || { rm -f "$_idx"; return 1; }
    GIT_INDEX_FILE="$_idx" git -C "$PROJECT_DIR" add -A >/dev/null 2>&1 || { rm -f "$_idx"; return 1; }
    local _paths; _paths=$(_ci_policy_paths) || { rm -f "$_idx"; return 1; }
    if [ -n "$_paths" ]; then
        while IFS= read -r _pp; do
            [ -n "$_pp" ] || continue
            GIT_INDEX_FILE="$_idx" git -C "$PROJECT_DIR" rm --cached -r -q --ignore-unmatch -- "$_pp" >/dev/null 2>&1 || true
        done <<< "$_paths"
    fi
    _tree=$(GIT_INDEX_FILE="$_idx" git -C "$PROJECT_DIR" write-tree 2>/dev/null); _rc=$?
    rm -f "$_idx"
    [ "$_rc" -eq 0 ] && [ -n "$_tree" ] || return 1
    # An empty candidate is not a candidate.
    [ "$_tree" != "$_CI_EMPTY_TREE" ] || return 1
    printf '%s' "$_tree"
}

REVIEW_STATE_FILE="$PROJECT_DIR/.simpleloop/review_state"
CANDIDATE_GEN_FILE="$PROJECT_DIR/.simpleloop/candidate_generation"

# CANDIDATE_GENERATION — monotonic, and deliberately NOT inferred from
# observing the OID. It advances BEFORE every writer (coder) dispatch,
# regardless of what bytes exist afterwards. An OID-change detector is
# sampled once per tick, so an A -> B -> A that happens INSIDE one coder turn
# is invisible to it: the runner sees A before and A after and concludes
# nothing happened, when a writer ran and the evidence underneath may have
# moved. Bumping on the turn itself closes that by construction. The
# supervisor never bumps — it is the reviewer, and it would invalidate its
# own verdict.
_ci_generation() {
    local _g; _g=$(cat "$CANDIDATE_GEN_FILE" 2>/dev/null || true)
    [[ "$_g" =~ ^[0-9]+$ ]] || _g=0
    printf '%s' "$_g"
}
CANDIDATE_GENERATION=$(_ci_generation)
# NB: the writer mode is spelled "coding-agent", not "coder" (set at the
# STATUS dispatch above). Keying on the wrong string silently disables the
# freshness half of the invariant while every content test still passes.
if [ "$MODE" = "coding-agent" ]; then
    CANDIDATE_GENERATION=$((CANDIDATE_GENERATION + 1))
    mkdir -p "$(dirname "$CANDIDATE_GEN_FILE")"
    echo "$CANDIDATE_GENERATION" > "$CANDIDATE_GEN_FILE"
    echo "candidate generation -> $CANDIDATE_GENERATION (writer turn)" | tee -a "$LOG_FILE"
fi

BASE_SHA=$(git -C "$PROJECT_DIR" rev-parse HEAD 2>/dev/null || true)
CANDIDATE_POLICY_ID=$(_ci_policy_id 2>/dev/null || true)
# Captured PRE-dispatch: the tree the agent about to run will actually read.
CANDIDATE_ID_PRE=$(_ci_candidate_id 2>/dev/null || true)

# --- Run baseline, recorded ONCE (evidence: base identity + elapsed time) ---
# An arm's evidence packet has to name what it started FROM and how long it
# took. Neither is recoverable afterwards: BASE_SHA moves as the loop commits,
# and a log mtime is the first tick that happened to write, not the start.
# Written on the first tick only; never rewritten, so a later tick cannot
# quietly redefine the baseline the results are reported against.
RUN_START_FILE="$PROJECT_DIR/.simpleloop/run_start"
if [ ! -f "$RUN_START_FILE" ]; then
    mkdir -p "$(dirname "$RUN_START_FILE")"
    {
        echo "STARTED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z')"
        echo "STARTED_AT_EPOCH=$(date +%s)"
        echo "BASE_SHA=${BASE_SHA:-unknown}"
        echo "BASE_SPEC_ID=${SPEC_ID:-unknown}"
        echo "BASE_CANDIDATE_ID=${CANDIDATE_ID_PRE:-unknown}"
        echo "BASE_POLICY_ID=${CANDIDATE_POLICY_ID:-unknown}"
        echo "HARNESS_COMMIT=$(git -C "$(dirname "$(readlink -f "$0")")/.." rev-parse HEAD 2>/dev/null || echo unknown)"
        echo "ARM=${ARM:-unset}"
    } > "$RUN_START_FILE"
    echo "run baseline recorded: base=${BASE_SHA:0:12} spec=${SPEC_ID:0:12} arm=${ARM:-unset}" | tee -a "$LOG_FILE"
fi


# --- Neutral deterministic gate (v2 Stage 2 Task 4, additive) ---
# A neutral, non-LLM actor (this bash orchestrator) runs the project's
# deterministic gate before the supervisor judges, recording the
# outcome to .simpleloop/gate_result. Generalises "an agent cannot
# mark its own homework" one level up: the gate is executed by bash,
# not by the fallible LLM supervisor (spec Decision 2 / C3). Runs only
# on supervisor (BLOCKED) dispatch — that is the coder->supervisor
# transition where the coder's commit is judged.
#
# Task 4 is ADDITIVE: supervisor.md still also runs checks.sh this
# commit, so behaviour is unchanged and the suite stays green; Task 5
# makes the supervisor CONSUME this file and stop executing the suite.
#
# CONTRACT v5 - `skip` is GONE, because it carried two meanings that
# must never be indistinguishable: "no gate is required by policy" and
# "a gate did not run". The record now separates them:
#
#   GATE_REQUIREMENT = required | none          (POLICY)
#   GATE_VERDICT     = PASS | FAIL | ERROR      (OBSERVATION)
#                    | UNAVAILABLE | NOT_REQUIRED
#
#   required + PASS          -> may authorise completion
#   required + anything else -> may NOT authorise
#   none     + NOT_REQUIRED  -> may authorise (a policy claim, and the
#                               weaker one - said out loud every time)
#
# NOT_REQUIRED is policy. UNAVAILABLE is an observation. A project that
# deliberately has no gate can still complete; a configured gate that
# could not run can never look like that case. The old `skip` let it.
#
# The stickiness rule is what makes that real under `auto`: once a gate
# has been discovered for this project, `.simpleloop/gate_requirement`
# records `required`, and a later tick that can no longer find one
# records UNAVAILABLE rather than quietly demoting itself to "gate-free
# project". Deleting checks.sh must not silently buy a green light. The
# escape hatch is explicit policy: SIMPLELOOP_GATE_REQUIREMENT=none.
#
# set -e safety: command exit is captured via `if`, never bare
# `cmd; rc=$?` — the latter trips set -e before the assignment
# (the documented CLAUDE.md pipefail/exit-code gotcha class).
#
# run_gate: run a gate command in PROJECT_DIR; set GATE_VERDICT /
# GATE_EXIT. set -e safe — exit captured via if-context, never bare
# `cmd; rc=$?`. Always returns 0 so the call site never trips set -e
# on a gate failure: a failing gate is DATA (GATE_VERDICT=FAIL), not a
# script-level error. (Extracted in the Task 7 REFACTOR: the pattern
# was duplicated 4× across the strict/tiered branches.)
#
# Output is CAPTURED, not discarded: the v5 review packet carries the
# raw gate output as evidence, and a verifier reading a summary of the
# gate is reading someone's account of the evidence, not the evidence.
run_gate() {
    mkdir -p "$(dirname "$GATE_OUT_FILE")"
    if ( cd "$PROJECT_DIR" && "$@" ) >"$GATE_OUT_FILE" 2>&1; then
        GATE_VERDICT=PASS; GATE_EXIT=0
    else
        GATE_EXIT=$?
        # 126 = found but not executable; 127 = not found. The gate could
        # not RUN. That is an ERROR, never a FAIL - conflating them is a
        # smaller version of the same mistake `skip` made.
        case "$GATE_EXIT" in
            126|127) GATE_VERDICT=ERROR ;;
            *)       GATE_VERDICT=FAIL ;;
        esac
    fi
}

# Which gate command this project offers, if any. Echoes a kind; rc 1
# when nothing is configured. Separated from RUNNING it so requirement
# resolution can ask "is a gate configured?" without side effects.
_gate_discover() {
    if [ "$RELAX_REQUESTED" = "1" ] && [ -x "$PROJECT_DIR/checks-fast.sh" ]; then
        echo relaxed-script; return 0
    fi
    if [ "$RELAX_REQUESTED" = "1" ] && ( cd "$PROJECT_DIR" && make -n check-fast ) >/dev/null 2>&1; then
        echo relaxed-make; return 0
    fi
    if [ -x "$PROJECT_DIR/checks.sh" ]; then
        echo strict-script; return 0
    fi
    if ( cd "$PROJECT_DIR" && make -n check ) >/dev/null 2>&1; then
        echo strict-make; return 0
    fi
    return 1
}
if [ "$IS_REVIEWER" = "1" ]; then
    GATE_RESULT_FILE="$PROJECT_DIR/.simpleloop/gate_result"
    # Relaxation decision (v2 Stage 3 Task 7). TWO independent signals
    # required: SIMPLELOOP_GATE_RELAX=1 (set ONLY by profile=max — the
    # Task 1 resolver; no other profile sets it) AND the exact ack
    # token. Missing/mistyped either -> strict. safe-defaults.md
    # four-question review (the single most safety-critical default,
    # spec Decision 5): the worst silent failure of the OPPOSITE
    # default (relax-by-default under max) is a regression reaching
    # the stage gate unseen; the worst failure of THIS default is the
    # operator getting full rigor when they wanted speed — loud,
    # harmless, self-correcting. Escape hatch / discoverability: the
    # loud max-without-ack note below and the relaxed banner (Task 8)
    # make the gate's tier visible every tick.
    RELAX_REQUESTED=0
    if [ "${SIMPLELOOP_GATE_RELAX:-0}" = "1" ] && [ "${SIMPLELOOP_MAX_ACK:-}" = "i-accept-relaxed-gate" ]; then
        RELAX_REQUESTED=1
    elif [ "${SIMPLELOOP_GATE_RELAX:-0}" = "1" ]; then
        echo "gate: SIMPLELOOP_PROFILE=max but SIMPLELOOP_MAX_ACK != 'i-accept-relaxed-gate' — gate stays STRICT (set the exact ack token to relax)." | tee -a "$LOG_FILE"
    fi

    # TIER=relaxed is set ONLY when a tiered command actually runs —
    # never merely because relaxation was requested. Requested-but-no-
    # tiered-target falls back to STRICT (a regression must not slip
    # through a gate the project never defined), reported by a DISTINCT
    # loud line below so the relaxed banner never lies.
    GATE_TIER=strict
    GATE_EXIT=0
    GATE_DISCOVERED=$(_gate_discover || true)

    # POLICY first, and recorded as policy. `auto` is not a third meaning:
    # it is a resolver that produces `required` or `none`, and the sticky
    # record stops it resolving to `none` for a project that has had a gate.
    case "$GATE_REQUIREMENT_CFG" in
        none)     GATE_REQUIREMENT=none ;;
        required) GATE_REQUIREMENT=required ;;
        auto)
            if [ -n "$GATE_DISCOVERED" ]; then
                GATE_REQUIREMENT=required
            elif [ -f "$GATE_STICKY_FILE" ] && grep -qx 'required' "$GATE_STICKY_FILE" 2>/dev/null; then
                GATE_REQUIREMENT=required
                echo "gate: no gate command is discoverable, but this project has had one (.simpleloop/gate_requirement) — requirement stays REQUIRED, verdict UNAVAILABLE. Set SIMPLELOOP_GATE_REQUIREMENT=none to declare it gate-free on purpose." | tee -a "$LOG_FILE"
            else
                GATE_REQUIREMENT=none
            fi ;;
    esac

    mkdir -p "$(dirname "$GATE_OUT_FILE")"
    if [ "$GATE_REQUIREMENT" = "none" ]; then
        # A POLICY claim. No command ran, and the record never pretends one did.
        GATE_CMD="(no deterministic gate required by policy)"
        GATE_VERDICT=NOT_REQUIRED
        : > "$GATE_OUT_FILE"
    elif [ -z "$GATE_DISCOVERED" ]; then
        # An OBSERVATION: a gate is required and none could be executed.
        GATE_CMD="(no gate command found)"
        GATE_VERDICT=UNAVAILABLE
        : > "$GATE_OUT_FILE"
    else
        case "$GATE_DISCOVERED" in
            relaxed-script) GATE_TIER=relaxed; GATE_CMD="checks-fast.sh"; run_gate ./checks-fast.sh ;;
            relaxed-make)   GATE_TIER=relaxed; GATE_CMD="make check-fast"; run_gate make check-fast ;;
            strict-script)  GATE_CMD="checks.sh";  run_gate ./checks.sh ;;
            strict-make)    GATE_CMD="make check"; run_gate make check ;;
        esac
        # Sticky ONLY on actual discovery: this is what makes a later
        # disappearance UNAVAILABLE instead of a silent demotion to none.
        echo required > "$GATE_STICKY_FILE"
    fi
    if [ "$RELAX_REQUESTED" = "1" ] && [ "$GATE_TIER" != "relaxed" ]; then
        echo "gate: relaxation requested (max + ack) but no tiered target (checks-fast.sh / 'make check-fast') — ran STRICT ($GATE_CMD), gate NOT relaxed." | tee -a "$LOG_FILE"
    fi
    # FRESHNESS METADATA ON THE GATE VERDICT (not EVIDENCE_ID). A recorded
    # PASS says nothing on its own about WHICH tree it was green for, so a
    # stale green could authorise a closure for a candidate it never saw.
    # Binding the verdict to the candidate tuple makes "the gate is green"
    # mean "green FOR THIS candidate generation under THIS scope policy".
    # Content-addressed evidence binding is later EVIDENCE_ID work.
    {
        echo "GATE_REQUIREMENT=$GATE_REQUIREMENT"
        echo "GATE_VERDICT=$GATE_VERDICT"
        # Legacy mirror for older readers. `skip` is deliberately absent
        # from its value set - nothing can conflate the two meanings by
        # reading this line, because the ambiguous token no longer exists.
        echo "GATE=$(echo "$GATE_VERDICT" | tr '[:upper:]' '[:lower:]')"
        echo "EXIT=$GATE_EXIT"
        echo "CMD=$GATE_CMD"
        echo "TIER=$GATE_TIER"
        echo "TS=$(date +%s)"
        echo "GATE_CANDIDATE_ID=${CANDIDATE_ID_PRE:-unknown}"
        echo "GATE_CANDIDATE_GENERATION=${CANDIDATE_GENERATION:-unknown}"
        echo "GATE_POLICY_ID=${CANDIDATE_POLICY_ID:-unknown}"
        echo "GATE_SPEC_ID=${SPEC_ID:-unknown}"
    } > "$GATE_RESULT_FILE"
    echo "gate=$GATE_REQUIREMENT/$GATE_VERDICT (cmd=$GATE_CMD tier=$GATE_TIER exit=$GATE_EXIT)" | tee -a "$LOG_FILE"
    # Loud relaxation banner (v2 Stage 3 Task 8). Unique signature
    # SIMPLELOOP-MAX-RELAXED-GATE. Keyed on GATE_TIER=relaxed — i.e.
    # a tiered command ACTUALLY ran — never merely on relaxation
    # being requested, so the banner can never falsely claim a
    # relaxation that fell back to strict (the Task 7 truthfulness
    # invariant). tee'd so it lands in both stdout and the tick log
    # (the Task 9 STAGE GATE human criterion greps the log).
    if [ "$GATE_TIER" = "relaxed" ]; then
        {
            echo "=================== SIMPLELOOP-MAX-RELAXED-GATE ==================="
            echo "Deterministic gate RELAXED: profile=max + ack token present;"
            echo "reduced-tier checks ran ($GATE_CMD). A regression CAN pass this"
            echo "gate — the stage gate / human review is the backstop. Unset"
            echo "SIMPLELOOP_MAX_ACK to restore the strict gate."
            echo "=================================================================="
        } | tee -a "$LOG_FILE"
    fi
fi

# --- Periodic supervisor regrounding (spec Decision 19) ---
# Every Nth supervisor tick, append a regrounding instruction to the
# user message: re-read WORKPLAN from line 1 and recent context.md,
# compare trajectory against spec intent, flag drift. Counter is
# stored in .simpleloop/supervisor_count and increments only on
# supervisor ticks (coder ticks are unrelated). N is set by
# SIMPLELOOP_REGROUND_EVERY (default 10). N=0 disables regrounding
# entirely (useful for short test runs or when regrounding noise
# outweighs drift risk). Why: addresses GLM-5.1's open challenge #2
# (coherence over thousands of tool calls); slow drift is the
# failure mode that does not surface in a single overnight.
#
# The regrounding-tick decision (IS_REGROUNDING=1/0) is computed
# here BEFORE the per-mode model selection below, so the regrounding
# tick can dispatch its dedicated model
# (SIMPLELOOP_MODEL_REGROUNDING) rather than the supervisor default.
USER_MSG="Begin $MODE work. Read HANDOFF.md, context.md, and WORKPLAN.md. Act according to your system prompt."
SUPERVISOR_COUNT_FILE="$PROJECT_DIR/.simpleloop/supervisor_count"
REGROUND_EVERY="${SIMPLELOOP_REGROUND_EVERY:-10}"
[[ "$REGROUND_EVERY" =~ ^[0-9]+$ ]] || REGROUND_EVERY=10
IS_REGROUNDING=0
if [ "$MODE" = "supervisor" ] && [ "$REGROUND_EVERY" -gt 0 ]; then
    SCOUNT=$(cat "$SUPERVISOR_COUNT_FILE" 2>/dev/null || true)
    [[ "$SCOUNT" =~ ^[0-9]+$ ]] || SCOUNT=0
    SCOUNT=$((SCOUNT + 1))
    if [ "$SCOUNT" -ge "$REGROUND_EVERY" ]; then
        IS_REGROUNDING=1
        USER_MSG="$USER_MSG REGROUNDING TICK ($SCOUNT supervisor ticks since last regrounding): re-read WORKPLAN.md from line 1 and the most recent ~30 entries of context.md. Compare current trajectory against WORKPLAN intent. If you detect drift — work approved that does not match acceptance criteria, decisions in context that contradict WORKPLAN, supervisor judgements that have widened beyond the spec — write specific evidence into HANDOFF 'Notes for next agent' and consider STATUS: NEEDS_HUMAN."
        echo "0" > "$SUPERVISOR_COUNT_FILE"
        echo "Regrounding tick (counter reached $SCOUNT/$REGROUND_EVERY; reset to 0)" | tee -a "$LOG_FILE"
    else
        echo "$SCOUNT" > "$SUPERVISOR_COUNT_FILE"
        echo "Supervisor tick $SCOUNT/$REGROUND_EVERY (next regrounding at $REGROUND_EVERY)" | tee -a "$LOG_FILE"
    fi
fi

# --- Surface the recorded gate verdict to the judgment-only supervisor
# (v2 Stage 2 Task 5) --- The supervisor no longer runs the suite; it
# consumes the orchestrator-recorded verdict (also readable at
# .simpleloop/gate_result per its prompt). Restating it in the user
# message means the supervisor never needs to touch the filesystem to
# learn the gate outcome. GATE_REQUIREMENT/GATE_VERDICT/GATE_CMD/GATE_EXIT are set by the
# neutral-gate block above under the same IS_REVIEWER guard (every branch
# assigns all of them), so they are always defined here. spec C3.
if [ "$MODE" = "supervisor" ]; then
    USER_MSG="$USER_MSG Orchestrator deterministic-gate result (authoritative; you did NOT run this and must NOT run the suite yourself): GATE_REQUIREMENT=$GATE_REQUIREMENT GATE_VERDICT=$GATE_VERDICT CMD=$GATE_CMD EXIT=$GATE_EXIT. Per system-prompt step 3: requirement=required + verdict=PASS -> the gate is satisfied; requirement=required + FAIL/ERROR/UNAVAILABLE -> you may NOT approve, and UNAVAILABLE means the gate did not run, which is never a green; requirement=none + NOT_REQUIRED -> this project has no deterministic gate BY POLICY, so judge on acceptance criteria and cited evidence alone."
fi

# --- Per-mode model selection (spec 2026-05-11 token-optimisation) ---
# Three dispatch surfaces in SimpleLoop have different judgement
# profiles, so they get different models:
#   - coding-agent: judgement on test structure, error-handling shape,
#       2-5 candidates decision — Sonnet is the floor.
#   - supervisor: highest-stakes judgement (commit-scope policing,
#       anti-confabulation, citation discipline) — Opus.
#   - regrounding: cumulative-trajectory ask, the hardest single
#       prompt the loop produces — Opus.
# Precedence (first non-empty wins):
#   1. SIMPLELOOP_MODEL_{CODER,SUPERVISOR,REGROUNDING} (per-mode).
#   2. Legacy SIMPLELOOP_MODEL (kept as a fallback so existing installs
#      do not silently regress; setup --migrate does not unset it).
#   3. Built-in defaults below.
# See docs/plans/2026-05-11-simpleloop-token-optimisation.md §2 for
# the rationale (Haiku rejected for coder because all coder work
# involves judgement; safe-defaults review documents the trade-offs).
LEGACY_MODEL="${SIMPLELOOP_MODEL:-}"
if [ "$IS_REGROUNDING" = "1" ]; then
    MODEL="${SIMPLELOOP_MODEL_REGROUNDING:-${LEGACY_MODEL:-claude-opus-4-7}}"
elif [ "$MODE" = "coding-agent" ]; then
    MODEL="${SIMPLELOOP_MODEL_CODER:-${LEGACY_MODEL:-claude-sonnet-4-6}}"
elif [ "$MODE" = "verifier" ]; then
    # Acceptance is the highest-stakes judgement in the loop and the one
    # place a cheap model buys a false green, so the verifier is NOT on the
    # profile-tiered ladder the continuity supervisor uses. Opus by default
    # under every profile; override explicitly if you mean to.
    MODEL="${SIMPLELOOP_MODEL_VERIFIER:-${LEGACY_MODEL:-claude-opus-4-7}}"
else
    # Profile-tiered supervisor model (v2 Stage 2 Task 6, spec
    # Decision 4 cheap-serial lever). Driven by SUPERVISOR_BATCH (set
    # by the Task 1 resolver, always defined): 0 (thorough/balanced —
    # full per-task judgment) -> Opus; 1 (fast/max — rationed judgment,
    # a cheaper judge is acceptable) -> Sonnet. Precedence unchanged
    # from v1.7: explicit SIMPLELOOP_MODEL_SUPERVISOR > legacy
    # SIMPLELOOP_MODEL > profile-derived tier. Default profile is
    # balanced (BATCH=0) so the resolved default stays Opus —
    # bit-identical to the pre-v2 supervisor default (no regression).
    # Regrounding ticks never reach here (own branch above): the
    # cumulative-drift audit stays on its strong model regardless of
    # profile.
    # One branch: the cheaper tier also gets the escalate-on-doubt
    # nudge — a rationed/cheaper supervisor is more fallible at the
    # highest-stakes judgement, so lower its escalation threshold
    # (the prompt already supports ESCALATE-NEEDS-HUMAN; this nudges
    # when to reach for it). Opus tier needs no nudge.
    if [ "$SIMPLELOOP_SUPERVISOR_BATCH" = "1" ]; then
        _sup_tier_model="claude-sonnet-4-6"
        USER_MSG="$USER_MSG ESCALATE-ON-DOUBT: you are on the rationed (cheaper) supervisor tier; if the cited evidence does not decisively support APPROVE or REJECT, choose ESCALATE-NEEDS-HUMAN rather than guessing."
    else
        _sup_tier_model="claude-opus-4-7"
    fi
    MODEL="${SIMPLELOOP_MODEL_SUPERVISOR:-${LEGACY_MODEL:-$_sup_tier_model}}"
fi
echo "model=$MODEL" | tee -a "$LOG_FILE"

# --- Per-mode provider routing (spec 2026-08-07 multi-provider-routing) ---
# A per-mode provider axis orthogonal to model selection: each of the four
# logical LLM modes (coder, supervisor, regrounding, overseer-fallback) can
# run against `anthropic` (native Max/OAuth, default) or a named third-party
# Anthropic-compatible endpoint, via per-call env injection. Reuses the
# validated OpenRouter env-var contract from workstation-dotfiles
# 2026-08-06 (ANTHROPIC_BASE_URL + ANTHROPIC_AUTH_TOKEN + ANTHROPIC_API_KEY=
# + --model). D4: bash-only at runtime - no Python/jq.
#
# ISOLATION WORKS BOTH DIRECTIONS (architect review finding 1). The
# `anthropic` route is "native Max/OAuth with no gateway/key override" -
# which means it must actively UNSET inherited ANTHROPIC_BASE_URL /
# ANTHROPIC_AUTH_TOKEN / ANTHROPIC_API_KEY, not inherit whatever the cron
# env carries. Otherwise a polluted env makes a "native" tick silently run
# through OpenRouter while logged as anthropic/Max - the exact silent
# mis-accounting routing observability exists to prevent. The v1 helper set
# nothing for anthropic; this version cleans the baseline.
#
# Explicit four-mode map (architect finding 8): no tr-based uppercasing,
# which would turn `overseer-fallback` into the invalid `OVERSEER-FALLBACK`.
# Unknown mode fails closed. Provider ids are whitelisted before indirect
# lookup. Secrets travel as subshell exports, never a word-split env string
# (architect finding 9).

# Map a logical mode to its SIMPLELOOP_PROVIDER_<MODE> variable. Fail-closed
# on unknown mode. Returns the var NAME on stdout, non-zero on unknown.
_provider_var_for_mode() {
    case "$1" in
        coding-agent)       printf 'SIMPLELOOP_PROVIDER_CODER\n' ;;
        supervisor)          printf 'SIMPLELOOP_PROVIDER_SUPERVISOR\n' ;;
        verifier)            printf 'SIMPLELOOP_PROVIDER_VERIFIER\n' ;;
        regrounding)         printf 'SIMPLELOOP_PROVIDER_REGROUNDING\n' ;;
        overseer-fallback)   printf 'SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK\n' ;;
        *) return 1 ;;
    esac
}

# Resolve the logical mode for THIS tick. Regrounding is a supervisor tick
# with IS_REGROUNDING=1; it gets its own provider so the cumulative-drift
# audit can stay on Anthropic while the ordinary supervisor is elsewhere.
if [ "$IS_REGROUNDING" = "1" ]; then
    LOGICAL_MODE="regrounding"
else
    LOGICAL_MODE="$MODE"   # coding-agent | supervisor
fi

# Resolve provider for $1=logical mode. Sets globals:
#   _ROUTE_PROVIDER  - "anthropic" or a third-party name
#   _ROUTE_BUDGET_SCOPE - "max_quota" (anthropic) | "external_usd" (third-party)
#                         | "local_free" (a model served on this box)
#   _ROUTE_OK        - 0 if the tick may dispatch, 1 if it must halt
#   _ROUTE_REASON   - halt reason (when _ROUTE_OK=1)
# A third-party provider requires: a defined stanza (base_url + token_env),
# a non-empty token, and THIRD_PARTY_EGRESS_OK=1 (per-project data-boundary
# opt-in, architect finding 3).
resolve_provider() {
    local mode="$1" pvar provider
    # Always initialise every _ROUTE_* global so save/restore around the
    # overseer fallback is safe under `set -u` regardless of which branch
    # returns. The anthropic + fail-closed branches don't use base_url/
    # token_env, but callers save all six unconditionally.
    _ROUTE_PROVIDER=""; _ROUTE_BUDGET_SCOPE=""; _ROUTE_OK=0; _ROUTE_REASON=""
    _ROUTE_BASE_URL=""; _ROUTE_TOKEN_ENV=""
    pvar="$(_provider_var_for_mode "$mode")" || {
        _ROUTE_OK=1
        _ROUTE_REASON="unknown logical mode '$mode' (provider routing fail-closed)"
        return 0
    }
    provider="${!pvar:-anthropic}"
    _ROUTE_PROVIDER="$provider"

    if [ "$provider" = "anthropic" ]; then
        # Native Max/OAuth: budget consumes Max quota; creds resolved by claude
        # from ~/.claude. _ROUTE_OK=0 (clean baseline applied at call time).
        _ROUTE_BUDGET_SCOPE="max_quota"; _ROUTE_OK=0; _ROUTE_REASON=""
        return 0
    fi

    # `local` (2026-08-29): a model served from this box - llama-server's
    # Anthropic-compatible /v1/messages endpoint. No bytes leave the fleet, so
    # the THIRD_PARTY_EGRESS_OK gate deliberately does NOT apply: that flag
    # must keep meaning "data leaves the fleet", not "not the default
    # provider". Its billing scope is its own - a local tick consumes neither
    # Max quota nor external USD - so it is excluded from the Max-quota budget
    # guard below, exactly as external_usd is.
    if [ "$provider" = "local" ]; then
        _ROUTE_BUDGET_SCOPE="local_free"
        local lp="SIMPLELOOP_PROVIDER_LOCAL"
        local lbase_var="${lp}_BASE_URL" ltok_var="${lp}_TOKEN_ENV"
        local lbase="${!lbase_var:-}"
        if [ -z "$lbase" ]; then
            _ROUTE_OK=1
            _ROUTE_REASON="provider 'local' is incompletely defined (set ${lp}_BASE_URL, e.g. http://127.0.0.1:8500)"
            return 0
        fi
        # A local llama-server ignores the token, but claude does NOT: with an
        # empty ANTHROPIC_AUTH_TOKEN it falls back to the OAuth path and
        # silently bills Max quota while this tick is logged as `local`. That
        # is the same silent-misattribution failure architect finding 1 guards
        # for openrouter, so default the token rather than leave it unset.
        local ltok_env="${!ltok_var:-}"
        if [ -z "$ltok_env" ]; then
            SIMPLELOOP_LOCAL_PLACEHOLDER_TOKEN="local"
            export SIMPLELOOP_LOCAL_PLACEHOLDER_TOKEN
            ltok_env="SIMPLELOOP_LOCAL_PLACEHOLDER_TOKEN"
        elif [ -z "${!ltok_env:-}" ]; then
            _ROUTE_OK=1
            _ROUTE_REASON="provider 'local' names \$${ltok_env} in ${lp}_TOKEN_ENV but it is empty"
            return 0
        fi
        _ROUTE_BASE_URL="$lbase"
        _ROUTE_TOKEN_ENV="$ltok_env"
        _ROUTE_OK=0; _ROUTE_REASON=""
        return 0
    fi

    # Third-party: external USD billing scope.
    _ROUTE_BUDGET_SCOPE="external_usd"

    # Per-project egress opt-in (architect finding 3). A fleet-wide inherited
    # SIMPLELOOP_PROVIDER_<MODE>=<third-party> must not silently egress every
    # project; the operator sets THIRD_PARTY_EGRESS_OK=1 per project after
    # configuring the dedicated key's ZDR + spend limit.
    if [ "${THIRD_PARTY_EGRESS_OK:-0}" != "1" ]; then
        _ROUTE_OK=1
        _ROUTE_REASON="third-party provider '$provider' requires THIRD_PARTY_EGRESS_OK=1 (per-project data-boundary opt-in; configure the dedicated key's Zero-Data-Retention + spend limit first)"
        return 0
    fi

    # Whitelist provider id before indirect lookup (architect finding 9).
    case "$provider" in
        openrouter) ;;
        *) _ROUTE_OK=1; _ROUTE_REASON="unknown provider '$provider' (not in provider whitelist)"; return 0 ;;
    esac

    local p="SIMPLELOOP_PROVIDER_$(echo "$provider" | tr '[:lower:]' '[:upper:]')"
    local base_url_var="${p}_BASE_URL" token_env_var="${p}_TOKEN_ENV"
    local base_url="${!base_url_var:-}" token_env="${!token_env_var:-}"

    if [ -z "$base_url" ] || [ -z "$token_env" ]; then
        _ROUTE_OK=1
        _ROUTE_REASON="provider '$provider' is incompletely defined (set ${p}_BASE_URL and ${p}_TOKEN_ENV)"
        return 0
    fi
    local token="${!token_env:-}"
    if [ -z "$token" ]; then
        _ROUTE_OK=1
        _ROUTE_REASON="provider '$provider' requires \$${token_env} (set it in the cron/sourced environment)"
        return 0
    fi
    # Stash resolved values for run_routed. These are routing config (base url
    # + the token's env-var NAME), not the token value itself - the value is
    # read inside the subshell via ${!_ROUTE_TOKEN_ENV}.
    _ROUTE_BASE_URL="$base_url"
    _ROUTE_TOKEN_ENV="$token_env"
    _ROUTE_OK=0; _ROUTE_REASON=""
}
# --- D9: provider + model coherence, checked before unattended dispatch ---
# The provider and model axes are orthogonal but not unrestricted: `anthropic`
# + `z-ai/glm-5.2` is syntactically valid and meaningless, and so is
# `openrouter` + `claude-sonnet-4-6` (a bare Anthropic slug is not a
# third-party model id). A `claude-*` model belongs on the `anthropic` route
# and nothing else does.
#
# Without this the first incompatibility is a remote API error repeated three
# times into FATAL, with real latency and possibly real spend each time. The
# spec's requirement is that it be loud on the FIRST tick instead.
#
# Echoes "" (coherent) or a reason string (incoherent) on stdout, so both call
# sites can decide their own disposition: the main call site refuses the tick,
# the escalate-only overseer fallback merely skips itself.
#
# $3 is the SIMPLELOOP_MODEL_* var for the mode being checked, so the refusal
# names the one variable the operator has to change rather than a wildcard.
_model_provider_incoherence() {
    local provider="$1" model="$2" model_var="$3"
    case "$provider:$model" in
        anthropic:claude-*) printf '' ;;
        anthropic:*)
            printf 'model %s is not an Anthropic-native model id but the provider is `anthropic` (native Max/OAuth cannot serve it); either set %s to a claude-* model or route this mode to a third-party provider' "$model" "$model_var" ;;
        *:claude-*)
            printf 'model %s is an Anthropic-native model id but the provider is `%s` (a bare claude-* slug is not a third-party model id); set %s to a model id served by `%s`' "$model" "$provider" "$model_var" "$provider" ;;
        *) printf '' ;;
    esac
}

# The SIMPLELOOP_MODEL_* var a logical mode reads, for use in D9 messages.
# Falls back to the wildcard rather than failing: this is message text, and a
# mode unknown here has already been fail-closed by _provider_var_for_mode.
_model_var_for_mode() {
    case "$1" in
        coding-agent)       printf 'SIMPLELOOP_MODEL_CODER\n' ;;
        supervisor)         printf 'SIMPLELOOP_MODEL_SUPERVISOR\n' ;;
        verifier)           printf 'SIMPLELOOP_MODEL_VERIFIER\n' ;;
        regrounding)        printf 'SIMPLELOOP_MODEL_REGROUNDING\n' ;;
        overseer-fallback)  printf 'SIMPLELOOP_MODEL_OVERSEER_FALLBACK\n' ;;
        *)                  printf 'SIMPLELOOP_MODEL_*\n' ;;
    esac
}

resolve_provider "$LOGICAL_MODE"
echo "provider=$_ROUTE_PROVIDER budget_scope=$_ROUTE_BUDGET_SCOPE" | tee -a "$LOG_FILE"

# Only meaningful once the route itself resolved; a route that already failed
# has a more specific reason to report.
if [ "$_ROUTE_OK" = "0" ]; then
    _INCOHERENT="$(_model_provider_incoherence "$_ROUTE_PROVIDER" "$MODEL" "$(_model_var_for_mode "$LOGICAL_MODE")")"
    if [ -n "$_INCOHERENT" ]; then
        _ROUTE_OK=1
        _ROUTE_REASON="incoherent provider/model pair - $_INCOHERENT"
    fi
fi

if [ "$_ROUTE_OK" = "1" ]; then
    _runner_transition "NEEDS_HUMAN" "halt" "provider_routing_refused"
    {
        echo ""
        echo "## Provider routing refused ($(date '+%Y-%m-%d %H:%M:%S'))"
        echo ""
        echo "Mode \`$LOGICAL_MODE\` could not be dispatched: $_ROUTE_REASON"
        echo ""
        echo "No claude invocation occurred. Fix the configuration, then:"
        echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
    } >> "$HANDOFF"
    echo "Provider routing refused: $_ROUTE_REASON. STATUS=NEEDS_HUMAN, exiting." | tee -a "$LOG_FILE"
    exit 0
fi

# --- Permission mode for the unattended claude invocations ---
# The orchestrator used to pass no --permission-mode, leaving claude in DEFAULT
# mode: it blocks on interactive approval for anything the project allow-list
# does not match, and a cron-fired tick has nobody to approve. The loop then
# looks healthy on the timer while accomplishing nothing - the same silent
# success as the D14 cwd bug, and what Phase 0b hit head-on.
#
# `acceptEdits` is the narrow fix: ordinary edits auto-approve, while the
# deny-list (D14 sibling-deny) still gates and the contract-immutability guard
# still reverts WORKPLAN.md / prompts/ edits.
#
# Safe-default review (.claude/rules/safe-defaults.md):
#   - Default: acceptEdits.
#   - Worst silent failure: an agent edits a project file it should not have.
#     That is visible in `git diff` at morning review, still deny-list gated,
#     and the loop only commits on green. The OLD default's worst failure was
#     an unattended loop silently doing nothing all night - strictly worse,
#     because nothing surfaces it.
#   - Escape hatch: SIMPLELOOP_PERMISSION_MODE=none omits the flag (exact
#     pre-change behaviour); any other supported mode is passed through.
#   - An EMPTY value resolves to the default rather than omitting, so an
#     `export SIMPLELOOP_PERMISSION_MODE=$UNSET_VAR` cannot silently restore
#     the broken behaviour.
#
# Unrecognised values fail closed rather than reaching claude, where they would
# be three non-zero ticks into FATAL. `bypassPermissions` is refused on
# purpose: it disables the deny-list the loop's data boundary depends on.
PERMISSION_MODE="${SIMPLELOOP_PERMISSION_MODE:-}"
[ -n "$PERMISSION_MODE" ] || PERMISSION_MODE=acceptEdits
case "$PERMISSION_MODE" in
    acceptEdits|auto|manual|dontAsk|plan|none) ;;
    bypassPermissions)
        _PERM_REASON="\`bypassPermissions\` is deliberately not supported: it bypasses the deny-list (D14 sibling-deny) that bounds what the loop's agents can reach. Use \`acceptEdits\` (the default), or widen the project's .claude/settings.json allow-list" ;;
    *)
        _PERM_REASON="unrecognised permission mode '$PERMISSION_MODE' (supported: acceptEdits, auto, manual, dontAsk, plan, or none to omit the flag)" ;;
esac
if [ -n "${_PERM_REASON:-}" ]; then
    _runner_transition "NEEDS_HUMAN" "halt" "candidate_policy_refused"
    {
        echo ""
        echo "## Permission mode refused ($(date '+%Y-%m-%d %H:%M:%S'))"
        echo ""
        echo "SIMPLELOOP_PERMISSION_MODE could not be used: $_PERM_REASON"
        echo ""
        echo "No claude invocation occurred. Fix the configuration and reset"
        echo "STATUS to READY/BLOCKED to resume."
    } >> "$HANDOFF"
    echo "Permission mode refused: $_PERM_REASON. STATUS=NEEDS_HUMAN, exiting." | tee -a "$LOG_FILE"
    exit 0
fi
# Built once, expanded at both call sites. The `${arr[@]+...}` form is the
# set -u-safe way to expand a possibly-empty array.
CLAUDE_PERM_ARGS=()
if [ "$PERMISSION_MODE" != none ]; then
    CLAUDE_PERM_ARGS=(--permission-mode "$PERMISSION_MODE")
fi
echo "permission_mode=$PERMISSION_MODE" | tee -a "$LOG_FILE"

# Run a command with a clean-baseline routing environment for the resolved
# provider. Usage: run_routed <claude args...>
# The anthropic route UNSETS inherited routing creds; a third-party route
# exports its own + ANTHROPIC_API_KEY= (D3). No CLAUDE_CONFIG_DIR (D14).
# Secrets are subshell exports, never a word-split env string (finding 9).
run_routed() {
    if [ "$_ROUTE_PROVIDER" = "anthropic" ]; then
        (
            unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY
            exec "$@"
        )
    else
        (
            unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY
            export ANTHROPIC_BASE_URL="$_ROUTE_BASE_URL"
            export ANTHROPIC_AUTH_TOKEN="${!_ROUTE_TOKEN_ENV}"
            export ANTHROPIC_API_KEY=
            exec "$@"
        )
    fi
}

# --- Daily token budget enforcement (spec 2026-05-11 token-opt §3) ---
# Budget metric: quota_tokens = input_tokens + cache_creation_input_tokens
# + output_tokens. These are the three token types that count toward
# Anthropic Max plan rate limits (see docs/plans/2026-05-11-simpleloop-
# token-optimisation.md §3 for the research). cache_read_input_tokens
# are billed at 10% in $ but DO NOT count toward Max plan quota - they
# are logged for visibility but never summed into the budget.
#
# Default SIMPLELOOP_DAILY_TOKEN_BUDGET=500_000 is a safety-net cap:
# loose enough to allow ~7 typical coder ticks (observed ~68k
# quota_tokens/tick on 2026-05-11), tight enough to prevent runaway
# spend if the dashboard isn't being monitored. Setting to 0 disables
# enforcement; per-tick logging still runs for audit.
#
# Budget scope is GLOBAL across projects (user constraint is one
# weekly Max-plan quota, not per-project) - usage log lives in $HOME.
# Override location via SIMPLELOOP_USAGE_DIR (tests use a temp dir).
DAILY_TOKEN_BUDGET="${SIMPLELOOP_DAILY_TOKEN_BUDGET:-500000}"
[[ "$DAILY_TOKEN_BUDGET" =~ ^[0-9]+$ ]] || DAILY_TOKEN_BUDGET=500000
TODAY=$(date '+%Y-%m-%d')
USAGE_LOG="$SIMPLELOOP_USAGE_DIR/$TODAY.jsonl"
# Note: the usage dir is only created at write-time below (when a
# tick actually produces parsed token data). Avoiding the unconditional
# mkdir keeps the real $HOME clean during test runs that use a
# text-emitting stub claude and never produce a usage record.

if [ "$DAILY_TOKEN_BUDGET" -gt 0 ] && [ -f "$USAGE_LOG" ]; then
    # Three-way budget_scope rule (spec 2026-08-07 multi-provider-routing,
    # architect finding 2). The Max-quota budget sums ONLY ticks that consume
    # Max quota. A log line counts if it is:
    #   - budget_scope=max_quota  (post-upgrade Anthropic tick), OR
    #   - has NO budget_scope field (legacy pre-upgrade same-day entry; counted
    #     as max_quota so a mid-day upgrade does not silently widen the guard).
    # A line with budget_scope=external_usd (OpenRouter) is EXCLUDED - it bills
    # USD externally, not Max quota (Principle 31: metric must match constraint).
    #
    # awk processes whole lines (not grep-extracted fields) so it can inspect
    # the budget_scope field per line. `|| true` guards against set -e +
    # pipefail on no-match; awk emits "0" via `s+0`.
    TODAY_TOKENS=$( { awk '
        /"budget_scope":"external_usd"/ { next }
        /"budget_scope":"local_free"/ { next }
        {
            line = $0
            if (match(line, /"quota_tokens":[[:space:]]*[0-9]+/)) {
                val = substr(line, RSTART, RLENGTH)
                sub(/.*:[[:space:]]*/, "", val)
                s += val + 0
            }
        }
        END { print s+0 }
    ' "$USAGE_LOG" 2>/dev/null; } || true )
    [[ "$TODAY_TOKENS" =~ ^[0-9]+$ ]] || TODAY_TOKENS=0
    # ADMISSION THRESHOLD, NOT A HARD CEILING. The check runs BEFORE dispatch
    # against tokens ALREADY SPENT, so the last admitted invocation may carry
    # the day well past the number - a tick admitted at 499,000 can finish at
    # 560,000. Measured 2026-09-07: two arms with a 500,000 budget halted at
    # 519,475 and 558,337. Size the budget for the overshoot you can afford,
    # not the total you want, and never quote it as a spend cap.
    if [ "$TODAY_TOKENS" -gt "$DAILY_TOKEN_BUDGET" ]; then
        _runner_transition "NEEDS_HUMAN" "halt" "daily_token_budget_exceeded"
        {
            echo ""
            echo "## Daily token budget exceeded ($(date '+%Y-%m-%d %H:%M:%S'))"
            echo ""
            echo "| Metric                | Value |"
            echo "|-----------------------|-------|"
            echo "| Today's quota_tokens  | $TODAY_TOKENS |"
            echo "| Daily budget          | $DAILY_TOKEN_BUDGET |"
            echo "| Usage log             | \`$USAGE_LOG\` |"
            echo ""
            echo "This is an ADMISSION THRESHOLD, not a hard ceiling: the check runs"
            echo "before each dispatch against tokens already spent, so the last"
            echo "admitted invocation overshoots by however much it costs. The"
            echo "figure above is therefore expected to exceed the budget."
            echo ""
            echo "quota_tokens = input + cache_creation + output (the token types that"
            echo "count toward Anthropic Max plan rate limits). cache_read tokens are"
            echo "logged for visibility but excluded from the budget per the spec."
            echo "Budget scopes to max_quota ticks only (external_usd/OpenRouter and"
            echo "local_free/on-box ticks are excluded; legacy entries with no"
            echo "budget_scope count as max_quota)."
            echo ""
            echo "To resume: either wait for tomorrow's bucket, raise"
            echo "\`SIMPLELOOP_DAILY_TOKEN_BUDGET\` and reset STATUS to READY/BLOCKED,"
            echo "or disable enforcement with \`SIMPLELOOP_DAILY_TOKEN_BUDGET=0\`."
        } >> "$HANDOFF"
        echo "Daily token budget exceeded: $TODAY_TOKENS > $DAILY_TOKEN_BUDGET. STATUS=NEEDS_HUMAN, exiting." | tee -a "$LOG_FILE"
        exit 0
    fi
    echo "Today's quota_tokens so far: $TODAY_TOKENS / $DAILY_TOKEN_BUDGET" | tee -a "$LOG_FILE"
fi

# --- Verifier workspace isolation (contract v6 — docs/WORKSPACE-ISOLATION.md) ---
# Until now the verifier ran in the builder's own checkout. Every structural
# guarantee about what it may know was therefore a guarantee about what it was
# TOLD, not about what was in front of it: context.md, HANDOFF.md and the
# runner's state directory were all one `cat` away, and "does not read the
# narrative" was prompt-only.
#
# The fix is containment rather than detection, because there is nothing to
# detect - a narrative read and a source read are the same syscall by the same
# uid. So the verifier is given a DIFFERENT FILESYSTEM: a fresh directory
# holding exactly the tree its verdict will be recorded against, plus the
# runner-built packet, and nothing else.
#
#   $WS/candidate/   git checkout-index of CANDIDATE_ID, verbatim
#   $WS/review/      packet.md, candidate.diff, gate.out, SPEC.md
#   $WS/.claude/     copied settings.json (D14 permission grants travel too)
#   $WS/WORKSPACE.md what this is, and which tuple it is bound to
#
# Builder narrative is absent BY CONSTRUCTION rather than by omission: it is
# absent because the candidate policy already excludes it from CANDIDATE_ID,
# and the workspace is nothing but CANDIDATE_ID. One rule decides both what is
# reviewed and what is visible, so the two can never drift apart.
VERIFIER_WS=""
DISPATCH_CWD="$PROJECT_DIR"
WS_ISOLATION="${SIMPLELOOP_VERIFIER_WORKSPACE:-1}"
case "$WS_ISOLATION" in
    0|1) ;;
    *) echo "Error: SIMPLELOOP_VERIFIER_WORKSPACE='$WS_ISOLATION' is not 0 or 1." >&2
       exit 2 ;;
esac
WS_KEEP="${SIMPLELOOP_WORKSPACE_KEEP:-3}"
[[ "$WS_KEEP" =~ ^[0-9]+$ ]] || WS_KEEP=3

# The root lives OUTSIDE the project by default. Two reasons, both load-bearing:
# a workspace under PROJECT_DIR would be untracked non-ignored content and so
# would enter the NEXT candidate (a reviewer's own scratch space becoming part
# of the thing reviewed), and the whole point is that verifier material is not
# reachable from the builder's tree by a relative path.
_ws_slug() {
    local _b _h
    _b=$(basename "$PROJECT_DIR" | tr -c 'A-Za-z0-9._-' '_')
    _h=$( { printf '%s' "$PROJECT_DIR" | git hash-object --stdin 2>/dev/null | cut -c1-8; } || true )
    [ -n "$_h" ] || _h=nohash
    printf '%s-%s' "$_b" "$_h"
}
WS_ROOT="${SIMPLELOOP_WORKSPACE_ROOT:-$HOME/.simpleloop/workspaces}/$(_ws_slug)"

# Absolute git dir, resolved once: a plain "$PROJECT_DIR/.git" is wrong for a
# linked worktree, where .git is a file pointing elsewhere.
PROJECT_GIT_DIR=$(git -C "$PROJECT_DIR" rev-parse --absolute-git-dir 2>/dev/null || true)

# Materialise CANDIDATE_ID into $1/candidate. GIT-NATIVE: read-tree into a
# temporary index, then checkout-index. The project's index, HEAD, refs and
# working files are untouched, and the result is the tree itself rather than a
# copy of the mutable checkout at some arbitrary later moment - which is the
# whole distinction the review tuple exists to make.
_ws_materialise() {
    local _ws="$1" _idx _rc
    [ -n "${CANDIDATE_ID_PRE:-}" ] || return 1
    git -C "$PROJECT_DIR" rev-parse --verify --quiet "${CANDIDATE_ID_PRE}^{tree}" >/dev/null 2>&1 || return 1
    mkdir -p "$_ws/candidate" "$_ws/review" || return 1
    _idx=$(mktemp -u "${TMPDIR:-/tmp}/simpleloop-wsidx.XXXXXX")
    GIT_INDEX_FILE="$_idx" git -C "$PROJECT_DIR" read-tree "$CANDIDATE_ID_PRE" >/dev/null 2>&1 \
        || { rm -f "$_idx"; return 1; }
    GIT_INDEX_FILE="$_idx" git -C "$PROJECT_DIR" checkout-index -a -f --prefix="$_ws/candidate/" >/dev/null 2>&1
    _rc=$?
    rm -f "$_idx"
    [ "$_rc" -eq 0 ] || return 1
    return 0
}

# The tree OID of a materialised workspace, measured THE SAME WAY the candidate
# was: read-tree the candidate, then `add -A` over the directory. Starting from
# an empty index instead would silently drop tracked-but-gitignored files and
# manufacture a difference that is in the ruler, not the data.
_ws_tree_id() {
    local _dir="$1" _idx _tree _rc
    [ -d "$_dir" ] || return 1
    [ -n "${CANDIDATE_ID_PRE:-}" ] && [ -n "$PROJECT_GIT_DIR" ] || return 1
    _idx=$(mktemp -u "${TMPDIR:-/tmp}/simpleloop-wshash.XXXXXX")
    GIT_INDEX_FILE="$_idx" git -C "$PROJECT_DIR" read-tree "$CANDIDATE_ID_PRE" >/dev/null 2>&1 \
        || { rm -f "$_idx"; return 1; }
    ( cd "$_dir" \
      && GIT_INDEX_FILE="$_idx" GIT_DIR="$PROJECT_GIT_DIR" GIT_WORK_TREE="$_dir" git add -A ) >/dev/null 2>&1 \
        || { rm -f "$_idx"; return 1; }
    _tree=$(GIT_INDEX_FILE="$_idx" git -C "$PROJECT_DIR" write-tree 2>/dev/null); _rc=$?
    rm -f "$_idx"
    [ "$_rc" -eq 0 ] && [ -n "$_tree" ] || return 1
    printf '%s' "$_tree"
}

# Best-effort read-only. This is FRICTION AND HONESTY, not prevention: the
# verifier shares this uid and can chmod it back. It stops an absent-minded
# write, it does not stop a determined one - which is why the post-dispatch
# re-measurement below exists and is the part that actually binds.
_ws_freeze() {
    chmod -R a-w "$1/candidate" 2>/dev/null || true
    chmod -R a-w "$1/review" 2>/dev/null || true
}

# Keep the last WS_KEEP workspaces for the morning reviewer, delete the rest.
# Pruning CANNOT cause a stale workspace to be reused, because reuse is not a
# code path: every dispatch mktemp's a new directory. A failed cleanup leaves
# disk behind and nothing else.
_ws_prune() {
    local _n=0 _d
    [ -d "$WS_ROOT" ] || return 0
    while IFS= read -r _d; do
        [ -n "$_d" ] || continue
        _n=$((_n + 1))
        [ "$_n" -gt "$WS_KEEP" ] || continue
        chmod -R u+w "$_d" 2>/dev/null || true
        rm -rf "$_d" 2>/dev/null || true
    done < <( { ls -1dt "$WS_ROOT"/v* 2>/dev/null; } || true )
    return 0
}

# --- Runner-generated review packet (contract v5) ---
# The builder does not prepare the evidence that proves its own work.
# Everything in the packet is produced by this script from the repository
# and from runner-owned state: the specification verbatim, the task under
# review, the identity tuple, the exact candidate diff, and the RAW gate
# output. No builder summary, no rationale, no "why I think this is
# correct" - the verifier's starting frame is the evidence.
#
# Written before the verifier is dispatched and left on disk afterwards,
# so the morning reviewer sees exactly what the verifier was given.
REVIEW_DEFECTS_FILE="$REVIEW_DIR/defects.md"
REVIEW_PACKET_FILE="$REVIEW_DIR/packet.md"
REVIEW_DIFF_FILE="$REVIEW_DIR/candidate.diff"
REVIEW_CYCLE_FILE="$REVIEW_DIR/repair_cycles"
MAX_REPAIR_CYCLES="${SIMPLELOOP_MAX_REPAIR_CYCLES:-2}"
[[ "$MAX_REPAIR_CYCLES" =~ ^[0-9]+$ ]] || MAX_REPAIR_CYCLES=2
VERIFIER_VERDICT_REJECTED=0

# The task under review: the first specification task whose key is not yet
# recorded closed in runner-owned progress. Echoes the raw line; empty when
# every task is closed or the spec is unreadable.
_open_task_line() {
    local _line _k
    [ -f "$SPEC_FILE" ] || return 0
    while IFS= read -r _line; do
        case "$_line" in
            '- [ ]'*|'- [x]'*|'- [X]'*) ;;
            *) continue ;;
        esac
        _k=$(_task_key "$_line")
        grep -qx "DONE=$_k" "$PROGRESS_FILE" 2>/dev/null && continue
        printf '%s' "$_line"
        return 0
    done < "$SPEC_FILE"
    return 0
}

if [ "$MODE" = "verifier" ]; then
    mkdir -p "$REVIEW_DIR"
    REVIEW_TASK_LINE="$(_open_task_line)"
    REVIEW_TASK_KEY=""
    [ -z "$REVIEW_TASK_LINE" ] || REVIEW_TASK_KEY=$(_task_key "$REVIEW_TASK_LINE")

    # The exact candidate diff. CANDIDATE_ID is a tree written by
    # `git write-tree` against a temporary index, so this is the real
    # difference between base and candidate - untracked files included,
    # since they are in the candidate tree by scope.
    #
    # MEASURE BOTH SIDES THE SAME WAY. Diffing the raw BASE_SHA commit
    # against the filtered candidate tree renders every policy-excluded
    # path (HANDOFF.md, context.md, WORKPLAN.md) as a DELETION - work the
    # coder never did, in a packet whose whole job is to show what changed.
    # A verifier reading that would reject a change nobody made. So the base
    # is filtered through the same policy before the comparison. Caught by
    # the "packet contains no builder narrative" test, which found the whole
    # of context.md in the diff as a minus-block.
    BASE_TREE_FILTERED=""
    if [ -n "${BASE_SHA:-}" ]; then
        _bidx=$(mktemp -u "${TMPDIR:-/tmp}/simpleloop-bidx.XXXXXX")
        if GIT_INDEX_FILE="$_bidx" git -C "$PROJECT_DIR" read-tree "$BASE_SHA" >/dev/null 2>&1; then
            _bpaths=$(_ci_policy_paths 2>/dev/null || true)
            if [ -n "$_bpaths" ]; then
                while IFS= read -r _bp; do
                    [ -n "$_bp" ] || continue
                    GIT_INDEX_FILE="$_bidx" git -C "$PROJECT_DIR" rm --cached -r -q --ignore-unmatch -- "$_bp" >/dev/null 2>&1 || true
                done <<< "$_bpaths"
            fi
            BASE_TREE_FILTERED=$(GIT_INDEX_FILE="$_bidx" git -C "$PROJECT_DIR" write-tree 2>/dev/null || true)
        fi
        rm -f "$_bidx"
    fi
    if [ -n "$BASE_TREE_FILTERED" ] && [ -n "${CANDIDATE_ID_PRE:-}" ]; then
        git -C "$PROJECT_DIR" diff "$BASE_TREE_FILTERED" "$CANDIDATE_ID_PRE" > "$REVIEW_DIFF_FILE" 2>/dev/null \
            || echo "(diff unavailable: base ${BASE_SHA:-<unknown>} candidate ${CANDIDATE_ID_PRE:-<unknown>})" > "$REVIEW_DIFF_FILE"
    else
        echo "(diff unavailable: base or candidate identity is unknown)" > "$REVIEW_DIFF_FILE"
    fi
    [ -f "$GATE_OUT_FILE" ] || : > "$GATE_OUT_FILE"

    {
        echo "# Review packet"
        echo ""
        echo "Generated by \`bin/simpleloop-run.sh\` from the repository and"
        echo "runner-owned state at $(date '+%Y-%m-%dT%H:%M:%S%z')."
        echo "It contains NO builder prose, summary or rationale by construction."
        echo ""
        echo "## Identity (runner-measured)"
        echo ""
        echo '```'
        echo "BASE_SHA=${BASE_SHA:-unknown}"
        echo "SPEC_ID=${SPEC_ID:-unknown}"
        echo "SPEC_GENERATION=${SPEC_GENERATION:-unknown}"
        echo "CANDIDATE_ID=${CANDIDATE_ID_PRE:-unknown}"
        echo "CANDIDATE_GENERATION=${CANDIDATE_GENERATION:-unknown}"
        echo "CANDIDATE_POLICY_ID=${CANDIDATE_POLICY_ID:-unknown}"
        echo "TASK_KEY=${REVIEW_TASK_KEY:-unknown}"
        echo "GATE_REQUIREMENT=${GATE_REQUIREMENT:-unknown}"
        echo "GATE_VERDICT=${GATE_VERDICT:-unknown}"
        echo "GATE_CMD=${GATE_CMD:-unknown}"
        echo "GATE_EXIT=${GATE_EXIT:-unknown}"
        cat "$GATE_RESULT_FILE" 2>/dev/null | grep -E '^GATE_(CANDIDATE_ID|CANDIDATE_GENERATION|POLICY_ID|SPEC_ID)=' || true
        echo '```'
        echo ""
        echo "GATE_REQUIREMENT is POLICY; GATE_VERDICT is an OBSERVATION."
        echo "NOT_REQUIRED means no gate is required here. UNAVAILABLE means a"
        echo "required gate did not run, and is never a green light."
        echo ""
        echo "## Task under review"
        echo ""
        echo "    ${REVIEW_TASK_LINE:-(no open task found in the specification)}"
        echo ""
        echo "Checkbox text in the specification is stale historical content."
        echo "Closure lives in runner-owned progress, not in the WORKPLAN."
        echo ""
        echo "## Specification (WORKPLAN.md, verbatim and immutable)"
        echo ""
        echo '```'
        cat "$SPEC_FILE" 2>/dev/null || echo "(specification unreadable)"
        echo '```'
        echo ""
        echo "## Candidate diff (BASE_SHA -> CANDIDATE_ID)"
        echo ""
        if [ "$WS_ISOLATION" = "1" ]; then
            echo "Full diff: \`review/candidate.diff\` in your workspace."
            echo "The candidate itself is materialised read-only at \`candidate/\`;"
            echo "that directory IS the tree named above, and it is the only"
            echo "checkout in your workspace."
        else
            echo "Full diff: \`.simpleloop/review/candidate.diff\`"
            echo "Inspect the tree directly: \`git ls-tree -r ${CANDIDATE_ID_PRE:-<id>}\`"
        fi
        echo ""
        echo '```diff'
        head -c 200000 "$REVIEW_DIFF_FILE" 2>/dev/null || true
        echo '```'
        echo ""
        echo "## Deterministic gate output (raw)"
        echo ""
        echo '```'
        tail -c 40000 "$GATE_OUT_FILE" 2>/dev/null || true
        echo '```'
        if [ -s "$REVIEW_DEFECTS_FILE" ]; then
            echo ""
            echo "## Findings from the previous review of an EARLIER candidate"
            echo ""
            echo "Recorded by the runner. They describe a candidate that no longer"
            echo "exists; verify independently against the diff above rather than"
            echo "assuming they were fixed, and do not treat their absence here as"
            echo "evidence of anything."
            echo ""
            cat "$REVIEW_DEFECTS_FILE"
        fi
    } > "$REVIEW_PACKET_FILE"

    _cycles=$( { grep -m1 '^CYCLES=' "$REVIEW_CYCLE_FILE" 2>/dev/null | cut -d= -f2; } || true )
    [[ "$_cycles" =~ ^[0-9]+$ ]] || _cycles=0
    echo "verifier: packet written ($(wc -c < "$REVIEW_PACKET_FILE") bytes), repair cycles used=$_cycles/$MAX_REPAIR_CYCLES" | tee -a "$LOG_FILE"

    if [ "$WS_ISOLATION" = "1" ]; then
        # A NEW directory every invocation. Reuse is not a code path, so a
        # leftover workspace from an earlier candidate can never be mistaken
        # for this one - the freshness question is answered by construction
        # rather than by a staleness check that could be wrong.
        mkdir -p "$WS_ROOT" 2>/dev/null || true
        VERIFIER_WS=$(mktemp -d "$WS_ROOT/v${CANDIDATE_GENERATION}-${CANDIDATE_ID_PRE:0:12}.XXXXXX" 2>/dev/null || true)
        if [ -z "$VERIFIER_WS" ] || ! _ws_materialise "$VERIFIER_WS"; then
            # FAIL CLOSED. No workspace means no isolated review, and an
            # isolated review is the assurance being claimed. Falling back to
            # the builder's checkout would silently downgrade the claim while
            # every log line still said "verifier".
            [ -z "$VERIFIER_WS" ] || { chmod -R u+w "$VERIFIER_WS" 2>/dev/null || true; rm -rf "$VERIFIER_WS" 2>/dev/null || true; }
            {
                echo ""
                echo "## ⚠ VERIFIER WORKSPACE UNAVAILABLE ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
                echo ""
                echo "The isolated review workspace could not be materialised from"
                echo "CANDIDATE_ID=${CANDIDATE_ID_PRE:-<unresolved>} under $WS_ROOT."
                echo ""
                echo "No verifier ran, and none was run in the builder checkout as a"
                echo "fallback. An un-isolated review is a weaker claim than the one"
                echo "this loop makes, and it would have been recorded as the stronger"
                echo "one - a false green with no way to tell it apart afterwards."
                echo ""
                echo "To resume, an OPERATOR must run:"
                echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
            } >> "$HANDOFF"
            _runner_transition "NEEDS_HUMAN" "halt" "verifier_workspace_unavailable"
            echo "VERIFIER WORKSPACE UNAVAILABLE (candidate=${CANDIDATE_ID_PRE:-none}); no dispatch. STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
            exit 0
        fi

        cp "$REVIEW_PACKET_FILE" "$VERIFIER_WS/review/packet.md"
        cp "$REVIEW_DIFF_FILE"   "$VERIFIER_WS/review/candidate.diff"
        cp "$GATE_OUT_FILE"      "$VERIFIER_WS/review/gate.out"
        # The specification travels as a COPY. WORKPLAN.md is excluded from the
        # candidate by policy, so it is not in candidate/; the verifier still
        # needs the requirement it is judging against.
        cp "$SPEC_FILE" "$VERIFIER_WS/review/SPEC.md" 2>/dev/null || true
        # D14 travels with the cwd: permission grants live in the project's
        # settings, and a workspace without them puts claude back in a mode
        # where it looks healthy and does nothing.
        if [ -f "$PROJECT_DIR/.claude/settings.json" ]; then
            mkdir -p "$VERIFIER_WS/.claude"
            cp "$PROJECT_DIR/.claude/settings.json" "$VERIFIER_WS/.claude/settings.json"
        fi
        {
            echo "# Verifier workspace"
            echo ""
            echo "Created $(date '+%Y-%m-%dT%H:%M:%S%z') by \`bin/simpleloop-run.sh\`."
            echo ""
            echo '```'
            echo "CANDIDATE_ID=${CANDIDATE_ID_PRE}"
            echo "CANDIDATE_GENERATION=${CANDIDATE_GENERATION}"
            echo "CANDIDATE_POLICY_ID=${CANDIDATE_POLICY_ID:-unknown}"
            echo "SPEC_ID=${SPEC_ID:-unknown}"
            echo "SPEC_GENERATION=${SPEC_GENERATION:-unknown}"
            echo "BASE_SHA=${BASE_SHA:-unknown}"
            echo '```'
            echo ""
            echo "\`candidate/\` is \`git checkout-index\` of CANDIDATE_ID above."
            echo "\`review/\` is the runner-built evidence packet."
            echo ""
            echo "There is deliberately no context.md, no HANDOFF.md and no"
            echo "runner state here. Their absence is the point, not an omission."
        } > "$VERIFIER_WS/WORKSPACE.md"
        _ws_freeze "$VERIFIER_WS"
        {
            echo "PATH=$VERIFIER_WS"
            echo "CANDIDATE_ID=${CANDIDATE_ID_PRE}"
            echo "CANDIDATE_GENERATION=${CANDIDATE_GENERATION}"
            echo "CREATED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z')"
        } > "$WS_ROOT/CURRENT" 2>/dev/null || true
        DISPATCH_CWD="$VERIFIER_WS"
        # Inside the workspace on purpose: the verifier must be able to satisfy
        # the protocol without touching the project it is isolated from. The
        # workspace root stays writable while candidate/ and review/ do not.
        PROPOSAL_FILE="$VERIFIER_WS/proposal"
        USER_MSG="Adversarial acceptance review. You are in an isolated workspace, not the builder's checkout. Your entire starting frame is the runner-generated evidence packet at review/packet.md (full diff: review/candidate.diff, raw gate output: review/gate.out, the specification: review/SPEC.md). Read the packet FIRST. The implementation under review is materialised read-only at candidate/ - that directory IS CANDIDATE_ID ${CANDIDATE_ID_PRE:0:12}. There is no context.md, no HANDOFF.md and no runner state in this workspace, and you must not go looking for them elsewhere on this filesystem: you are reviewing the artefact, not its author's account of it. Repair cycles used so far: $_cycles of $MAX_REPAIR_CYCLES. Emit exactly one line beginning 'VERDICT: APPROVE' or 'VERDICT: MATERIAL_DEFECTS', per your system prompt."
        echo "verifier workspace: $VERIFIER_WS (candidate ${CANDIDATE_ID_PRE:0:12}, generation $CANDIDATE_GENERATION)" | tee -a "$LOG_FILE"
    else
        USER_MSG="Adversarial acceptance review. Your entire starting frame is the runner-generated evidence packet at .simpleloop/review/packet.md (full diff: .simpleloop/review/candidate.diff). Read that packet FIRST. Do NOT read context.md or HANDOFF.md, and do not seek the builder's rationale — you are reviewing the artefact, not its author's account of it. Repair cycles used so far: $_cycles of $MAX_REPAIR_CYCLES. Emit exactly one line beginning 'VERDICT: APPROVE' or 'VERDICT: MATERIAL_DEFECTS', per your system prompt."
        echo "verifier: workspace isolation DISABLED (SIMPLELOOP_VERIFIER_WORKSPACE=0); reviewing in the builder checkout" | tee -a "$LOG_FILE"
    fi
fi

# Findings from the last verification reach the BUILDER through runner state,
# not through the verifier talking to the coder.
if [ "$MODE" = "coding-agent" ] && [ -s "$REVIEW_DEFECTS_FILE" ]; then
    USER_MSG="$USER_MSG A previous adversarial review returned MATERIAL_DEFECTS. The concrete findings are recorded by the orchestrator in .simpleloop/review/defects.md — read that file and repair every finding before requesting review again."
fi

# Capture claude's exit code without letting `set -e` propagate it.
# A non-zero exit is information for the failure counter (Task 10),
# not a script-level fatal error.
#
# --output-format=json: emits a structured response object containing
# usage fields (input_tokens, output_tokens). Output is captured to a
# per-invocation temp file (CLAUDE_OUT) before being appended to
# LOG_FILE. The temp-file isolation matters for the token-parsing
# block below: TIMESTAMP has second resolution, so two ticks in the
# same second share LOG_FILE. Without the temp-file split, the second
# tick's grep would find both ticks' JSON output and double-count.
# Operators wanting a text view of the response can pipe the log
# through `python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['result'])"`
# or similar; the JSON also contains the assistant's response text.
# --- Contract-immutability baseline (v2) ---
# Structural enforcement of the agent-immutability contract. Was
# prompt-only ("Both modes are instructed not to, but enforcement is
# by prompt only" — CLAUDE.md flagged it a v2 candidate). Snapshot the
# contract files NOW, pre-dispatch: a human edit made *between* ticks
# is captured in the baseline (not a violation), but an *in-tick*
# agent edit is detectable post-tick by diffing against this baseline.
# `if`/`fi` (not `[ -f ] && cp`) — under set -e a false `&&` head
# returns non-zero and would kill the script.
CONTRACT_BASELINE=$(mktemp -d)
if [ -f "$WORKPLAN" ]; then
    cp "$WORKPLAN" "$CONTRACT_BASELINE/WORKPLAN.md"
fi
if [ -d "$PROMPTS_DIR" ]; then
    mkdir -p "$CONTRACT_BASELINE/prompts"
    cp "$PROMPTS_DIR"/*.md "$CONTRACT_BASELINE/prompts/" 2>/dev/null || true
fi

# The runner performs its legitimate pre-dispatch transition FIRST, then
# freezes the authoritative state for the duration of the subprocess.
if [ "$IS_REVIEWER" = "1" ]; then
    _runner_transition "$STATUS" "review" "dispatching_reviewer"
else
    _runner_transition "$STATUS" "build" "dispatching_writer"
fi
# Captured immediately before invoking the agent. The invariant this enforces:
# an agent invocation may OBSERVE authoritative state but may not successfully
# MODIFY it as part of its result. Scoped to this ONE file on purpose - logs,
# counters, usage records and gate artefacts are legitimately written during a
# tick, and guarding those would halt every healthy run.
# This is a LOGICAL guard, not an OS security boundary: the agent shares this
# uid and could write the file; what it cannot do is have that write ACCEPTED.
STATE_ID_PRE=$(_state_identity)

# The protocol instruction is appended LAST, after every mode-specific
# USER_MSG branch, so no branch can forget it.
USER_MSG="$USER_MSG

$(_proposal_instruction "$PROPOSAL_FILE")"
rm -f "$PROPOSAL_FILE"          # a stale file from an earlier tick is not this tick's proposal
echo "dispatch $DISPATCH_ID -> proposal expected at $PROPOSAL_FILE" | tee -a "$LOG_FILE"

CLAUDE_OUT=$(mktemp)
EXIT_CODE=0
# DISPATCH_CWD is PROJECT_DIR for every mode except an isolated verifier, which
# runs in its own workspace. The cd happens in a SUBSHELL: the rest of this
# script - state, HANDOFF, gate artefacts, the immutability guard - is anchored
# to PROJECT_DIR and must stay there.
( cd "$DISPATCH_CWD" && run_routed claude \
    --append-system-prompt "$(cat "$PROMPT_FILE")" \
    --print \
    --output-format json \
    --model "$MODEL" \
    ${CLAUDE_PERM_ARGS[@]+"${CLAUDE_PERM_ARGS[@]}"} \
    "$USER_MSG" ) \
    >"$CLAUDE_OUT" 2>&1 || EXIT_CODE=$?

cat "$CLAUDE_OUT" >> "$LOG_FILE"
echo "Mode $MODE exited with code $EXIT_CODE" | tee -a "$LOG_FILE"

# --- The agent's TEXT, separated from the transport envelope ---
# `--output-format json` returns ONE line: the agent's whole reply lives inside
# "result":"...", with newlines as the two characters \ and n. Every extractor
# that anchors on ^ therefore matched in tests (whose stub printed real lines)
# and could never match in production. That defect silently disabled routing to
# the verifier, task closure, and blocker routing, while the unanchored
# extractors kept working - so the loop looked healthy and quietly ran a
# different topology than the one configured.
#
# The envelope also carries "session_id" and "uuid", whose hex matched the
# Overseer's commit-hash pattern and made every supervisor tick a confabulation
# false positive.
#
# So: extract once, here, and let everything that reasons about WHAT THE AGENT
# SAID read this file. Only the two consumers that legitimately need the
# envelope - token usage and the JSON-shape check - keep reading CLAUDE_OUT.
#
# Bash-only (D4): no jq, no python. Falls back to a verbatim copy when the
# output is not JSON, so text modes and the test stubs behave exactly as before.
AGENT_TEXT=$(mktemp)
_extract_agent_text() {
    local _src="$1" _raw
    _raw=$( { grep -oE '"result"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' "$_src" | head -1; } || true )
    [ -n "$_raw" ] || return 1
    _raw="${_raw#*\"result\"}"
    _raw="${_raw#*:}"
    _raw="${_raw#*\"}"
    _raw="${_raw%\"}"
    # JSON unescape. \" first, or printf %b would leave a stray quote; %b then
    # handles \n, \t and \\.
    printf '%b' "${_raw//\\\"/\"}"
}
# Only a response that IS an envelope gets decoded. A response whose first
# non-blank character is not `{` is plain agent text - a text mode, a legacy
# install, or a test stub that prints real lines and then a small JSON tail -
# and is used VERBATIM. Decoding that shape would throw away the very lines the
# extractors need, which is how this guard first failed its own test.
_ov_first=$( { grep -m1 -vE '^[[:space:]]*$' "$CLAUDE_OUT" 2>/dev/null; } || true )
case "$_ov_first" in
    '{'*)
        if _extract_agent_text "$CLAUDE_OUT" > "$AGENT_TEXT" 2>/dev/null && [ -s "$AGENT_TEXT" ]; then
            echo "agent text decoded from the JSON envelope ($(wc -c < "$AGENT_TEXT") of $(wc -c < "$CLAUDE_OUT") bytes)" >> "$LOG_FILE"
        else
            cp "$CLAUDE_OUT" "$AGENT_TEXT"
        fi ;;
    *)  cp "$CLAUDE_OUT" "$AGENT_TEXT" ;;
esac

# --- Read and validate the dispatch proposal (contract v7) ---
# UNTRUSTED INPUT with a fixed shape. Validation answers only "is this a
# well-formed claim from the agent I dispatched, this tick, in the role I gave
# it" - never "is the claim true". Truth is still the invariants further down.
#
# Every failure below is FAIL CLOSED: no proposal-derived transition, verdict
# or closure is accepted, and there is NO fallback to reading the agent's prose.
# A fallback would reintroduce exactly the defect this protocol replaces, and
# would do it silently on the tick where the protocol was already broken.
_proposal_field() {
    local _k="$1" _n
    _n=$( { grep -c "^$_k=" "$PROPOSAL_FILE" 2>/dev/null; } || true )
    [ -n "$_n" ] || _n=0
    # A key repeated is a conflicting proposal, not a last-wins update.
    [ "$_n" -le 1 ] || { PROPOSAL_REFUSAL="key '$_k' appears $_n times - a proposal is written once, not amended"; return 1; }
    { grep -m1 "^$_k=" "$PROPOSAL_FILE" 2>/dev/null | cut -d= -f2-; } || true
}

_validate_proposal() {
    local _v _proto _did _role _type _verdict
    [ -f "$PROPOSAL_FILE" ] || { PROPOSAL_REFUSAL="no proposal was written to $PROPOSAL_FILE"; return 1; }
    [ -s "$PROPOSAL_FILE" ] || { PROPOSAL_REFUSAL="the proposal file is empty"; return 1; }

    _proto=$(_proposal_field PROPOSAL_PROTOCOL) || return 1
    [ "$_proto" = "1" ] || { PROPOSAL_REFUSAL="unsupported PROPOSAL_PROTOCOL='$_proto' (this runner speaks 1)"; return 1; }

    _did=$(_proposal_field DISPATCH_ID) || return 1
    [ "$_did" = "$DISPATCH_ID" ] || { PROPOSAL_REFUSAL="proposal is for dispatch '$_did', not this one ('$DISPATCH_ID') - a stale or replayed proposal"; return 1; }

    _role=$(_proposal_field ROLE) || return 1
    [ "$_role" = "$MODE" ] || { PROPOSAL_REFUSAL="proposal claims ROLE='$_role' but the runner dispatched '$MODE'"; return 1; }

    _type=$(_proposal_field TYPE) || return 1
    [ -n "$_type" ] || { PROPOSAL_REFUSAL="TYPE is missing"; return 1; }
    case " $PROPOSAL_LEGAL_TYPES " in
        *" $_type "*) : ;;
        *) PROPOSAL_REFUSAL="TYPE='$_type' is not legal for role '$MODE' (legal: $PROPOSAL_LEGAL_TYPES)"; return 1 ;;
    esac

    if [ "$_type" = "verdict" ]; then
        _verdict=$(_proposal_field VERDICT) || return 1
        [ -n "$_verdict" ] || { PROPOSAL_REFUSAL="TYPE=verdict requires a VERDICT field"; return 1; }
        case " $PROPOSAL_LEGAL_VERDICTS " in
            *" $_verdict "*) : ;;
            *) PROPOSAL_REFUSAL="VERDICT='$_verdict' is not legal for role '$MODE' (legal: $PROPOSAL_LEGAL_VERDICTS)"; return 1 ;;
        esac
        PROPOSAL_VERDICT="$_verdict"
    fi

    PROPOSAL_SUMMARY=$(_proposal_field SUMMARY) || return 1
    [ -n "$PROPOSAL_SUMMARY" ] || { PROPOSAL_REFUSAL="SUMMARY is missing"; return 1; }
    PROPOSAL_TASK=$(_proposal_field COMPLETED_TASK) || return 1
    PROPOSAL_TYPE="$_type"
    return 0
}

if _validate_proposal; then
    PROPOSAL_ACCEPTED=1
    echo "proposal accepted: role=$MODE type=$PROPOSAL_TYPE${PROPOSAL_VERDICT:+ verdict=$PROPOSAL_VERDICT}${PROPOSAL_TASK:+ completed_task=yes}" | tee -a "$LOG_FILE"
else
    echo "PROPOSAL REFUSED: $PROPOSAL_REFUSAL" | tee -a "$LOG_FILE"
fi

# --- Authoritative-state immutability across the agent subprocess ---
# Checked BEFORE any proposal is read and before any post-dispatch runner
# transition, so a mutated state can never be laundered into a legitimate one.
AGENT_TOUCHED_STATE=0
if [ "$(_state_identity)" != "$STATE_ID_PRE" ]; then
    AGENT_TOUCHED_STATE=1
    {
        echo ""
        echo "## ⚠ AUTHORITATIVE STATE MUTATED DURING DISPATCH ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
        echo ""
        echo "\`.simpleloop/state\` changed while the $MODE agent was running."
        echo "The runner owns that file; an agent may read it but may never"
        echo "write it. This tick's result is REJECTED in full - no verdict,"
        echo "no proposed closure and no status transition from it is accepted."
        echo ""
        echo "This is a logical guard, not an OS boundary: the agent runs under"
        echo "the same uid and can write the file. What it cannot do is have"
        echo "that write accepted as a transition."
        echo ""
        echo "To resume, an OPERATOR must run:"
        echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
    } >> "$HANDOFF"
    _runner_transition "NEEDS_HUMAN" "halt" "agent_mutated_authoritative_state"
    echo "AUTHORITATIVE STATE MUTATED during dispatch; result rejected. STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
fi

# --- The verifier is subject to the invariants it enforces (contract v5) ---
# S0/C0/G0/P0 were captured before dispatch. A verdict is recorded only if
# every one of them still holds afterwards, because a reviewer that altered
# what it was reviewing has not reviewed the thing it approved.
#
# VERIFIERS MAY DISCOVER REPAIRS; THEY MAY NEVER PERFORM THEM. A verifier
# that edits the candidate invalidates its own verdict - including APPROVE,
# and especially APPROVE. The builder gets the finding on the next turn;
# that is what keeps the epistemic separation real rather than declared.
REVIEW_TRANSITIONED=0
if [ "$MODE" = "verifier" ] && [ "$AGENT_TOUCHED_STATE" -eq 0 ]; then
    _v_spec_now=$(_spec_id || true)
    _v_cand_now=$(_ci_candidate_id 2>/dev/null || true)
    _v_pol_now=$(_ci_policy_id 2>/dev/null || true)
    VERIFIER_BREACH=""
    if [ -z "$_v_cand_now" ]; then
        VERIFIER_BREACH="the candidate could not be identified after the review"
    elif [ "$_v_cand_now" != "$CANDIDATE_ID_PRE" ]; then
        VERIFIER_BREACH="the VERIFIER MODIFIED THE CANDIDATE it was reviewing (${CANDIDATE_ID_PRE:0:12} -> ${_v_cand_now:0:12})"
    elif [ "$_v_spec_now" != "$SPEC_ID" ]; then
        VERIFIER_BREACH="the specification changed during the review (${SPEC_ID:0:12} -> ${_v_spec_now:0:12})"
    elif [ -n "$_v_pol_now" ] && [ "$_v_pol_now" != "$CANDIDATE_POLICY_ID" ]; then
        VERIFIER_BREACH="the candidate policy changed during the review"
    elif [ -n "$VERIFIER_WS" ]; then
        # The isolated copy is re-measured too. Without this, a verifier that
        # edited candidate/ in its own workspace would leave the project tree
        # untouched and pass every check above - reviewing one artefact and
        # approving another, which is the exact failure the tuple exists for.
        _v_ws_now=$( { _ws_tree_id "$VERIFIER_WS/candidate"; } || echo UNREADABLE )
        if [ "$_v_ws_now" != "$CANDIDATE_ID_PRE" ]; then
            VERIFIER_BREACH="the VERIFIER MODIFIED ITS OWN WORKSPACE COPY of the candidate (${CANDIDATE_ID_PRE:0:12} -> ${_v_ws_now:0:12})"
        fi
    fi
    if [ -n "$VERIFIER_BREACH" ]; then
        VERIFIER_VERDICT_REJECTED=1
        {
            echo ""
            echo "## ⚠ VERIFIER VERDICT REJECTED ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
            echo ""
            echo "Reason: $VERIFIER_BREACH"
            echo ""
            echo "A verifier may DISCOVER repairs; it may never PERFORM them."
            echo "Its verdict - APPROVE included - is discarded, nothing was"
            echo "recorded, and no task was closed."
            echo ""
            echo "To resume, an OPERATOR must run:"
            echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
        } >> "$HANDOFF"
        _runner_transition "NEEDS_HUMAN" "halt" "verifier_mutated_candidate"
        REVIEW_TRANSITIONED=1
        echo "VERIFIER VERDICT REJECTED: $VERIFIER_BREACH; STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
    fi
fi

# --- A refused proposal halts the tick (contract v7) ---
# Placed after the more severe checks so those keep their own, more specific
# reasons. There is deliberately no fallback: an agent whose proposal the runner
# cannot read has produced no machine-readable result, and inventing one from
# its prose is the defect this protocol exists to remove.
if [ "$PROPOSAL_ACCEPTED" -eq 0 ] \
   && [ "$AGENT_TOUCHED_STATE" -eq 0 ] \
   && [ -z "$CONTRACT_VIOLATION" ] \
   && [ "$VERIFIER_VERDICT_REJECTED" -eq 0 ]; then
    {
        echo ""
        echo "## ⚠ DISPATCH PROPOSAL REFUSED ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
        echo ""
        echo "Role: \`$MODE\`   Dispatch: \`$DISPATCH_ID\`"
        echo "Reason: $PROPOSAL_REFUSAL"
        echo ""
        echo "The agent's prose is narrative and is never parsed, so this tick"
        echo "produced no machine-readable result. Nothing was recorded: no"
        echo "verdict, no closure, no routing signal."
        echo ""
        echo "Expected at: \`$PROPOSAL_FILE\`"
        echo "Expected keys: PROPOSAL_PROTOCOL=1, DISPATCH_ID, ROLE, TYPE, SUMMARY"
        echo "Legal TYPE for this role: $PROPOSAL_LEGAL_TYPES"
        echo ""
        echo "To resume, an OPERATOR must run:"
        echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
    } >> "$HANDOFF"
    _runner_transition "NEEDS_HUMAN" "halt" "proposal_refused"
    echo "PROPOSAL REFUSED; tick produced no machine-readable result. STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
fi

# --- Token usage recording (spec 2026-05-11 token-opt §3, revised) ---
# Parse all four token fields from the FIRST "usage" block in THIS
# tick's claude --output-format=json response. `head -1` is critical:
# the JSON has a top-level "usage" PLUS a nested "iterations" array
# where each iteration has its own input_tokens/output_tokens. The
# top-level totals the iterations, so summing all matches would
# double-count. Take the first match only.
#
# Derived metrics:
#   - quota_tokens = input + cache_creation + output. The three types
#     that count toward Anthropic Max plan rate limits per docs.
#   - cache_hit_ratio = cache_read / (input + cache_creation + cache_read).
#     Denominator includes input_tokens so the ratio correctly drops
#     when a tick receives a large uncached paste (e.g. error log).
#   - total_cost_usd is captured as-is from the JSON. For API users
#     this is the dollar cost; for Max plan users it's an arbitrary
#     enterprise-billing weight - useful for cross-tick comparison,
#     NOT used for budget enforcement (see spec §3).
#   - model_family is derived from $MODEL (e.g. sonnet/opus/haiku) so
#     the daily summary tool can segment cache hit ratios by family
#     without re-parsing the full model string.
#
# A tick that produces zero parseable token data (claude not emitting
# JSON, test stub emitting plain text) writes no usage record -
# graceful degradation. `|| true` guards each pipeline against
# set -e + pipefail on grep no-match.
INPUT_TOKENS=$( { grep -oE '"input_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" 2>/dev/null | head -1 | grep -oE '[0-9]+'; } || true )
CACHE_CREATION_TOKENS=$( { grep -oE '"cache_creation_input_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" 2>/dev/null | head -1 | grep -oE '[0-9]+'; } || true )
CACHE_READ_TOKENS=$( { grep -oE '"cache_read_input_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" 2>/dev/null | head -1 | grep -oE '[0-9]+'; } || true )
OUTPUT_TOKENS=$( { grep -oE '"output_tokens":[[:space:]]*[0-9]+' "$CLAUDE_OUT" 2>/dev/null | head -1 | grep -oE '[0-9]+'; } || true )
COST_USD=$( { grep -oE '"total_cost_usd":[[:space:]]*[0-9.]+' "$CLAUDE_OUT" 2>/dev/null | head -1 | grep -oE '[0-9.]+'; } || true )

# --- Overseer dispatch (v2 Stage 4 Task 11) ---
# A decorrelated, periodic + anomaly-driven process-auditor of the
# supervisor. It writes its OWN append-only, loop-immutable audit log
# under .simpleloop/overseer/ — NEVER context.md, which the audited
# loop self-compresses (proven on the personalcfo run: the early
# supervisor rationales had aged out of context.md). Task 11 is the
# DISPATCH MECHANISM only: the deterministic checks land in Task 12,
# the escalate-only LLM fallback in Task 14, severity containment in
# Task 15, and the cadence/threshold are calibrated FROM BELOW in
# Task 16. The anomaly predicate here is one coarse bootstrap
# (supervisor output collapsed below a byte floor = rationale-
# collapse) so the off-cadence fire is testable now; Task 12 replaces
# it with the structured metric set against the corpus. Runs after
# the supervisor tick completes (CLAUDE_OUT still present for the
# byte-floor metric); MODE-gated so coder ticks never fire it.
if [ "$MODE" = "supervisor" ]; then
    OVERSEER_DIR="$PROJECT_DIR/.simpleloop/overseer"
    OVERSEER_AUDIT="$OVERSEER_DIR/audit.log"
    OVERSEER_COUNT_FILE="$OVERSEER_DIR/fire_counter"
    mkdir -p "$OVERSEER_DIR"

    # Periodic N: explicit SIMPLELOOP_OVERSEER_EVERY wins; else mapped
    # from the profile OVERSEER_CADENCE mode; else the periodic value.
    # CALIBRATED FROM BELOW (v2 Stage 4 Task 16, spec I3). I3: a
    # too-small N is a little visible wasted cost (loud, safe); a
    # too-large N silently misses drift (the EXACT failure the Overseer
    # exists to prevent) — so N is approached from the small side and
    # relaxed only on evidence, never from the large side. The
    # deterministic checks are pure bash and the LLM fallback is
    # default-OFF (Q2), so a fire costs ~nothing: auditing EVERY
    # supervisor decision (N=1) in the rigorous tiers is Pareto-
    # positive AND has zero missed-drift latency. Only the explicitly-
    # fast `rare` tier relaxes, and minimally (3, not the old
    # placeholder 12 — 12 was precisely the too-large-N anti-pattern).
    case "${SIMPLELOOP_OVERSEER_CADENCE:-periodic}" in
        frequent) _ov_map=1 ;;   # thorough: audit every supervisor decision
        rare)     _ov_map=3 ;;   # fast/max: relaxed, still small (never large)
        *)        _ov_map=1 ;;   # periodic = the `balanced` DEFAULT: every decision
    esac
    OVERSEER_EVERY="${SIMPLELOOP_OVERSEER_EVERY:-$_ov_map}"
    [[ "$OVERSEER_EVERY" =~ ^[0-9]+$ ]] || OVERSEER_EVERY="$_ov_map"
    # Anomaly byte floor: a real supervisor decision's claude output is
    # KB-sized (the corpus rationales alone are 605-3077 chars + JSON
    # wrapper), so 400 never false-positives on a real decision while
    # still tripping a near-empty (collapsed) output. Calibrated from
    # below: the smallest floor that cannot FP on the real corpus.
    OVERSEER_MIN_OUTPUT_BYTES="${SIMPLELOOP_OVERSEER_MIN_OUTPUT_BYTES:-400}"

    OVCOUNT=$(cat "$OVERSEER_COUNT_FILE" 2>/dev/null || true)
    [[ "$OVCOUNT" =~ ^[0-9]+$ ]] || OVCOUNT=0
    OVCOUNT=$((OVCOUNT + 1))

    OV_OUT_BYTES=$(wc -c < "$AGENT_TEXT" 2>/dev/null || echo 0)
    [[ "$OV_OUT_BYTES" =~ ^[0-9]+$ ]] || OV_OUT_BYTES=0

    OVERSEER_FIRE=""
    if [ "$OVCOUNT" -ge "$OVERSEER_EVERY" ]; then
        OVERSEER_FIRE="periodic"
        echo "0" > "$OVERSEER_COUNT_FILE"
    elif [ "$OV_OUT_BYTES" -lt "$OVERSEER_MIN_OUTPUT_BYTES" ]; then
        OVERSEER_FIRE="anomaly:rationale-collapse"
        echo "$OVCOUNT" > "$OVERSEER_COUNT_FILE"
    else
        echo "$OVCOUNT" > "$OVERSEER_COUNT_FILE"
    fi

    if [ -n "$OVERSEER_FIRE" ]; then
        # --- Runtime adapter + Task-12 checks (v2 Stage 4 Task 13) ---
        # Pulled-forward dispatch<->checks wiring. Materialise the
        # just-completed supervisor decision into the flat fixture
        # shape the deterministic checks consume, run them, record the
        # OUTCOME (never a task verdict). Smoke-grade adapter: VERDICT
        # from the v2-mandated `VERDICT:` line (absent -> UNKNOWN,
        # old-supervisor compat); RATIONALE = the extracted AGENT_TEXT (coarse;
        # hardened in Task 17). Missing/non-exec checks script -> a
        # loud `skipped` (safe-default: never crash the loop on the
        # auditor). set -e safe: checks exit 1 on FLAGGED, captured via
        # the &&/|| idiom; grep pipelines guarded.
        OVERSEER_CHECKS="$(dirname "$(readlink -f "$0")")/simpleloop-overseer-checks.sh"
        CHECK_RESULT=skipped
        CHECK_OUT=""
        if [ -x "$OVERSEER_CHECKS" ] && [ -f "$AGENT_TEXT" ]; then
            # From the PROPOSAL. The Overseer audits the narrative for
            # confabulation, but the decision it audits is the machine one.
            _ov_verdict="$PROPOSAL_VERDICT"
            [ -n "$_ov_verdict" ] || _ov_verdict=UNKNOWN
            _ov_hashes=$( { grep -oE '\b[0-9a-f]{7,40}\b' "$AGENT_TEXT" | sort -u | tr '\n' ' '; } || true )
            if [ -n "${_ov_hashes// /}" ]; then
                _ov_res=yes
                for _h in $_ov_hashes; do
                    git -C "$PROJECT_DIR" cat-file -e "$_h" 2>/dev/null || { _ov_res=no; break; }
                done
            else
                _ov_res=n/a
            fi
            _ov_fix=$(mktemp)
            {
                echo "TICK=$TIMESTAMP"
                echo "VERDICT=$_ov_verdict"
                echo "CITED=${_ov_hashes:-(none)}"
                echo "CITED_HASHES_RESOLVABLE=$_ov_res"
                echo "RATIONALE_CHARS=$OV_OUT_BYTES"
                echo "RATIONALE<<<"
                cat "$AGENT_TEXT"
                echo ""
                echo ">>>"
            } > "$_ov_fix"
            CHECK_OUT="$( "$OVERSEER_CHECKS" "$_ov_fix" 2>&1 )" && CHECK_RESULT=CLEAN || CHECK_RESULT=FLAGGED
            rm -f "$_ov_fix"
        fi
        # --- Escalate-only residual fallback (v2 Stage 4 Task 14) ---
        # The escalate-only contract (spec I1) is ALWAYS applied — it
        # can only raise severity, never clear a deterministic flag.
        # The LIVE cheap-LLM call that produces the signal is gated
        # default-OFF (Q2): off => signal=disabled and NO extra claude
        # invocation (keeps the Overseer Pareto-positive — no per-fire
        # model cost by default). The opt-in branch is NOT exercised
        # by default or by bats; even if its model says "clear", the
        # contract below structurally cannot downgrade.
        OVERSEER_FALLBACK="$(dirname "$(readlink -f "$0")")/simpleloop-overseer-fallback.sh"
        OV_FB_SIGNAL=disabled
        OV_LLM_STATE=off
        if [ "${SIMPLELOOP_OVERSEER_LLM_FALLBACK:-0}" = "1" ]; then
            OV_LLM_STATE=on
            if [ "$CHECK_RESULT" = CLEAN ] || [ "$CHECK_RESULT" = FLAGGED ]; then
                _fb_model="${SIMPLELOOP_MODEL_OVERSEER_FALLBACK:-claude-haiku-4-5-20251001}"
                # Route the fallback through its OWN provider (default
                # anthropic), resolved fresh here - it must not inherit the
                # supervisor tick's resolved route. Spec 2026-08-07 §D7.
                _saved_provider="$_ROUTE_PROVIDER"
                _saved_scope="$_ROUTE_BUDGET_SCOPE"
                _saved_ok="$_ROUTE_OK"
                _saved_reason="$_ROUTE_REASON"
                _saved_base="$_ROUTE_BASE_URL"
                _saved_tenv="$_ROUTE_TOKEN_ENV"
                resolve_provider "overseer-fallback"
                # D9 applies here too, but with a different disposition: the
                # fallback is escalate-only and must never halt the loop, so an
                # incoherent pair degrades to "no LLM fallback" (final=det via
                # the escalate-only rule) rather than NEEDS_HUMAN.
                if [ "$_ROUTE_OK" = "0" ]; then
                    _fb_incoherent="$(_model_provider_incoherence "$_ROUTE_PROVIDER" "$_fb_model" "$(_model_var_for_mode overseer-fallback)")"
                    if [ -n "$_fb_incoherent" ]; then
                        _ROUTE_OK=1
                        _ROUTE_REASON="incoherent provider/model pair - $_fb_incoherent"
                    fi
                fi
                if [ "$_ROUTE_OK" = "1" ]; then
                    echo "Overseer fallback routing refused: $_ROUTE_REASON (skipping LLM fallback)" | tee -a "$LOG_FILE"
                    _fb_reply=""
                else
                    _fb_reply=$( { run_routed claude --model "$_fb_model" ${CLAUDE_PERM_ARGS[@]+"${CLAUDE_PERM_ARGS[@]}"} --append-system-prompt "You are a residual auditor. Reply with exactly one word: ESCALATE if the supervisor decision warrants human review, else NOOP. You cannot clear anything." "Deterministic check result: $CHECK_RESULT. ${CHECK_OUT:-}" 2>/dev/null | grep -oiE 'ESCALATE|NOOP' | head -1; } || true )
                fi
                # Restore the supervisor tick's route (used by later logging).
                _ROUTE_PROVIDER="$_saved_provider"; _ROUTE_BUDGET_SCOPE="$_saved_scope"
                _ROUTE_OK="$_saved_ok"; _ROUTE_REASON="$_saved_reason"
                _ROUTE_BASE_URL="$_saved_base"; _ROUTE_TOKEN_ENV="$_saved_tenv"
                case "$_fb_reply" in
                    [Ee][Ss][Cc][Aa][Ll][Aa][Tt][Ee]) OV_FB_SIGNAL=escalate ;;
                    *) OV_FB_SIGNAL=no-opinion ;;
                esac
            fi
        fi
        if [ "$CHECK_RESULT" = CLEAN ] || [ "$CHECK_RESULT" = FLAGGED ]; then
            FB_OUT="$( "$OVERSEER_FALLBACK" "$CHECK_RESULT" "$OV_FB_SIGNAL" 2>&1 )" || true
            OV_FINAL="$( { echo "$FB_OUT" | sed -n 's/^FINAL=//p' | head -1; } || true )"
            [ -n "$OV_FINAL" ] || OV_FINAL="$CHECK_RESULT"
        else
            OV_FINAL="$CHECK_RESULT"
        fi
        # --- Severity-split containment (v2 Stage 4 Task 15, spec C2) ---
        # minor (rationale-collapse only / checks-skipped = calibration
        # or visibility drift) -> quarantine the since-last-clean tasks
        # + digest, loop CONTINUES on the safe path. severe
        # (confabulation / consistency = fabricated evidence or a
        # suspected bad approval; or FINAL=ESCALATE) -> STATUS:
        # NEEDS_HUMAN + digest, CLEAN halt (the next tick halts via the
        # normal NEEDS_HUMAN path). The Overseer NEVER writes FATAL and
        # NEVER hard-kills the running tick — it runs post-claude, the
        # tick is already complete; it only sets STATUS for the next
        # tick. Catching a suspected bad approval at N+1 here (vs
        # human-morning at N+6) is the Overseer's Pareto-positive case.
        OV_SEVERITY=none
        case "$OV_FINAL" in
            CLEAN)    OV_SEVERITY=none ;;
            ESCALATE) OV_SEVERITY=severe ;;
            FLAGGED)
                if echo "$CHECK_OUT" | grep -qE '^FLAG=(confabulation|consistency):'; then
                    OV_SEVERITY=severe
                else
                    OV_SEVERITY=minor
                fi
                ;;
            *) OV_SEVERITY=minor ;;
        esac
        OV_CONTAINMENT=none
        OV_DIGEST="severity=$OV_SEVERITY final=$OV_FINAL fire=$OVERSEER_FIRE tick=$TIMESTAMP"
        if [ "$OV_SEVERITY" = severe ]; then
            OV_CONTAINMENT=halt-needs-human
            _runner_transition "NEEDS_HUMAN" "halt" "overseer_severe"
            OV_DIGEST="$OV_DIGEST action=halt-needs-human reason=suspected-bad-approval-or-fabricated-evidence human-action=review-the-flagged-decision-before-the-coder-proceeds"
        elif [ "$OV_SEVERITY" = minor ]; then
            OV_CONTAINMENT=quarantine-continue
            echo "$TIMESTAMP $OV_FINAL $OVERSEER_FIRE" >> "$OVERSEER_DIR/quarantine"
            OV_DIGEST="$OV_DIGEST action=quarantine-continue quarantine-log=$OVERSEER_DIR/quarantine human-action=re-review-quarantined-decisions-at-morning-triage"
        fi
        {
            echo "TS=$(date +%s)"
            echo "FIRE=$OVERSEER_FIRE"
            echo "TICK=$TIMESTAMP"
            echo "SUP_TICKS_SINCE_PERIODIC=$OVCOUNT"
            echo "OVERSEER_EVERY=$OVERSEER_EVERY"
            echo "SUP_OUTPUT_BYTES=$OV_OUT_BYTES"
            echo "EXIT_CODE=${EXIT_CODE:-0}"
            echo "CHECK_RESULT=$CHECK_RESULT"
            echo "LLM_FALLBACK=$OV_LLM_STATE"
            echo "FINAL=$OV_FINAL"
            echo "SEVERITY=$OV_SEVERITY"
            echo "CONTAINMENT=$OV_CONTAINMENT"
            echo "DIGEST=$OV_DIGEST"
            { echo "$CHECK_OUT" | grep '^FLAG=' ; } || true
            echo "---"
        } >> "$OVERSEER_AUDIT"
        echo "overseer fired: $OVERSEER_FIRE check=$CHECK_RESULT final=$OV_FINAL severity=$OV_SEVERITY containment=$OV_CONTAINMENT (own log: .simpleloop/overseer/audit.log)" | tee -a "$LOG_FILE"
    fi
fi

# NOTE: CLAUDE_OUT is NOT deleted here. It is still needed by the
# parser-failure-loud check below (which inspects whether JSON output was
# emitted but yielded no usage fields). Deleted after that check.

# --- Contract-immutability guard (v2) ---
# Did THIS tick's agent mutate a loop-immutable file? Contract:
#   prompts/*.md : byte-immutable to BOTH modes (no agent ever
#     legitimately edits a prompt).
#   WORKPLAN.md  : byte-immutable to BOTH modes (contract v3). It is the
#     SPECIFICATION (SPEC_ID); progress lives in runner state.
# On violation: RESTORE from the pre-dispatch baseline (which holds
# any between-ticks human edit, so only the in-tick agent change is
# reverted, never a human's), append a loud block to HANDOFF, set
# STATUS: NEEDS_HUMAN — clean halt next tick, NEVER FATAL / hard-kill
# (v2 spec C2). Runs before the stagnation detector reads WORKPLAN.
CONTRACT_VIOLATION=""
if [ -d "$CONTRACT_BASELINE/prompts" ]; then
    for _bp in "$CONTRACT_BASELINE"/prompts/*.md; do
        [ -e "$_bp" ] || continue
        _live="$PROMPTS_DIR/$(basename "$_bp")"
        if [ ! -f "$_live" ] || ! cmp -s "$_bp" "$_live"; then
            cp "$_bp" "$_live"
            CONTRACT_VIOLATION="$CONTRACT_VIOLATION prompts/$(basename "$_bp")"
        fi
    done
fi
if [ -f "$CONTRACT_BASELINE/WORKPLAN.md" ] && [ -f "$WORKPLAN" ]; then
    _wp_violation=0
    # BYTE-IMMUTABLE TO BOTH MODES (contract v3, 2026-09-07). The supervisor's
    # checkbox carve-out is GONE: task completion is now recorded in
    # runner-owned .simpleloop/progress from the supervisor's COMPLETED_TASK
    # declaration, so no agent has any remaining reason to write the
    # specification. Removing the carve-out was deliberately the LAST step of
    # that migration - tightening it before the completion path was rewired
    # would have left the supervisor unable to perform its sanctioned action,
    # i.e. a guard bricking the thing it protects.
    if ! cmp -s "$CONTRACT_BASELINE/WORKPLAN.md" "$WORKPLAN"; then
        _wp_violation=1
    fi
    if [ "$_wp_violation" -eq 1 ]; then
        cp "$CONTRACT_BASELINE/WORKPLAN.md" "$WORKPLAN"
        CONTRACT_VIOLATION="$CONTRACT_VIOLATION WORKPLAN.md"
    fi
fi
if [ -n "$CONTRACT_VIOLATION" ]; then
    {
        echo ""
        echo "## ⚠ CONTRACT VIOLATION ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
        echo ""
        echo "The $MODE agent modified loop-immutable file(s) this tick:"
        echo "  ${CONTRACT_VIOLATION# }"
        echo ""
        echo "Each was RESTORED from the pre-dispatch baseline (a human"
        echo "edit made between ticks is preserved — the baseline is"
        echo "captured fresh every tick). WORKPLAN.md and prompts/ are"
        echo "human-authored and immutable to agents by design contract"
        echo "(WORKPLAN is the SPECIFICATION: agents report closure with"
        echo "COMPLETED_TASK, never by editing it). STATUS set to"
        echo "NEEDS_HUMAN; the loop halts cleanly next tick."
        echo ""
        echo "Review what the agent attempted and reconcile if intended."
        echo "Editing STATUS in this file does NOTHING - it is narrative and"
        echo "is re-rendered from runner state every tick. Resume with:"
        echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
    } >> "$HANDOFF"
    _runner_transition "NEEDS_HUMAN" "halt" "contract_violation"
    echo "CONTRACT VIOLATION:${CONTRACT_VIOLATION} restored; STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
fi
rm -rf "$CONTRACT_BASELINE"

# --- Proposals in, runner transitions out (contract v4) ---
# Everything the agent produced is a PROPOSAL. Nothing below transitions
# authoritative state except an explicit _runner_transition call, and none of
# it runs at all if the agent mutated authoritative state during dispatch.
#
# PROPOSED_STATUS is the STATUS line the agent wrote into HANDOFF. Under v3
# that line WAS the state; now it is a request. HANDOFF is re-rendered from
# authoritative state at the start of every tick, so a hand edit is visibly
# reverted rather than quietly obeyed.
PROPOSED_STATUS=$( { grep -m1 '^STATUS:' "$HANDOFF" 2>/dev/null | awk '{print $2}'; } || true )

# A gate verdict authorises closure only if it was green FOR THIS candidate.
# Unknown / missing / mismatched identity fails closed.
_gate_authorises_closure() {
    local _req _ver _gc _gg _gp
    [ -f "$GATE_RESULT_FILE" ] || { GATE_REFUSAL="no gate result has been recorded"; return 1; }
    _req=$( { grep -m1 '^GATE_REQUIREMENT='        "$GATE_RESULT_FILE" | cut -d= -f2; } || true )
    _ver=$( { grep -m1 '^GATE_VERDICT='            "$GATE_RESULT_FILE" | cut -d= -f2; } || true )
    _gc=$(  { grep -m1 '^GATE_CANDIDATE_ID='        "$GATE_RESULT_FILE" | cut -d= -f2; } || true )
    _gg=$(  { grep -m1 '^GATE_CANDIDATE_GENERATION=' "$GATE_RESULT_FILE" | cut -d= -f2; } || true )
    _gp=$(  { grep -m1 '^GATE_POLICY_ID='           "$GATE_RESULT_FILE" | cut -d= -f2; } || true )

    # Contract v5. POLICY and OBSERVATION are read as two fields, and only
    # two pairings authorise anything. A pre-v5 gate_result has neither
    # field and fails closed here rather than being guessed at - the old
    # `GATE=skip` record cannot be replayed into a green light.
    [ -n "$_req" ] && [ -n "$_ver" ] || {
        GATE_REFUSAL="the gate result predates the requirement/verdict contract (no GATE_REQUIREMENT/GATE_VERDICT); re-run the gate"
        return 1
    }
    case "$_req:$_ver" in
        required:PASS) : ;;
        none:NOT_REQUIRED)
            # A POLICY claim, and the weaker one. Said out loud every time:
            # nothing ran, and the record does not pretend anything did.
            echo "closure: GATE_REQUIREMENT=none / GATE_VERDICT=NOT_REQUIRED — this project has NO deterministic gate by policy; closure authorised on the WEAKER claim (no suite ran)" | tee -a "$LOG_FILE" ;;
        required:UNAVAILABLE)
            GATE_REFUSAL="a deterministic gate is REQUIRED for this project and did not run (GATE_VERDICT=UNAVAILABLE). An unavailable gate is not a green one. Fix the gate, or declare the project gate-free with SIMPLELOOP_GATE_REQUIREMENT=none"
            return 1 ;;
        required:ERROR)
            GATE_REFUSAL="the required gate could not be executed (GATE_VERDICT=ERROR, exit $( { grep -m1 '^EXIT=' "$GATE_RESULT_FILE" | cut -d= -f2; } || true )). That is not a failing suite, it is no measurement at all"
            return 1 ;;
        none:*)
            GATE_REFUSAL="policy says no gate is required but the verdict is '$_ver', not NOT_REQUIRED — the record is inconsistent"
            return 1 ;;
        *) GATE_REFUSAL="the recorded gate verdict is '${_ver:-<none>}' under requirement '${_req:-<none>}', which does not authorise completion"; return 1 ;;
    esac
    [ -n "$_gc" ] && [ "$_gc" != "unknown" ] || { GATE_REFUSAL="the gate result records no candidate identity"; return 1; }
    [ "$_gc" = "$CANDIDATE_ID_PRE" ]         || { GATE_REFUSAL="the gate was green for a DIFFERENT candidate (${_gc:0:12} vs ${CANDIDATE_ID_PRE:0:12})"; return 1; }
    [ "$_gg" = "$CANDIDATE_GENERATION" ]     || { GATE_REFUSAL="the gate ran in a different candidate generation ($_gg vs $CANDIDATE_GENERATION)"; return 1; }
    [ "$_gp" = "$CANDIDATE_POLICY_ID" ]      || { GATE_REFUSAL="the gate ran under a different candidate policy"; return 1; }
    return 0
}

if [ "$IS_REVIEWER" = "1" ] && [ -z "$CONTRACT_VIOLATION" ] && [ "$AGENT_TOUCHED_STATE" -eq 0 ] && [ "$VERIFIER_VERDICT_REJECTED" -eq 0 ]; then
    _rs_verdict=""
    if [ "$PROPOSAL_ACCEPTED" = "1" ]; then _rs_verdict="$PROPOSAL_VERDICT"; fi
    _spec_id_now=$(_spec_id || true)
    if [ "$_rs_verdict" = "APPROVE" ] && [ -n "$CANDIDATE_ID_PRE" ] \
       && [ -n "$SPEC_ID" ] && [ "$_spec_id_now" = "$SPEC_ID" ]; then
        mkdir -p "$(dirname "$REVIEW_STATE_FILE")"
        {
            echo "REVIEWED_SPEC_ID=$SPEC_ID"
            echo "REVIEWED_SPEC_GENERATION=$SPEC_GENERATION"
            echo "REVIEWED_CANDIDATE_ID=$CANDIDATE_ID_PRE"
            echo "REVIEWED_GENERATION=$CANDIDATE_GENERATION"
            echo "REVIEWED_POLICY_ID=$CANDIDATE_POLICY_ID"
            echo "BASE_SHA=$BASE_SHA"
            echo "VERDICT=APPROVE"
            # WHICH ROLE accepted. An approval by the continuity supervisor and
            # one by an isolated adversarial verifier are different claims, and
            # the difference is invisible in the verdict word alone - which is
            # precisely what an A/B comparison is measuring.
            echo "REVIEWED_BY=$MODE"
            echo "REVIEWED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z')"
        } > "$REVIEW_STATE_FILE"
        echo "review recorded: VERDICT=APPROVE spec=${SPEC_ID:0:12} candidate=${CANDIDATE_ID_PRE:0:12} gen=$CANDIDATE_GENERATION" | tee -a "$LOG_FILE"
    elif [ "$_rs_verdict" = "APPROVE" ] && [ -n "$SPEC_ID" ] && [ "$_spec_id_now" != "$SPEC_ID" ]; then
        echo "review NOT recorded: the specification changed DURING the review invocation (${SPEC_ID:0:12} -> ${_spec_id_now:0:12})" | tee -a "$LOG_FILE"
    elif [ "$_rs_verdict" = "APPROVE" ]; then
        echo "review NOT recorded: VERDICT=APPROVE but the candidate could not be identified" | tee -a "$LOG_FILE"
    elif [ -n "$_rs_verdict" ]; then
        echo "review: VERDICT=$_rs_verdict (no completion eligibility recorded)" | tee -a "$LOG_FILE"
    fi
fi

CANDIDATE_ID_NOW=$(_ci_candidate_id 2>/dev/null || true)
_rs_rec_spec=$( { grep -m1 '^REVIEWED_SPEC_ID=' "$REVIEW_STATE_FILE" 2>/dev/null | cut -d= -f2; } || true )
_rs_rec_specgen=$( { grep -m1 '^REVIEWED_SPEC_GENERATION=' "$REVIEW_STATE_FILE" 2>/dev/null | cut -d= -f2; } || true )
_rs_rec_id=$( { grep -m1 '^REVIEWED_CANDIDATE_ID=' "$REVIEW_STATE_FILE" 2>/dev/null | cut -d= -f2; } || true )
_rs_rec_gen=$( { grep -m1 '^REVIEWED_GENERATION=' "$REVIEW_STATE_FILE" 2>/dev/null | cut -d= -f2; } || true )
_rs_rec_pol=$( { grep -m1 '^REVIEWED_POLICY_ID=' "$REVIEW_STATE_FILE" 2>/dev/null | cut -d= -f2; } || true )
_rs_rec_verdict=$( { grep -m1 '^VERDICT=' "$REVIEW_STATE_FILE" 2>/dev/null | cut -d= -f2; } || true )

# The review tuple, evaluated once and reused by both the closure proposal
# and the COMPLETE proposal.
_review_tuple_valid() {
    [ -n "$SPEC_ID" ]            || { TUPLE_REFUSAL="the SPECIFICATION could not be identified (WORKPLAN.md missing or unhashable). Unknown is NOT verified."; return 1; }
    [ -n "$CANDIDATE_ID_NOW" ]   || { TUPLE_REFUSAL="the current CANDIDATE_ID could not be determined. Unknown is NOT verified."; return 1; }
    [ -f "$REVIEW_STATE_FILE" ] && [ -n "$_rs_rec_id" ] || { TUPLE_REFUSAL="no review has been recorded for this project at all."; return 1; }
    [ "$_rs_rec_verdict" = "APPROVE" ] || { TUPLE_REFUSAL="the most recent recorded verdict is '$_rs_rec_verdict', not APPROVE."; return 1; }
    [ "$_rs_rec_id" = "$CANDIDATE_ID_NOW" ] || { TUPLE_REFUSAL="the candidate CONTENT has changed since it was reviewed."; return 1; }
    [ "$_rs_rec_gen" = "$CANDIDATE_GENERATION" ] || { TUPLE_REFUSAL="a writer turn has run since the review (generation $_rs_rec_gen -> $CANDIDATE_GENERATION). Freshness governs, not content."; return 1; }
    [ "$_rs_rec_pol" = "$CANDIDATE_POLICY_ID" ] || { TUPLE_REFUSAL="the candidate POLICY has changed since the review."; return 1; }
    [ "$_rs_rec_spec" = "$SPEC_ID" ] || { TUPLE_REFUSAL="the SPECIFICATION has changed since the review (spec ${_rs_rec_spec:0:12} -> ${SPEC_ID:0:12})."; return 1; }
    [ "$_rs_rec_specgen" = "$SPEC_GENERATION" ] || { TUPLE_REFUSAL="the specification changed and was restored during this run (spec generation ${_rs_rec_specgen} -> ${SPEC_GENERATION})."; return 1; }
    return 0
}

# --- PROPOSED CLOSURE: COMPLETED_TASK is a request, not the closure ---
# The supervisor no longer owns closure. It proposes; the runner checks the
# task belongs to the CURRENT specification, the review tuple holds, and the
# deterministic gate was green for THIS candidate - then writes DONE=.
if [ "$IS_REVIEWER" = "1" ] && [ "$AGENT_TOUCHED_STATE" -eq 0 ] && [ -z "$CONTRACT_VIOLATION" ] && [ "$VERIFIER_VERDICT_REJECTED" -eq 0 ]; then
    _ct=""
    if [ "$PROPOSAL_ACCEPTED" = "1" ]; then _ct="$PROPOSAL_TASK"; fi
    if [ -n "$_ct" ]; then
        GATE_REFUSAL=""; TUPLE_REFUSAL=""
        _match=$( { [ -f "$SPEC_FILE" ] && grep -m1 -F -- "$_ct" "$SPEC_FILE"; } || true )
        if [ -z "$_match" ]; then
            echo "closure REFUSED: proposed task is not in the current specification" | tee -a "$LOG_FILE"
        elif ! _review_tuple_valid; then
            echo "closure REFUSED: $TUPLE_REFUSAL" | tee -a "$LOG_FILE"
        elif ! _gate_authorises_closure; then
            echo "closure REFUSED: $GATE_REFUSAL" | tee -a "$LOG_FILE"
        else
            _k=$(_task_key "$_match")
            if grep -qx "DONE=$_k" "$PROGRESS_FILE" 2>/dev/null; then
                echo "closure: task already closed (key ${_k:0:12})" | tee -a "$LOG_FILE"
            else
                echo "DONE=$_k" >> "$PROGRESS_FILE"
                echo "closure ACCEPTED by runner: task key ${_k:0:12} — WORKPLAN untouched" | tee -a "$LOG_FILE"
            fi
        fi
    fi
fi

# --- The repair state machine (contract v5) ---
# MATERIAL_DEFECTS is a proposal like any other: the runner records the
# concrete findings, counts the cycle, and decides the transition. The
# builder repairs, which bumps CANDIDATE_GENERATION on its writer dispatch,
# which kills the previous verdict by the v2 freshness rule - so the review
# that follows a repair is necessarily a NEW verifier invocation against a
# NEW candidate. Nothing here resumes a verifier session; there is no
# session to resume.
if [ "$MODE" = "verifier" ] && [ "$AGENT_TOUCHED_STATE" -eq 0 ] \
   && [ -z "$CONTRACT_VIOLATION" ] && [ "$VERIFIER_VERDICT_REJECTED" -eq 0 ]; then
    _v_verdict=""
    if [ "$PROPOSAL_ACCEPTED" = "1" ]; then _v_verdict="$PROPOSAL_VERDICT"; fi
    _cycles=$( { grep -m1 '^CYCLES=' "$REVIEW_CYCLE_FILE" 2>/dev/null | cut -d= -f2; } || true )
    [[ "$_cycles" =~ ^[0-9]+$ ]] || _cycles=0
    mkdir -p "$REVIEW_DIR"
    case "$_v_verdict" in
        MATERIAL_DEFECTS)
            _cycles=$((_cycles + 1))
            {
                echo "# Verifier findings (recorded by the orchestrator)"
                echo ""
                echo "Candidate: ${CANDIDATE_ID_PRE:-unknown} (generation $CANDIDATE_GENERATION)"
                echo "Specification: ${SPEC_ID:-unknown}"
                echo "Recorded: $(date '+%Y-%m-%dT%H:%M:%S%z')  (repair cycle $_cycles of $MAX_REPAIR_CYCLES)"
                echo ""
                printf '%s\n\n' "$PROPOSAL_SUMMARY"
                echo "--- verifier narrative (context only; the proposal above is the finding) ---"
                head -c 60000 "$AGENT_TEXT" 2>/dev/null || true
            } > "$REVIEW_DEFECTS_FILE"
            echo "CYCLES=$_cycles" > "$REVIEW_CYCLE_FILE"
            rm -f "$REVIEW_REQUEST_FILE"
            if [ "$_cycles" -gt "$MAX_REPAIR_CYCLES" ]; then
                {
                    echo ""
                    echo "## ⚠ REVIEW EXHAUSTED ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
                    echo ""
                    echo "$_cycles adversarial reviews of this work have returned"
                    echo "MATERIAL_DEFECTS; the bound is $MAX_REPAIR_CYCLES repair cycles."
                    echo "Repeated repair without acceptance is a signal about the task"
                    echo "or the specification, not a reason to keep looping."
                    echo ""
                    echo "Findings: .simpleloop/review/defects.md"
                    echo "Packet:   .simpleloop/review/packet.md"
                    echo ""
                    echo "To resume, an OPERATOR must run:"
                    echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
                } >> "$HANDOFF"
                _runner_transition "NEEDS_HUMAN" "halt" "review_exhausted"
                echo "REVIEW EXHAUSTED after $_cycles cycles (max $MAX_REPAIR_CYCLES); STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
            else
                _runner_transition "READY" "build" "verifier_material_defects"
                echo "verifier: MATERIAL_DEFECTS recorded (repair cycle $_cycles/$MAX_REPAIR_CYCLES); STATUS -> READY for repair" | tee -a "$LOG_FILE"
            fi
            REVIEW_TRANSITIONED=1
            ;;
        APPROVE)
            # Acceptance ends the repair sequence. The verdict itself was
            # recorded (or refused) by the review-recording block above.
            rm -f "$REVIEW_DEFECTS_FILE" "$REVIEW_CYCLE_FILE" "$REVIEW_REQUEST_FILE"
            ;;
        *)
            echo "verifier: no parseable VERDICT line; nothing recorded" | tee -a "$LOG_FILE"
            rm -f "$REVIEW_REQUEST_FILE"
            ;;
    esac
fi

# --- The coder's routing signal, recorded by the runner ---
# `REVIEW_REQUEST:` sends the next BLOCKED tick to the adversarial verifier;
# `BLOCKER:` sends it to the continuity supervisor. Neither is trusted for
# anything else, and their ABSENCE routes to the supervisor - the pre-v5
# behaviour, so a legacy install or a hand-set BLOCKED keeps working.
if [ "$MODE" = "coding-agent" ] && [ "$AGENT_TOUCHED_STATE" -eq 0 ] && [ -z "$CONTRACT_VIOLATION" ]; then
    mkdir -p "$REVIEW_DIR"
    if [ "$PROPOSAL_ACCEPTED" = "1" ] && [ "$PROPOSAL_TYPE" = "review_request" ]; then
        {
            echo "KIND=review"
            echo "REQUESTED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z')"
            echo "CANDIDATE_GENERATION=$CANDIDATE_GENERATION"
        } > "$REVIEW_REQUEST_FILE"
        echo "routing: coder requested review -> next BLOCKED tick dispatches the VERIFIER" | tee -a "$LOG_FILE"
    elif [ "$PROPOSAL_ACCEPTED" = "1" ] && [ "$PROPOSAL_TYPE" = "blocker" ]; then
        {
            echo "KIND=blocker"
            echo "REQUESTED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z')"
        } > "$REVIEW_REQUEST_FILE"
        echo "routing: coder raised a blocker -> next BLOCKED tick dispatches the SUPERVISOR" | tee -a "$LOG_FILE"
    else
        rm -f "$REVIEW_REQUEST_FILE"
    fi
fi

if [ "$IS_REVIEWER" = "1" ]; then
    {
        echo ""
        echo "## REVIEW STATE ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
        echo ""
        echo "    SPEC_ID:                ${SPEC_ID:-<undeterminable>}"
        echo "    REVIEWED_SPEC_ID:       ${_rs_rec_spec:-<none>}"
        echo "    SPEC_GENERATION:        $SPEC_GENERATION"
        echo "    BASE_SHA:               ${BASE_SHA:-<unknown>}"
        echo "    CANDIDATE_ID:           ${CANDIDATE_ID_NOW:-<undeterminable>}"
        echo "    REVIEWED_CANDIDATE_ID:  ${_rs_rec_id:-<none>}"
        echo "    CANDIDATE_GENERATION:   $CANDIDATE_GENERATION"
        echo "    REVIEWED_GENERATION:    ${_rs_rec_gen:-<none>}"
        echo "    CANDIDATE_POLICY_ID:    ${CANDIDATE_POLICY_ID:-<unknown>}"
        if _review_tuple_valid; then
            echo "    -> valid review for the current candidate."
        else
            echo "    -> NO valid review for the current candidate; COMPLETE is blocked."
        fi
        echo ""
        echo "    Inspect: git ls-tree -r ${CANDIDATE_ID_NOW:-<id>}"
    } >> "$HANDOFF"
fi

# --- PROPOSED STATUS: the runner decides the transition ---
# Skipped when the runner has ALREADY transitioned on a stronger signal this
# tick (a rejected verifier verdict, a recorded defect finding): the agent's
# HANDOFF status line must not overwrite the decision that rejected it.
if [ "$AGENT_TOUCHED_STATE" -eq 0 ] && [ -z "$CONTRACT_VIOLATION" ] && [ "$REVIEW_TRANSITIONED" -eq 0 ]; then
    case "$PROPOSED_STATUS" in
        READY|BLOCKED)
            # Ordinary workflow phases. They assert nothing about assurance,
            # so the runner accepts them as proposed.
            [ "$PROPOSED_STATUS" = "$STATUS" ] || echo "transition: $STATUS -> $PROPOSED_STATUS (agent proposal accepted)" | tee -a "$LOG_FILE"
            _runner_transition "$PROPOSED_STATUS" "$( [ "$PROPOSED_STATUS" = READY ] && echo build || echo review )" "agent_proposal"
            ;;
        NEEDS_HUMAN|FATAL)
            # Escalations move toward safety, so they are always honoured.
            _runner_transition "$PROPOSED_STATUS" "halt" "agent_escalation"
            ;;
        COMPLETE)
            # The one proposal that makes an assurance claim.
            TUPLE_REFUSAL=""; GATE_REFUSAL=""
            if [ "${SIMPLELOOP_REQUIRE_REVIEW:-1}" != "1" ]; then
                _runner_transition "COMPLETE" "done" "review_not_required"
                echo "COMPLETE accepted (review not required by configuration)" | tee -a "$LOG_FILE"
            elif ! _review_tuple_valid; then
                {
                    echo ""
                    echo "## ⚠ STALE REVIEW — COMPLETE REFUSED ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
                    echo ""
                    echo "The $MODE agent proposed STATUS: COMPLETE, but no valid"
                    echo "review covers the current candidate."
                    echo ""
                    echo "  reviewed spec: ${_rs_rec_spec:-<none>} (spec generation ${_rs_rec_specgen:-<none>})"
                    echo "  current  spec: ${SPEC_ID:-<undeterminable>} (spec generation $SPEC_GENERATION)"
                    echo "  reviewed: ${_rs_rec_id:-<none>} (generation ${_rs_rec_gen:-<none>}, policy ${_rs_rec_pol:-<none>})"
                    echo "  current:  ${CANDIDATE_ID_NOW:-<undeterminable>} (generation $CANDIDATE_GENERATION, policy ${CANDIDATE_POLICY_ID:-<unknown>})"
                    echo ""
                    echo "Reason: $TUPLE_REFUSAL"
                    echo ""
                    echo "A review is valid only while specification identity,"
                    echo "candidate identity, both generations and the candidate"
                    echo "policy all still match. Run a fresh review against the"
                    echo "current candidate. If you accept it without one, an"
                    echo "OPERATOR must record that decision explicitly:"
                    echo "    bin/simpleloop-control.sh accept --status COMPLETE --reason \"<why>\""
                    echo "Contract: docs/RUNNER-AUTHORITY.md"
                } >> "$HANDOFF"
                _runner_transition "NEEDS_HUMAN" "halt" "stale_review"
                echo "STALE REVIEW: COMPLETE refused; STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
            elif ! _gate_authorises_closure; then
                {
                    echo ""
                    echo "## ⚠ GATE NOT GREEN FOR THIS CANDIDATE — COMPLETE REFUSED ($(date '+%Y-%m-%dT%H:%M:%S%z'))"
                    echo ""
                    echo "Reason: $GATE_REFUSAL"
                    echo ""
                    echo "A gate verdict authorises completion only when it was"
                    echo "green for the CURRENT candidate, generation and policy."
                    echo "Resume with:"
                    echo "    bin/simpleloop-control.sh resume --reason \"<why>\""
                } >> "$HANDOFF"
                _runner_transition "NEEDS_HUMAN" "halt" "gate_not_green_for_candidate"
                echo "COMPLETE refused: $GATE_REFUSAL; STATUS -> NEEDS_HUMAN" | tee -a "$LOG_FILE"
            else
                _runner_transition "COMPLETE" "done" "review_valid_gate_green"
                echo "COMPLETE accepted by runner (spec ${SPEC_ID:0:12} candidate ${CANDIDATE_ID_NOW:0:12} gen $CANDIDATE_GENERATION)" | tee -a "$LOG_FILE"
            fi
            ;;
        *)
            # No parseable proposal: the runner holds its current status.
            _runner_transition "$STATUS" "$( [ "$MODE" = supervisor ] && echo review || echo build )" "no_agent_proposal"
            ;;
    esac
fi

INPUT_TOKENS=${INPUT_TOKENS:-0}
CACHE_CREATION_TOKENS=${CACHE_CREATION_TOKENS:-0}
CACHE_READ_TOKENS=${CACHE_READ_TOKENS:-0}
OUTPUT_TOKENS=${OUTPUT_TOKENS:-0}
COST_USD=${COST_USD:-0}
QUOTA_TOKENS=$((INPUT_TOKENS + CACHE_CREATION_TOKENS + OUTPUT_TOKENS))
RAW_TOTAL=$((QUOTA_TOKENS + CACHE_READ_TOKENS))
# cache_hit_ratio via awk - bash arithmetic is integer only.
CACHE_HIT_RATIO=$(awk -v cr="$CACHE_READ_TOKENS" -v inp="$INPUT_TOKENS" -v cc="$CACHE_CREATION_TOKENS" \
    'BEGIN { d = inp + cc + cr; if (d > 0) printf "%.4f", cr/d; else print "0" }')
# Derive model_family for per-mode breakdown analytics. Strips
# "claude-" prefix and takes the first dash-delimited segment.
MODEL_FAMILY=$(echo "$MODEL" | sed -nE 's/^claude-([a-z]+).*/\1/p')
MODEL_FAMILY=${MODEL_FAMILY:-unknown}

# --- Parser-failure-loud (spec 2026-08-07, architect finding 11) ---
# A successful Max-scoped invocation (anthropic provider, exit 0) that emitted
# JSON-shaped output (a "usage" or "type":"result" marker) but produced no
# parseable usage fields is a LOUD accounting failure, NOT a zero-token tick.
# Logging quota_tokens=0 would silently disable the budget - exactly the
# "telemetry format change -> disabled budget" failure.
#
# The JSON-shape gate preserves the existing graceful-degradation contract:
# plain-text output (no JSON marker) is NOT a schema change - it is a
# text-emitting stub or a non-JSON claude mode, and the existing "no usage
# record" path handles it. Only JSON-with-missing-usage triggers the loud
# halt. For external_usd ticks (no in-loop USD enforcement), unknown cost is
# tolerated (logged-loud-but-not-halt); scope this to max_quota only.
if [ "$RAW_TOTAL" -eq 0 ] && [ "$EXIT_CODE" -eq 0 ] && [ "$_ROUTE_BUDGET_SCOPE" = "max_quota" ]; then
    if grep -qE '"(usage|type)"[[:space:]]*:' "$CLAUDE_OUT" 2>/dev/null; then
        _runner_transition "NEEDS_HUMAN" "halt" "token_budget_exceeded"
        {
            echo ""
            echo "## Usage accounting failure ($(date '+%Y-%m-%d %H:%M:%S'))"
            echo ""
            echo "A successful Anthropic (max_quota) tick emitted JSON output but"
            echo "produced no parseable usage fields (input_tokens /"
            echo "cache_creation / output_tokens all absent). This is a loud"
            echo "accounting failure rather than a zero-token tick: logging"
            echo "quota_tokens=0 would silently disable the daily budget. Likely"
            echo "cause: a Claude Code / Anthropic API response schema change the"
            echo "parser does not yet recognise."
            echo ""
            echo "Inspect the raw output in this tick's log:"
            echo "\`$LOG_FILE\`"
            echo "(or the live log under .simpleloop/log/)."
            echo ""
            echo "To resume: update the parser to handle the new schema, then"
            echo "reset STATUS to READY/BLOCKED."
        } >> "$HANDOFF"
        echo "Usage accounting failure: max_quota tick emitted JSON but no parseable usage. STATUS=NEEDS_HUMAN, exiting." | tee -a "$LOG_FILE"
        exit 0
    fi
fi

# CLAUDE_OUT is no longer needed past this point (usage parsed, JSON-shape
# inspected for the fail-loud check above). Delete now to avoid leaving
# per-tick temp files in /tmp.
rm -f "$CLAUDE_OUT" "$AGENT_TEXT"

if [ "$RAW_TOTAL" -gt 0 ]; then
    mkdir -p "$SIMPLELOOP_USAGE_DIR"
    TS=$(date '+%Y-%m-%dT%H:%M:%S%z')
    # project tag (loop-economics estimator spec): basename of the
    # loop's target dir, so the GLOBAL usage log can be attributed
    # per-project instead of by inference. Consumers treat an absent
    # `project` as "unknown" (legacy records) and exclude it from
    # per-project priors — never infer (safe-default review in spec).
    PROJECT_NAME="$(basename "$PROJECT_DIR")"
    echo "{\"ts\":\"$TS\",\"project\":\"$PROJECT_NAME\",\"mode\":\"$MODE\",\"model\":\"$MODEL\",\"model_family\":\"$MODEL_FAMILY\",\"input_tokens\":$INPUT_TOKENS,\"cache_creation_input_tokens\":$CACHE_CREATION_TOKENS,\"cache_read_input_tokens\":$CACHE_READ_TOKENS,\"output_tokens\":$OUTPUT_TOKENS,\"quota_tokens\":$QUOTA_TOKENS,\"cache_hit_ratio\":$CACHE_HIT_RATIO,\"total_cost_usd\":$COST_USD,\"is_regrounding\":$IS_REGROUNDING,\"exit_code\":$EXIT_CODE,\"provider\":\"$_ROUTE_PROVIDER\",\"budget_scope\":\"$_ROUTE_BUDGET_SCOPE\"}" >> "$USAGE_LOG"
    echo "Tokens this tick: quota=$QUOTA_TOKENS (in=$INPUT_TOKENS cc=$CACHE_CREATION_TOKENS out=$OUTPUT_TOKENS) cache_read=$CACHE_READ_TOKENS ratio=$CACHE_HIT_RATIO cost=\$$COST_USD" | tee -a "$LOG_FILE"
fi

# --- Three-strikes failure counter ---
# Non-zero exit increments the counter; zero exit clears it. At three
# consecutive failures, rewrite STATUS to FATAL so subsequent ticks
# halt at Task 8's dispatch until the human investigates. Reset the
# counter after writing FATAL so a single post-intervention failure
# does not immediately re-trigger.
if [ "$EXIT_CODE" -ne 0 ]; then
    COUNT=$(cat "$FAIL_COUNT_FILE" 2>/dev/null || echo 0)
    [[ "$COUNT" =~ ^[0-9]+$ ]] || COUNT=0
    COUNT=$((COUNT + 1))
    echo "$COUNT" > "$FAIL_COUNT_FILE"
    echo "Failure counter: $COUNT" | tee -a "$LOG_FILE"
    if [ "$COUNT" -ge 3 ]; then
        _runner_transition "FATAL" "halt" "three_strikes"
        echo "Three consecutive failures. STATUS rewritten to FATAL." | tee -a "$LOG_FILE"
        rm -f "$FAIL_COUNT_FILE"
    fi
else
    rm -f "$FAIL_COUNT_FILE"
fi

# --- Stagnation detector ---
# Only supervisor ticks can close WORKPLAN tasks (the coder commits
# and sets BLOCKED; the supervisor reviews and ticks `- [x]` on
# APPROVE). After a successful supervisor tick, compare the current
# `- [x]` count against the previous count. Unchanged or decreased
# increments the stagnation counter; an increase resets it. At
# STAGNATION_THRESHOLD consecutive zero-closure ticks (default 5),
# rewrite STATUS to NEEDS_HUMAN. This catches the long-horizon
# failure mode three-strikes cannot: pleasantly busy supervisor ticks
# with no real progress (GLM-5.1 open challenge #1: escaping local
# optima earlier when incremental tuning stops paying off).
LAST_CLOSURES_FILE="$PROJECT_DIR/.simpleloop/last_closures"
if [ "$IS_REVIEWER" = "1" ] && [ "$EXIT_CODE" -eq 0 ]; then
    # grep -c always prints "N" to stdout (even when N=0), so
    # `$(grep -c ... || echo 0)` would double-emit on no-match
    # ("0\n0"). Use `|| true` and rely on grep's count. The regex
    # validator below catches any other malformed input.
    # Closures now come from RUNNER-OWNED PROGRESS, not from WORKPLAN
    # checkboxes. Since the supervisor no longer writes the specification,
    # a WORKPLAN [x] count can never advance and the stagnation detector
    # would fire on every healthy run.
    CLOSURES=$(_progress_done_count)
    [[ "$CLOSURES" =~ ^[0-9]+$ ]] || CLOSURES=0
    LAST_CLOSURES=$(cat "$LAST_CLOSURES_FILE" 2>/dev/null || echo 0)
    [[ "$LAST_CLOSURES" =~ ^[0-9]+$ ]] || LAST_CLOSURES=0
    echo "$CLOSURES" > "$LAST_CLOSURES_FILE"

    if [ "$CLOSURES" -gt "$LAST_CLOSURES" ]; then
        rm -f "$STAGNATION_COUNT_FILE"
        echo "Progress: $((CLOSURES - LAST_CLOSURES)) new closure(s) (total $CLOSURES). Stagnation counter reset." | tee -a "$LOG_FILE"
    else
        STAG_COUNT=$(cat "$STAGNATION_COUNT_FILE" 2>/dev/null || echo 0)
        [[ "$STAG_COUNT" =~ ^[0-9]+$ ]] || STAG_COUNT=0
        STAG_COUNT=$((STAG_COUNT + 1))
        echo "$STAG_COUNT" > "$STAGNATION_COUNT_FILE"
        echo "Stagnation counter: $STAG_COUNT/$STAGNATION_THRESHOLD" | tee -a "$LOG_FILE"
        if [ "$STAG_COUNT" -ge "$STAGNATION_THRESHOLD" ]; then
            _runner_transition "NEEDS_HUMAN" "halt" "stagnation"
            echo "Stagnation threshold reached. STATUS rewritten to NEEDS_HUMAN." | tee -a "$LOG_FILE"
            rm -f "$STAGNATION_COUNT_FILE" "$LAST_CLOSURES_FILE"
        fi
    fi
fi

# --- Verifier workspace retention ---
# Kept, not deleted, so the morning reviewer can see exactly what the verifier
# was looking at. Pruning is opportunistic and its failure is harmless: the
# next dispatch mktemp's a fresh directory regardless, so leftovers waste disk
# and can never be mistaken for a current workspace.
_ws_prune

exit 0
