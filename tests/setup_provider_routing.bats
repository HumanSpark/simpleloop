#!/usr/bin/env bats
# File: tests/setup_provider_routing.bats
# Purpose: Verify simpleloop-setup.sh emits multi-provider routing env vars
#          + the OpenRouter spend-limit / ZDR operational note (spec
#          2026-08-07 multi-provider-routing, Phase 3).
# Project: simpleloop | Date: 2026-08-07
#
# Setup must (a) emit the new SIMPLELOOP_PROVIDER_* / THIRD_PARTY_EGRESS_OK
# env vars (commented defaults) in the generated .simpleloop/run.sh so an
# operator knows the knobs exist; (b) print an operational note about the
# external OpenRouter spend limit + ZDR prerequisites when a third-party
# provider could be configured; (c) remain a clean no-op for routing on
# --migrate (existing all-Anthropic installs unchanged).

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    INSTALLER="$REPO_ROOT/bin/simpleloop-setup.sh"

    FAKE_HOME="$(mktemp -d)"
    export HOME="$FAKE_HOME"

    STUBDIR="$(mktemp -d)"
    export CRONTAB_FILE="$STUBDIR/crontab-state"
    cat > "$STUBDIR/crontab" <<'EOF'
#!/usr/bin/env bash
F="${CRONTAB_FILE:?CRONTAB_FILE must be set}"
case "$1" in
    -l) [ -s "$F" ] && cat "$F" || exit 1 ;;
    -)  cat > "$F" ;;
    *)  [ -f "$1" ] && cp "$1" "$F" || exit 1 ;;
esac
EOF
    chmod +x "$STUBDIR/crontab"
    export PATH="$STUBDIR:$PATH"

    # jq is required by setup; ensure it is findable.
    command -v jq >/dev/null 2>&1 || skip "jq not installed"

    PROJECT_DIR="$FAKE_HOME/myproject"
    mkdir -p "$PROJECT_DIR"
}

teardown() {
    rm -rf "$FAKE_HOME" "$STUBDIR"
}

@test "(setup) generated run.sh emits commented SIMPLELOOP_PROVIDER_* env vars" {
    run "$INSTALLER" "$PROJECT_DIR" 15
    [ "$status" -eq 0 ]
    RUN_SH="$PROJECT_DIR/.simpleloop/run.sh"
    [ -f "$RUN_SH" ]
    # The new provider-routing knobs are documented (commented) in run.sh.
    grep -q 'SIMPLELOOP_PROVIDER_CODER' "$RUN_SH"
    grep -q 'SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL' "$RUN_SH"
    grep -q 'THIRD_PARTY_EGRESS_OK' "$RUN_SH"
}

@test "(setup) prints the OpenRouter spend-limit + ZDR operational note" {
    run "$INSTALLER" "$PROJECT_DIR" 15
    [ "$status" -eq 0 ]
    # The operational note names the external spend limit + ZDR prerequisites
    # so an operator routing the coder to OpenRouter knows the in-loop budget
    # does NOT bound OpenRouter USD spend.
    echo "$output" | grep -qi 'spend limit\|spend-limit\|openrouter'
    echo "$output" | grep -qi 'zero data retention\|ZDR\|data retention'
}

@test "(setup) --migrate is a clean no-op for routing (no provider vars forced)" {
    # An existing all-Anthropic install migrated to the new setup must NOT
    # have provider routing forced on; the commented defaults leave it native.
    mkdir -p "$PROJECT_DIR/prompts"
    : > "$PROJECT_DIR/HANDOFF.md"
    : > "$PROJECT_DIR/WORKPLAN.md"
    run "$INSTALLER" --migrate "$PROJECT_DIR" 15
    [ "$status" -eq 0 ]
    RUN_SH="$PROJECT_DIR/.simpleloop/run.sh"
    # The provider vars, if present, must be commented (not active exports).
    ! grep -qE '^[[:space:]]*export SIMPLELOOP_PROVIDER_CODER=openrouter' "$RUN_SH"
}
