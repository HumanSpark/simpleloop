#!/usr/bin/env bats
# File: tests/estimate.bats
# Purpose: bin/simpleloop-estimate.sh — WORKPLAN → economics estimate
#          (loop-economics estimator spec, unit 3).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-loop-economics-estimator.md. Advisory
# ONLY (never gates/halts). Simple task-type bucket → prior lookup →
# {nights, quota_tokens, $, p50/p90} + dominant risk multiplier +
# an honest sample-size/confidence banner (n=2 weak ASYMMETRIC prior
# — wide bands, said out loud; false precision is the failure mode).
# Bash+awk, no jq (D4). SIMPLELOOP_ECONOMICS_DATASET overrides the
# dataset path (testability / no-data path).

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    EST="$REPO_ROOT/bin/simpleloop-estimate.sh"
    SEED_WP="$REPO_ROOT/templates/WORKPLAN.md"
    TMP="$(mktemp -d)"
}
teardown() { rm -rf "$TMP"; }

@test "exists, executable, bash+awk only (no jq) per D4" {
    [ -x "$EST" ]
    ! grep -qE '\bjq\b' "$EST"
}

@test "spec acceptance: runs on templates/WORKPLAN.md, prints the estimate + banner, exit 0" {
    run "$EST" "$SEED_WP"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qiE 'nights'
    echo "$output" | grep -qiE 'quota_tokens|tokens'
    echo "$output" | grep -qiE '\$|usd|cost'
    echo "$output" | grep -qiE 'risk'
    echo "$output" | grep -qiE 'p50'
    echo "$output" | grep -qiE 'p90'
    # honest confidence banner — n + weak/asymmetric stated out loud
    echo "$output" | grep -qiE 'n=2|n = 2'
    echo "$output" | grep -qiE 'weak|wide|low.confidence'
    echo "$output" | grep -qiE 'asymmetr'
    echo "$output" | grep -qiE 'advisory'
}

@test "predicts time-to-first-gate separately from time-to-done (Decision 4)" {
    cat > "$TMP/wp.md" <<'EOF'
- [ ] Task 1: scaffold the package skeleton. Done when: x.
- [ ] Task 2: add models.py frozen dataclasses. Done when: x.
- [ ] Task 3: STAGE GATE - human review. Human review required.
- [ ] Task 4: build the CLI. Done when: x.
EOF
    run "$EST" "$TMP/wp.md"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qiE 'first.(human.)?gate|to.first.gate'
}

@test "bucketer classifies tasks by type keyword" {
    cat > "$TMP/wp.md" <<'EOF'
- [ ] Task 1: scaffold skeleton. Done when: x.
- [ ] Task 2: add frozen dataclass models. Done when: x.
- [ ] Task 3: build the rules engine and gates. Done when: x.
- [ ] Task 4: the CLI entrypoint. Done when: x.
EOF
    run env SIMPLELOOP_ESTIMATE_DEBUG=1 "$EST" "$TMP/wp.md"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qiE 'skeleton'
    echo "$output" | grep -qiE 'models'
    echo "$output" | grep -qiE 'rules'
    echo "$output" | grep -qiE 'cli'
}

@test "no-data path is LOUD and non-zero (never a fabricated estimate)" {
    : > "$TMP/empty.jsonl"
    run env SIMPLELOOP_ECONOMICS_DATASET="$TMP/empty.jsonl" "$EST" "$SEED_WP"
    [ "$status" -ne 0 ]
    echo "$output" | grep -qiE 'no data|empty|cannot estimate|no dataset'
    # must NOT print a fake number
    ! echo "$output" | grep -qE '\$[0-9]+\.[0-9]'
}

@test "missing WORKPLAN arg is a loud usage error" {
    run "$EST"
    [ "$status" -ne 0 ]
    echo "$output" | grep -qiE 'usage|error'
}

@test "advisory only: exits 0 and writes nothing outside stdout" {
    cp "$SEED_WP" "$TMP/wp.md"
    before="$(sha256sum "$TMP/wp.md")"
    run "$EST" "$TMP/wp.md"
    [ "$status" -eq 0 ]
    [ "$(sha256sum "$TMP/wp.md")" = "$before" ]   # never mutates the WORKPLAN
}

# --- the 3rd spec risk-flag heuristic: settings.json allow-list
# completeness -> bootstrapping-tax multiplier (was Scope-In but not
# implemented; bootstrapping was the biggest personalcfo confounder) ---

_wp() {  # a small valid WORKPLAN at $TMP/proj/WORKPLAN.md
    mkdir -p "$TMP/proj/.claude"
    cat > "$TMP/proj/WORKPLAN.md" <<'EOF'
- [ ] Task 1: scaffold skeleton. Done when: x.
- [ ] Task 2: add the CLI. Done when: x.
EOF
}

@test "co-located settings.json MISSING Write/Edit -> bootstrapping-tax risk + higher multiplier" {
    _wp
    echo '{"permissions":{"allow":["Read","Bash(grep *)"]}}' > "$TMP/proj/.claude/settings.json"
    run "$EST" "$TMP/proj/WORKPLAN.md"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qiE 'bootstrap'
    echo "$output" | grep -qiE 'settings\.json'
    rmiss="$(echo "$output" | grep -oE 'x[0-9.]+ risk' | grep -oE '[0-9.]+')"
    # baseline (settings complete) for comparison
    echo '{"permissions":{"allow":["Write(src/**)","Edit(src/**)","Read"]}}' > "$TMP/proj/.claude/settings.json"
    run "$EST" "$TMP/proj/WORKPLAN.md"
    rok="$(echo "$output" | grep -oE 'x[0-9.]+ risk' | grep -oE '[0-9.]+')"
    awk -v a="$rmiss" -v b="$rok" 'BEGIN{exit !(a>b)}'   # missing => strictly higher
}

@test "co-located settings.json WITH Write+Edit -> no bootstrapping bump" {
    _wp
    echo '{"permissions":{"allow":["Write(src/**)","Edit(tests/**)","Read"]}}' > "$TMP/proj/.claude/settings.json"
    run "$EST" "$TMP/proj/WORKPLAN.md"
    [ "$status" -eq 0 ]
    ! echo "$output" | grep -qiE 'missing Write/Edit|bootstrapping-tax likely'
}

@test "no co-located settings.json -> bootstrapping risk UNKNOWN, NO fabricated bump" {
    _wp   # no .claude/settings.json created
    rm -f "$TMP/proj/.claude/settings.json"
    run "$EST" "$TMP/proj/WORKPLAN.md"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qiE 'bootstrapping risk unknown|settings\.json not found'
    # unknown must NOT inflate the multiplier (no false precision)
    ! echo "$output" | grep -qiE 'bootstrapping-tax likely'
}
