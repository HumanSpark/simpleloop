#!/usr/bin/env bash
# File: bin/simpleloop-setup.sh
# Purpose: Initialise SimpleLoop in a target project directory.
# Project: simpleloop | Date: 2026-05-07
#
# Overview: Idempotent installer. Copies seed templates (HANDOFF,
# context, WORKPLAN, supervisor.md, coding-agent.md, verifier.md) into the target
# project, additively patches .claude/settings.json with the SimpleLoop
# permission set, generates a thin runner script under .simpleloop/,
# and installs a cron entry that fires the runner on the requested
# interval. Never overwrites existing files; rerun safely. Uses jq
# for JSON merging (spec Decision 15 — installer-only carve-out;
# the orchestrator and the generated runner remain bash-only).

set -euo pipefail

# --- Resolve script and template directories ---
# The installer needs templates/ alongside bin/ in the SimpleLoop repo.
# Resolve relative to this script's location so the install works from
# any working directory (cron line, hand-invoked, or sourced).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_DIR="$SCRIPT_DIR/../templates"

# --- Dependency check: jq is required for settings.json merging ---
# Decision 15 carves out jq for installer-time use only. Fail fast
# with a friendly hint rather than producing a half-installed project.
if ! command -v jq >/dev/null 2>&1; then
    echo "Error: jq is required for SimpleLoop's settings.json merge." >&2
    echo "Install via apt: sudo apt-get install jq" >&2
    echo "Or via brew on macOS: brew install jq" >&2
    exit 2
fi

usage() {
    cat >&2 <<EOF
Usage: $0 [--migrate] PROJECT_DIR [INTERVAL_MINUTES]

Arguments:
  PROJECT_DIR       Path to target project (created if missing).
  INTERVAL_MINUTES  Cron interval in minutes (default: 15).

Flags:
  --migrate   Repair invariants on a project that already has its own
              HANDOFF.md / WORKPLAN.md (e.g. authored before SimpleLoop
              was installed). Prepends 'STATUS: READY' if HANDOFF lacks
              a STATUS line; warns if WORKPLAN has no open tasks; warns
              if HANDOFF's '## Current task' references Task Ns that are
              not open in WORKPLAN. Never overwrites existing content.

Examples:
  $0 ~/sparkforge 15
  $0 --migrate ~/sparkforge 15
EOF
    exit 1
}

# --- Helper: build the SimpleLoop settings.json patch ---
# Reads templates/settings-patch.json (static allow + empty deny),
# computes the sibling-deny list at install time, and emits the
# combined patch on stdout. Sibling-deny mitigates Decision 14's
# cross-project context bleed: every direct child of $HOME *except*
# the target project itself becomes a Read deny pattern. If the
# target is not a direct child of $HOME, sibling-deny is skipped
# (no enclosing tree to lock down).
build_settings_patch() {
    local project_real="$1"
    local home_real
    home_real="$(cd "$HOME" && pwd)"

    local sibling_denies=()
    if [ "$(dirname "$project_real")" = "$home_real" ]; then
        local dir base
        while IFS= read -r -d '' dir; do
            base="$(basename "$dir")"
            # Skip hidden dirs (.config, .ssh, .cache, ...).
            [[ "$base" == .* ]] && continue
            # Skip the target project itself.
            [ "$dir" = "$project_real" ] && continue
            sibling_denies+=("Read($dir/**)")
        done < <(find "$home_real" -mindepth 1 -maxdepth 1 -type d -print0)
    fi

    # Convert sibling_denies to a JSON array (empty array if no entries).
    local denies_json
    if [ "${#sibling_denies[@]}" -gt 0 ]; then
        denies_json=$(printf '%s\n' "${sibling_denies[@]}" | jq -R . | jq -s .)
    else
        denies_json="[]"
    fi

    # Drop _comment, append computed denies, return the resulting patch.
    jq --argjson denies "$denies_json" '
        del(._comment) |
        .permissions.deny = (.permissions.deny + $denies)
    ' "$TEMPLATE_DIR/settings-patch.json"
}

# --- Helper: additively merge SimpleLoop's settings patch into target ---
# Idempotent (set-union). If target file does not exist, write the
# patch straight in. If it exists, union allow + deny arrays and
# preserve every other key. Output is sorted to keep diffs small on
# re-runs.
merge_settings_json() {
    local target_file="$1"
    local project_real="$2"

    local patch_file
    patch_file=$(mktemp --suffix=.json)
    build_settings_patch "$project_real" > "$patch_file"

    mkdir -p "$(dirname "$target_file")"

    if [ ! -f "$target_file" ]; then
        # Normalize allow/deny order (sorted, deduplicated) so the
        # initial write matches what merge_settings_json would produce
        # on a re-run. Without this, the second install would reorder
        # the arrays via `unique` and drift the file.
        jq '
            .permissions.allow = (.permissions.allow | unique) |
            .permissions.deny  = (.permissions.deny  | unique)
        ' "$patch_file" > "$target_file"
        echo "Created $target_file"
    else
        local merged
        merged=$(mktemp --suffix=.json)
        jq --slurpfile patch "$patch_file" '
            .permissions.allow = ((.permissions.allow // []) + $patch[0].permissions.allow | unique) |
            .permissions.deny  = ((.permissions.deny  // []) + $patch[0].permissions.deny  | unique)
        ' "$target_file" > "$merged"
        if cmp -s "$target_file" "$merged"; then
            echo ".claude/settings.json already up to date (no change)"
        else
            mv "$merged" "$target_file"
            echo "Patched $target_file (additive)"
        fi
        rm -f "$merged"
    fi
    rm -f "$patch_file"
}

# --- Helper: print effective permission summary ---
# T29: surface allow/deny counts after install so the human can
# sanity-check before the first cron tick. Warn loudly if the
# essential Edit allows are missing.
print_permission_summary() {
    local target_file="$1"

    if [ ! -f "$target_file" ]; then
        echo "  WARNING: $target_file does not exist after merge — investigate." >&2
        return
    fi

    local allow_count deny_count
    allow_count=$(jq '.permissions.allow | length' "$target_file" 2>/dev/null || echo 0)
    deny_count=$(jq '.permissions.deny  | length' "$target_file" 2>/dev/null || echo 0)
    echo "  allow rules: $allow_count"
    echo "  deny rules:  $deny_count"

    local missing=()
    local rule
    for rule in "Edit(HANDOFF.md)" "Edit(context.md)" "Edit(WORKPLAN.md)"; do
        if ! jq -e --arg r "$rule" '.permissions.allow | index($r)' "$target_file" >/dev/null 2>&1; then
            missing+=("$rule")
        fi
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        echo "  WARNING: the following allows are missing — the loop will not be able to update its state files:" >&2
        printf '    - %s\n' "${missing[@]}" >&2
    fi
}

# --- Helper: prepend missing STATUS line (--migrate) ---
# A project authored before SimpleLoop was installed may have its own
# HANDOFF.md without the STATUS field the orchestrator dispatches on.
# Prepend `STATUS: READY` if the field is absent. Idempotent.
migrate_handoff() {
    local handoff="$1"
    if [ ! -f "$handoff" ]; then
        echo "  HANDOFF.md absent — nothing to migrate (template was just copied)."
        return
    fi
    if grep -q '^STATUS:' "$handoff"; then
        echo "  HANDOFF.md already has a STATUS line — no change."
        return
    fi
    local tmp
    tmp=$(mktemp)
    {
        echo "STATUS: READY"
        echo ""
        cat "$handoff"
    } > "$tmp"
    mv "$tmp" "$handoff"
    echo "  Prepended 'STATUS: READY' to HANDOFF.md"
}

# --- Helper: WORKPLAN sanity checks (--migrate) ---
# Warns (does not fail) when:
#   (a) WORKPLAN.md has zero open `- [ ]` tasks — the loop has nothing
#       to do and will hand straight to NEEDS_HUMAN
#   (b) HANDOFF's "## Current task" section references Task Ns that are
#       not present as open `- [ ]` lines in WORKPLAN — pre-flight
#       version of the consumer-side tracker drift class (spec D16)
migrate_workplan_check() {
    local handoff="$1"
    local workplan="$2"
    if [ ! -f "$workplan" ]; then
        echo "  WORKPLAN.md absent — nothing to check."
        return
    fi
    # grep -c always prints "N" to stdout (even when N=0), so the
    # idiom `$(grep -c ... || echo 0)` would double-emit on no-match
    # ("0\n0"). Use `|| true` to swallow the exit code; grep's own
    # output is the canonical count.
    local open_count
    open_count=$(grep -c '^- \[ \]' "$workplan" 2>/dev/null || true)
    [ -z "$open_count" ] && open_count=0
    if [ "$open_count" -eq 0 ]; then
        echo "  WARNING: WORKPLAN.md has no open '- [ ]' tasks. The loop has nothing to do." >&2
        return
    fi
    echo "  WORKPLAN.md has $open_count open task(s)."

    [ -f "$handoff" ] || return

    local current_task_section
    current_task_section=$(awk '/^## Current task/{flag=1;next} /^## /{flag=0} flag' "$handoff")
    [ -z "$current_task_section" ] && return

    local missing=()
    while IFS= read -r task_token; do
        local n="${task_token#Task }"
        if ! grep -qE "^- \[ \] Task $n:" "$workplan"; then
            missing+=("Task $n")
        fi
    done < <(echo "$current_task_section" | grep -oE 'Task [0-9]+' | sort -u)

    if [ "${#missing[@]}" -gt 0 ]; then
        echo "  WARNING: HANDOFF '## Current task' references task(s) not open in WORKPLAN:" >&2
        printf '    - %s\n' "${missing[@]}" >&2
    fi
}

# --- Arg parsing ---
# Flags appear before positional args. --migrate opts in to invariant
# repair on a project that already has its own HANDOFF/WORKPLAN.
MIGRATE=0
POSITIONAL=()
while [ $# -gt 0 ]; do
    case "$1" in
        --migrate)
            MIGRATE=1
            shift
            ;;
        --help|-h)
            usage
            ;;
        --*)
            echo "Error: unknown flag $1" >&2
            usage
            ;;
        *)
            POSITIONAL+=("$1")
            shift
            ;;
    esac
done
set -- "${POSITIONAL[@]+"${POSITIONAL[@]}"}"

[ $# -lt 1 ] && usage
PROJECT_DIR="$1"
INTERVAL="${2:-15}"

if [ -z "$PROJECT_DIR" ]; then
    echo "Error: PROJECT_DIR cannot be empty" >&2
    usage
fi

if ! [[ "$INTERVAL" =~ ^[1-9][0-9]*$ ]]; then
    echo "Error: INTERVAL_MINUTES must be a positive integer (got: $INTERVAL)" >&2
    exit 1
fi

# --- Resolve PROJECT_DIR to absolute path ---
# Create the project dir if missing so fresh installs Just Work.
# `cd ... && pwd` resolves relative paths and `~` expansion to
# absolute, which Task 14's runner script and cron line both need.
mkdir -p "$PROJECT_DIR"
PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"

# --- Scaffold target structure ---
mkdir -p "$PROJECT_DIR/prompts"
mkdir -p "$PROJECT_DIR/.simpleloop/log"

# --- Seed files (idempotent: never overwrite an existing file) ---
# Each entry is a path relative to TEMPLATE_DIR, copied to the same
# relative path under PROJECT_DIR. The "create if missing, never sync"
# semantic is intentional: once the loop is running, regenerating
# WORKPLAN by hand or via the workplan-generation skill is the human's
# job, not the installer's.
if [ ! -d "$TEMPLATE_DIR" ]; then
    echo "Error: template directory $TEMPLATE_DIR not found." >&2
    echo "This script must be run from inside the SimpleLoop repo." >&2
    exit 2
fi

SEED_FILES=(
    "HANDOFF.md"
    "context.md"
    "WORKPLAN.md"
    "prompts/supervisor.md"
    "prompts/coding-agent.md"
    "prompts/verifier.md"
)

echo "SimpleLoop scaffolding initialised at $PROJECT_DIR"
echo ""
echo "Seed files:"
for rel in "${SEED_FILES[@]}"; do
    src="$TEMPLATE_DIR/$rel"
    dst="$PROJECT_DIR/$rel"
    if [ ! -f "$src" ]; then
        echo "Error: template $src missing." >&2
        exit 2
    fi
    if [ -f "$dst" ]; then
        echo "  skip (exists): $rel"
    else
        cp "$src" "$dst"
        echo "  copied:        $rel"
    fi
done

echo ""

# --- Migrate-mode invariant repair (--migrate) ---
# Runs after the seed-file copy so an existing HANDOFF/WORKPLAN (skipped
# above by the "never overwrite" rule) gets its missing STATUS line
# prepended and is sanity-checked against WORKPLAN. Off by default;
# opt in with --migrate.
if [ "$MIGRATE" -eq 1 ]; then
    echo "Migrate mode (--migrate):"
    migrate_handoff "$PROJECT_DIR/HANDOFF.md"
    migrate_workplan_check "$PROJECT_DIR/HANDOFF.md" "$PROJECT_DIR/WORKPLAN.md"
    echo ""
fi

# --- Merge SimpleLoop's permission patch into .claude/settings.json ---
# Spec Decision 14: the cron-fired claude must have explicit allow rules
# for HANDOFF/context/WORKPLAN edits and explicit deny rules against
# sibling project dirs. Additive merge so any project-specific rules
# (linters, hook commands) survive untouched.
SETTINGS_FILE="$PROJECT_DIR/.claude/settings.json"
echo "Permissions:"
merge_settings_json "$SETTINGS_FILE" "$PROJECT_DIR"
echo ""

# --- Update target .gitignore so .simpleloop/ runtime state stays out of git ---
# Without this, the autonomous coder might commit tick logs and the
# generated runner during overnight runs.
GITIGNORE="$PROJECT_DIR/.gitignore"
if ! grep -qxF ".simpleloop/" "$GITIGNORE" 2>/dev/null; then
    if [ -f "$GITIGNORE" ]; then
        echo ".simpleloop/" >> "$GITIGNORE"
        echo "Appended .simpleloop/ to existing $GITIGNORE"
    else
        echo ".simpleloop/" > "$GITIGNORE"
        echo "Created $GITIGNORE with .simpleloop/"
    fi
else
    echo ".gitignore already excludes .simpleloop/ (no change)"
fi

# --- Seed the candidate policy (docs/CANDIDATE-IDENTITY.md) ---
# Defines what counts as THE CANDIDATE a reviewer's verdict is about. The
# DEFAULT (all tracked + all non-ignored untracked) needs no entries; the
# seeded ones are the files the loop itself rewrites every tick, which would
# otherwise invalidate every verdict the moment it was issued. Never
# overwritten: it is a versioned assurance surface, and its blob OID is part
# of review validity.
CANDIDATE_POLICY="$PROJECT_DIR/.simpleloop-candidate-policy"
if [ -f "$CANDIDATE_POLICY" ]; then
    echo "candidate policy already present (no change)"
else
    cp "$SCRIPT_DIR/../templates/.simpleloop-candidate-policy" "$CANDIDATE_POLICY"
    echo "Created $CANDIDATE_POLICY"
fi

# --- Generate runner script ---
# Cron fires this thin wrapper, which sets PROJECT_DIR and execs the
# orchestrator. PATH is extended so claude (typically ~/.local/bin or
# ~/bin) is findable under cron's minimal default PATH. $HOME is
# escaped in the heredoc so it resolves at runtime, not at generation
# time — paranoia, since setup and cron run as the same user, but free.
RUN_SCRIPT="$PROJECT_DIR/.simpleloop/run.sh"
cat > "$RUN_SCRIPT" <<EOF
#!/usr/bin/env bash
# File: .simpleloop/run.sh
# Purpose: Cron-fired wrapper for SimpleLoop. Points the orchestrator
#          at this project.
# Generated by simpleloop-setup.sh on $(date +%Y-%m-%d)

export SIMPLELOOP_PROJECT="$PROJECT_DIR"
export PATH="\$HOME/bin:\$HOME/.local/bin:\$PATH"

# --- Experiment arm (manual A/B; unset = ordinary defaults) ---
# A = one worker + deterministic gates, no independent verification.
# B = builder -> gate -> fresh isolated adversarial verifier -> bounded repair.
# Recorded every tick in .simpleloop/arm_log and reported by
# bin/simpleloop-evidence.sh. Per-variable overrides below still win.
# export SIMPLELOOP_ARM=B
# Set a PER-ARM usage dir or two arms share one global token record:
# export SIMPLELOOP_USAGE_DIR="\$HOME/.simpleloop/usage-$(basename "$PROJECT_DIR")"

# --- Verifier workspace isolation (contract v6) ---
# The adversarial verifier reviews in its own directory, materialised from
# CANDIDATE_ID, holding no builder narrative and no runner state. The root
# lives outside this project on purpose: a workspace inside it would become
# part of the next candidate. Defaults are fine; these are the knobs.
# export SIMPLELOOP_WORKSPACE_ROOT="\$HOME/.simpleloop/workspaces"
# export SIMPLELOOP_WORKSPACE_KEEP=3      # workspaces retained for review
# export SIMPLELOOP_VERIFIER_WORKSPACE=0  # pre-v6: review in this checkout

# --- Multi-provider routing (spec 2026-08-07) ---
# Per-mode provider routing. Defaults are all `anthropic` (native Max/OAuth):
# unset every one of these and the loop runs exactly as before. To route a
# mode to a third-party Anthropic-compatible endpoint (e.g. OpenRouter),
# define the provider stanza AND set the per-mode provider var AND the
# per-project egress opt-in. Routing isolation is clean-baseline both
# directions; the anthropic route actively unsets inherited creds.
#
# Provider stanza (one per third-party provider). Names the token ENV VAR,
# never the key value:
# export SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL=https://openrouter.ai/api
# export SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV=OPENROUTER_API_KEY
#
# Local provider stanza (2026-08-29). `local` serves a model from THIS box
# through llama-server's Anthropic-compatible /v1/messages endpoint, so no
# translation shim is involved. Only the base URL is required; the auth token
# is defaulted because a local server ignores it (but claude does NOT - an
# empty ANTHROPIC_AUTH_TOKEN silently falls back to OAuth and bills Max quota
# while the tick is logged as `local`):
# export SIMPLELOOP_PROVIDER_LOCAL_BASE_URL=http://127.0.0.1:8500
#
# `local` needs NO THIRD_PARTY_EGRESS_OK - nothing leaves the fleet, and that
# flag must keep meaning "data leaves the fleet". Its ticks are logged with
# budget_scope=local_free and are excluded from the Max-quota daily budget.
# The model id must NOT be a claude-* slug; use the server's --alias:
# export SIMPLELOOP_PROVIDER_CODER=local
# export SIMPLELOOP_MODEL_CODER=qwen3-coder
#
# Per-mode provider (anthropic | local | openrouter). Motivating profile: coder on
# OpenRouter (per-dollar), judgement modes on Anthropic (Max quota):
# export SIMPLELOOP_PROVIDER_CODER=openrouter
# export SIMPLELOOP_PROVIDER_SUPERVISOR=anthropic
# export SIMPLELOOP_PROVIDER_REGROUNDING=anthropic
# export SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK=anthropic
#
# Per-project data-boundary opt-in. REQUIRED before any mode routes to a
# third party; a fleet-wide inherited provider var alone will NOT egress
# without this per-project opt-in:
# export THIRD_PARTY_EGRESS_OK=1

exec "\$HOME/bin/simpleloop-run.sh"
EOF
chmod +x "$RUN_SCRIPT"
echo "Generated $RUN_SCRIPT"

# --- Install/update crontab line ---
# Idempotent: filter out any existing line referencing this project's
# run.sh, then append the new line. Output redirected to /dev/null
# because the orchestrator does its own logging via tee.
CRON_LINE="*/$INTERVAL * * * * $RUN_SCRIPT >/dev/null 2>&1"
TMP_CRON=$(mktemp)
crontab -l 2>/dev/null | grep -vF "$RUN_SCRIPT" > "$TMP_CRON" || true
echo "$CRON_LINE" >> "$TMP_CRON"
crontab "$TMP_CRON"
rm -f "$TMP_CRON"
echo "Crontab updated: */$INTERVAL minutes -> $RUN_SCRIPT"

echo ""
echo "Interval: $INTERVAL minutes"
echo "Tick logs will land in $PROJECT_DIR/.simpleloop/log/"
echo ""

# --- Permission summary (T29) ---
# Last block before "Next steps" so it is the most recent thing the
# human sees on the terminal. Counts and an essential-allows guard.
echo "Permission summary:"
print_permission_summary "$SETTINGS_FILE"
echo ""

# next-steps: reviewed (Rule 8) - FIXED, 2026-09-08.
# Items 1 and 2 were unconditional claims that work was outstanding. Both are
# cheap to measure, so they are measured. Items 3 onward are NOT next steps at
# all - they are a usage crib (how to tail, how to stop, which knobs exist) -
# and are relabelled, because printing reference material under "Next steps"
# is what made a reader count six actions when the real number could be zero.
echo "Outstanding:"
_ns_orch="$HOME/bin/simpleloop-run.sh"
if [ -L "$_ns_orch" ] && [ "$(readlink -f "$_ns_orch")" = "$(readlink -f "$SCRIPT_DIR/simpleloop-run.sh")" ]; then
    echo "  [done]  orchestrator is symlinked: $_ns_orch -> $SCRIPT_DIR/simpleloop-run.sh"
elif [ -e "$_ns_orch" ]; then
    echo "  [TODO]  $_ns_orch exists but is not a symlink to this checkout."
    echo "          Replace it so source updates flow through (D21):"
    echo "            rm $_ns_orch && ln -s $SCRIPT_DIR/simpleloop-run.sh $_ns_orch"
else
    echo "  [TODO]  install the orchestrator (one-time per machine):"
    echo "            mkdir -p $HOME/bin"
    echo "            ln -s $SCRIPT_DIR/simpleloop-run.sh $_ns_orch"
fi
# The token in templates/WORKPLAN.md is "REPLACE WITH" (space). The prose this
# replaced said "REPLACE-WITH", and a hyphen-only check never matches - it would
# have reported [done] on an untouched template, which is the vacuous success
# this whole rule exists to remove. Match both spellings.
if grep -qE 'REPLACE[ -]WITH' "$PROJECT_DIR/WORKPLAN.md" 2>/dev/null; then
    echo "  [TODO]  $PROJECT_DIR/WORKPLAN.md still has REPLACE WITH placeholders."
elif [ -s "$PROJECT_DIR/WORKPLAN.md" ]; then
    echo "  [done]  $PROJECT_DIR/WORKPLAN.md is authored (no placeholders left)."
else
    echo "  [TODO]  author $PROJECT_DIR/WORKPLAN.md."
fi
echo ""
echo "Reference (not outstanding work):"
echo "  3. Tail logs: tail -f $PROJECT_DIR/.simpleloop/log/*.log"
echo "  4. Stop the loop: crontab -l | grep -vF '$RUN_SCRIPT' | crontab -"
echo "  5. Speed profile (v2): default is 'balanced'. For v1-equivalent"
echo "     rigor, export SIMPLELOOP_PROFILE=thorough. Faster tiers are"
echo "     'fast' and 'max' ('max' relaxes the gate and is ack-gated)."
echo "     The resolved profile is logged every tick (profile= line);"
echo "     see README 'Speed profiles' for the per-toggle table."
echo "  6a. Local models (2026-08-29): to run the coder on a model served"
echo "      on this box while the supervisor stays on Anthropic, set"
echo "      SIMPLELOOP_PROVIDER_LOCAL_BASE_URL + SIMPLELOOP_PROVIDER_CODER=local"
echo "      + SIMPLELOOP_MODEL_CODER=<llama-server --alias>. No egress flag is"
echo "      needed and the ticks do not count against the Max-quota budget."
echo "  6. Multi-provider routing (2026-08-07): to run the coder on a"
echo "     third-party model (e.g. OpenRouter z-ai/glm-5.2[1m]) while the"
echo "     supervisor stays on Anthropic Opus, uncomment the provider"
echo "     stanza + SIMPLELOOP_PROVIDER_CODER + THIRD_PARTY_EGRESS_OK in"
echo "     $RUN_SCRIPT. Two prerequisites SimpleLoop does NOT enforce in-loop:"
echo "       (a) Zero Data Retention: the dedicated OpenRouter key MUST have"
echo "           account-level privacy controls (opt out of data-collecting"
echo "           providers) configured out of band."
echo "       (b) External spend limit: the dedicated OpenRouter key MUST have"
echo "           an enforced hard USD spend limit. SimpleLoop's daily token"
echo "           budget bounds only Anthropic/Max-quota ticks; OpenRouter"
echo "           spend is bounded by the key's limit, NOT by the loop. Verify"
echo "           the limit is set (OpenRouter current-key API returns \`limit\`;"
echo "           a null limit means NO cap -> unbounded overnight spend)."
