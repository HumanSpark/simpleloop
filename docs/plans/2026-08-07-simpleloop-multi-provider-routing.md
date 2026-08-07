# SimpleLoop Per-Mode Multi-Provider Routing - Spec

**Date:** 2026-08-07 (revised 2026-08-07 after architect review; v2)
**Project:** simpleloop

**Why:** An autonomous loop that runs for eight hours on a single Claude Max
subscription burns weekly quota faster than the human can replenish it (the
2026-05-11 voxmachina dogfood hit 89% of the weekly cap in one day). The cheapest
lever is to put the mode that does the most token volume - the coder - on a
third-party model billed per-dollar (OpenRouter), while keeping the modes that
need the strongest judgement - supervisor and regrounding - on Anthropic Opus.
The loop currently has no mechanism to route different modes to different
inference providers within a single cron-driven orchestrator; this spec adds
one.

**Trigger:** Owner request, session 2026-08-07 - "see if we can use both
Anthropic Claude models AND 3rd party models on OpenRouter etc in the loops -
for example Opus as planner and supervisor, glm-5.2 as coder." Decisions
captured in the same session via three owner-level questions (budget model,
per-mode default, build approach); their resolutions are recorded in
"Decisions Made" below. The spec was then reviewed by an external software
architect; this v2 incorporates all twelve review findings plus an owner-level
hard constraint (Zero Data Retention) elevated from the review's finding 3.

---

## Context for the Reviewer

*This section is written for a software architect who knows neither SimpleLoop
nor the HumanSpark workstation-dotfiles fleet. It is the only orientation you
need before reviewing the plan. Everything after it assumes this context.*

### What SimpleLoop is

SimpleLoop is a minimal harness for running a Claude-based
**supervisor + coding-agent pair autonomously overnight** on a single project.
It has no daemons, sockets, queues, or RPC. Coordination is entirely through
markdown files on disk:

- **`WORKPLAN.md`** - the human-authored task list. Immutable to agents.
- **`HANDOFF.md`** - the agent-mutable session bookmark. Its `STATUS:` field is
  the single decision point for the whole loop.
- **`context.md`** - a shared notebook agents append to.

A **cron tick** fires `bin/simpleloop-run.sh`, which does one thing: read
`STATUS` from `HANDOFF.md`, dispatch **one** mode of the `claude` CLI, log the
result, exit. Two modes, one binary, asynchronous turn-taking: the coder
writes work and exits; the next tick reads the new `STATUS` and may dispatch
the supervisor to review. Five `STATUS` values; the three halt values
(`NEEDS_HUMAN`/`FATAL`/`COMPLETE`) exit without invoking `claude`.

The design forcing function, repeated in every decision: **does this survive
being unattended for eight hours, and can the human reconstruct what happened
from the files on disk?** (`docs/DESIGN-PRINCIPLES.md`, Principle 1).

### The three (logical) places the loop invokes an LLM

Although there is one main `claude` call site, the loop makes LLM calls in
**four logical modes across two physical call sites**:

1. **Main dispatch** (`bin/simpleloop-run.sh:734`) - serves the **coder**,
   **supervisor**, and **regrounding** modes. Which one runs is decided by
   `STATUS` and a regrounding counter; which *model* runs is decided by the
   per-mode model-selection block (`:591-639`). One `claude` invocation, model
   chosen per tick.
2. **Overseer LLM fallback** (`bin/simpleloop-run.sh:900-901`) - a *second*,
   independent `claude` invocation, gated **default-OFF**
   (`SIMPLELOOP_OVERSEER_LLM_FALLBACK=0`). When enabled, a cheap residual
   auditor reviews the supervisor's decision. It has its own model env var
   (`SIMPLELOOP_MODEL_OVERSEER_FALLBACK`, default `claude-haiku-4-5-20251001`).

A neutral **deterministic gate** (`:434-541`) and the **Overseer's deterministic
checks** are pure bash - they never call `claude`. So every LLM call in the loop
is one of those two physical sites. **Any provider-routing design must cover
both, and must establish each call's environment from a clean baseline, or the
loop silently makes mixed calls with inconsistent credentials.**

### How the loop already selects models per mode (v1.7)

Per-mode model selection already exists (`docs/plans/2026-05-11-simpleloop-token-optimisation.md`):

```
SIMPLELOOP_MODEL_CODER=claude-sonnet-4-6
SIMPLELOOP_MODEL_SUPERVISOR=claude-opus-4-7
SIMPLELOOP_MODEL_REGROUNDING=claude-opus-4-7
```

Precedence: per-mode env var > legacy `SIMPLELOOP_MODEL` > built-in default. So
the loop already knows *which model name* each mode should use. What it has no
concept of is *which provider* (base URL, auth token) each mode should route to.
This spec adds that orthogonal axis. Model selection and provider selection are
kept separate on purpose: a future change can re-tier models without touching
routing, and vice versa. Provider + model compatibility is validated before
unattended dispatch (the two axes are orthogonal but not unrestricted).

### The daily token budget (v1.7) and why it matters here

After each `claude` call, the orchestrator parses the JSON output
(`--output-format json`) for usage fields and appends one line to
`~/.simpleloop/usage/YYYY-MM-DD.jsonl`:

```
quota_tokens = input_tokens + cache_creation_input_tokens + output_tokens
```

`cache_read_input_tokens` is logged but excluded (Max-plan quota does not count
cache reads). A daily budget (`SIMPLELOOP_DAILY_TOKEN_BUDGET=500000`, **global**
across projects) sums `quota_tokens` from today's log and halts at
`NEEDS_HUMAN` if exceeded.

**This budget is shaped by the Anthropic Max-plan quota.** `quota_tokens` is a
proxy for what the Max subscription rate-limit tracks. The moment the coder runs
on OpenRouter, that mode's real constraint is **USD per token**, not Max quota -
so mixing providers forks the accounting model (Design Principle 31: "the
budget metric must match the constraint"). This spec handles that fork by
adding a `budget_scope` field to the usage log and scoping the Max budget to
`budget_scope=max_quota` ticks only; OpenRouter ticks are logged for visibility
but do not consume the Max budget. USD enforcement for OpenRouter is **external**
to SimpleLoop (a hard spend limit on a dedicated OpenRouter key), not an
in-loop engine - this preserves the owner's "no USD budget code in SimpleLoop"
decision while closing the unbounded-overnight-spend risk.

### What `tco` / `tc` / `claude-profile` already solved (workstation-dotfiles)

The HumanSpark fleet already routes the **interactive** `claude` CLI through
OpenRouter. The mechanism (spec: `workstation-dotfiles/docs/plans/2026-08-06-claude-multi-provider-design.md`):

- **`tco`** (`workstation-dotfiles/bin/tco`) - a bash front door that exports
  `OPENROUTER_API_KEY` and `exec`s the fish function `tc openrouter`.
- **`tc`** (`config/fish/functions/tc.fish`) - the fish entry point that
  manages a tmux session and delegates all provider/model decisions to
  `claude-profile`.
- **`claude-profile`** (`workstation-dotfiles/bin/claude-profile`, ~626 lines)
  - reads a **registry** (`config/claude-profiles.toml`) and turns a `tc`
  invocation into a concrete launch plan.
- **Registry** (`config/claude-profiles.toml`) - data, not code. Each provider
  is a stanza naming `base_url`, `token_env`, and per-tier model IDs.

The validated env-var contract for routing the `claude` CLI to OpenRouter
(verified against a live endpoint on 2026-08-06):

| Env var | Value | Why |
|---|---|---|
| `ANTHROPIC_BASE_URL` | `https://openrouter.ai/api` | **No `/v1` suffix** - Claude Code appends `/v1/messages` itself. The OpenAI-compatible `/api/v1` path 404s. |
| `ANTHROPIC_AUTH_TOKEN` | the OpenRouter API key | Bearer auth to the Anthropic-compatible endpoint. |
| `ANTHROPIC_API_KEY` | `""` (empty) | Must be empty or it takes precedence and the call hits Anthropic instead. |
| `--model` | `z-ai/glm-5.2[1m]` | OpenRouter model id. The `[1m]` suffix is Claude Code's annotation for a 1M-token context window. |

### Why the loop cannot just reuse `tco`

`tco`/`tc` is **session-scoped**: one human invocation switches the provider for
every `claude` call in that shell session. The loop needs the opposite -
**per-invocation** routing within a single orchestrator process, where a
supervisor tick goes to Anthropic and the next coder tick goes to OpenRouter
five minutes later in the same shell. A session switcher is the wrong
granularity.

The loop already builds each `claude` call in bash (`:734`), so the natural seam
is a **per-call environment established from a clean baseline** resolved from a
per-mode provider config, reusing the exact env-var contract above. The owner
confirmed this direction in session: "we have control over the wrapper here, so
we can use or create a different wrapper other than tco if needed, something
more suitable to hands-off coding."

### The one critical divergence from the interactive design

The interactive spec isolates each provider under its own `CLAUDE_CONFIG_DIR`
(`~/.claude-profiles/openrouter`) so a `/logout` inside an OpenRouter session
cannot destroy the Max subscription's OAuth credentials in `~/.claude`. **The
loop must NOT do this.** SimpleLoop's entire D14 design depends on `claude`
auto-discovering `$PROJECT_DIR/.claude/settings.json` (cwd-anchored,
`simpleloop-run.sh:58`) to load the target project's permission grants. A
custom `CLAUDE_CONFIG_DIR` overrides that discovery hierarchy and would
silently unload the project's permissions - the exact failure mode D14 was
added to prevent (the v1 dogfood surfaced permission-denied + cross-project
context leaks from this).

Instead, the loop routes provider via **env vars only**
(`ANTHROPIC_BASE_URL` + `ANTHROPIC_AUTH_TOKEN` + `ANTHROPIC_API_KEY` + `--model`),
leaving config-dir discovery intact. Each `claude` call runs in a subshell that
establishes its routing environment from a clean baseline (see "Routing
isolation, both directions" below), so there is no cross-call credential
contamination and no `CLAUDE_CONFIG_DIR` to manage.

### Routing isolation must work in BOTH directions

A subtle but severe defect an architect review caught in v1: isolation was only
implemented in one direction. The OpenRouter branch set
`ANTHROPIC_BASE_URL`/`ANTHROPIC_AUTH_TOKEN`/`ANTHROPIC_API_KEY=""`, but the
`anthropic` branch set *nothing* - meaning "inherit whatever provider-routing
state this process happened to inherit." If the cron environment accidentally
carries stale `ANTHROPIC_BASE_URL`/`ANTHROPIC_AUTH_TOKEN` (plausible: the
operator runs `tco` interactively in the same account, or a sourced profile
leaks), a supervisor tick logged as `provider=anthropic` would silently run
through OpenRouter and be counted against Max quota - the exact silent failure
routing observability exists to prevent.

**Therefore every provider route - including `anthropic` - establishes its
environment from a known clean baseline.** The `anthropic` route is defined
precisely as *native Claude Code using the existing Max/OAuth identity, with no
API gateway or API-key override*, and it actively unsets/empties
`ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`, and `ANTHROPIC_API_KEY` before
invoking `claude`. The acceptance test for isolation is a polluted-parent
environment test, not a byte-identity test: given a parent env containing fake
OpenRouter `ANTHROPIC_*` vars, an `anthropic` tick still takes the native Max
path.

(Scoping note: the v1.7 budget is explicitly Max-plan-shaped and the loop has
never used Anthropic Console API-key billing, so `anthropic` = Max/OAuth is the
single clean meaning now. If Console API-key billing ever needs supporting,
`anthropic` splits into `anthropic-max`/`anthropic-api` - recorded as a future
option, not built now.)

### The data boundary is not the same as the tool-safety boundary

v1's "Why unattended-on-OpenRouter is not as risky as it sounds" section
conflated three independent risks. The correct split:

- **Tool execution boundary:** Claude Code's `settings.json` allow/deny rules
  fire regardless of which inference backend answered. The safety boundary
  that stops a rogue coder running `rm -rf` is harness-level and intact on any
  provider.
- **Data boundary:** routing to a third party means project source, prompts,
  tool results and potentially client/internal material now egress to OpenRouter
  and onward to an upstream inference provider. OpenRouter routes requests to
  upstream model providers and, by default, can load-balance across suitable
  providers with different data/retention policies. GLM 5.2 specifically has
  numerous underlying providers on OpenRouter, not one fixed host.
- **Model behaviour boundary:** a model that did not go through Anthropic's
  tool-use safety training may make worse or less predictable tool decisions
  even when the permission gate catches the unsafe ones.

The tool-safety argument is fine; the data boundary is the one that demands an
explicit owner decision, and the owner has made it as a **hard constraint**: see
"Zero Data Retention" in Constraints.

### How unbounded overnight spend is closed (without an in-loop USD engine)

The loop's defining use case is being unattended for eight hours. "Operator
watches the dashboard" is not a mitigation during that window - it is a
mitigation for a different use case. OpenRouter exposes the external circuit
breaker this needs: an API key can carry an enforced spending `limit` (daily /
weekly / monthly reset), and the "get current key" endpoint returns `limit`,
`limit_remaining`, `limit_reset`, and `usage`/`usage_daily`/`usage_weekly`/
`usage_monthly` (verified against OpenRouter's API docs 2026-08-07).

So the system becomes:

```
SimpleLoop Max-quota guard (existing, scope-fixed to max_quota ticks)
+
OpenRouter USD hard guard (external: enforced limit on a dedicated key)
```

rather than `SimpleLoop Max guard + hope someone checks the dashboard`. This
preserves the owner's "no USD budget code in SimpleLoop" decision (O1) - the
enforcement is external - while closing the unbounded-spend risk. `simpleloop-setup.sh`
queries the current-key endpoint and refuses/warns loudly if `limit` is null
before allowing unattended third-party routing.

---

## Goal

Make every LLM call in the loop carry an **explicit route, billing scope and
data boundary.** Concretely, add a per-mode **provider routing** axis so each
of the four LLM modes (coder, supervisor, regrounding, overseer-fallback) can
be configured to run against either Anthropic (native Max/OAuth, the status quo)
or a third-party Anthropic-compatible endpoint (OpenRouter), independently -
with each call's environment established from a clean baseline, each call's
billing scope recorded, and third-party egress gated by an explicit per-project
opt-in plus a Zero-Data-Retention-configured dedicated key with a hard external
spend limit. The motivating recommended profile puts the coder on OpenRouter
`z-ai/glm-5.2[1m]` and leaves supervisor/regrounding/overseer-fallback on
Anthropic Opus/Haiku - a real mixed-provider loop within one tick cycle. The
runtime safe default for every mode remains Anthropic (byte-clean native path,
unchanged budget semantics on unmigrated installs).

## Scope

**In:**

- A per-mode provider-selection axis: `SIMPLELOOP_PROVIDER_<MODE>` env vars
  resolving to `anthropic` (native Max/OAuth, default) or a named third-party
  provider, with an explicit four-mode map (no clever string conversion).
- A bash-sourceable provider-definition mechanism (base URL, token env var)
  so a provider is data, not code, and adding one is one stanza.
- **Clean-baseline environment at both `claude` call sites** (`:734` main
  dispatch, `:901` overseer fallback): the `anthropic` route actively
  unsets/empties inherited routing creds; third-party routes set their own.
  Subshell-with-exports, no word-split secret string, no `CLAUDE_CONFIG_DIR`.
- A loud, pre-dispatch refusal when a third-party mode's token env var is
  unset (no silent 401 three-ticks-later FATAL).
- Provider + model compatibility validation before unattended dispatch (known
  recommended pairs from Phase 0; first runtime failure loud).
- A **`budget_scope` field** on the usage log line (`max_quota` vs
  `external_usd`), and a three-way budget scoping rule so the existing Max-quota
  budget sums `max_quota` ticks only - including legacy same-day entries that
  predate the `provider`/`budget_scope` fields. OpenRouter ticks are logged
  for visibility but do not trip the Max budget. This is a correctness fix to
  the *existing* budget, not a new budget.
- **Parser-failure semantics:** a successful Max-scoped invocation whose
  `quota_tokens` cannot be parsed is a loud accounting failure, not a
  zero-token tick.
- An **external OpenRouter spend-limit prerequisite** + **Zero Data Retention
  prerequisite**: `simpleloop-setup.sh` verifies the dedicated key has a hard
  `limit` and ZDR/privacy controls configured, refusing/warning loudly
  otherwise; and a **`THIRD_PARTY_EGRESS_OK=1`** per-project opt-in guard.
- A **Phase 0a real-output spike** (protocol/JSON/fixture) and a **Phase 0b
  mini-dogfood** (disposable repo, multi-turn coder exercising Edit/Write/Bash,
  status discipline, permission denial, WORKPLAN immutability) as the
  go/no-go for the *recommended coder configuration*.
- Bats tests for provider resolution, clean-baseline isolation (both
  directions, polluted-parent test), missing-token refusal, budget scoping
  (mixed legacy/new), parser-failure-loud, the native path remaining clean,
  and the four-mode map.
- `simpleloop-setup.sh` templating so a new install records the new env vars
  and prints the accepted-risk/operational notes (additive, `--migrate`-safe).

**Out:**

- A new/enforced **in-loop** USD budget for OpenRouter ticks. Owner explicitly
  chose "no USD budget code in SimpleLoop"; USD enforcement is external (the
  dedicated OpenRouter key's hard `limit`). Recorded as accepted design, not
  risk, in "Constraints".
- Automatic failover between providers mid-loop (if OpenRouter 401s, fall back
  to Anthropic). The three-strikes circuit breaker already halts on repeated
  failure; a failover layer is a separate concern.
- The devhost local gateway (`claude-profiles.toml` marks it `verified =
  false`/UNVERIFIED). The routing mechanism is provider-agnostic and would
  admit it later at the cost of one provider stanza, but it is not validated
  and is not in scope.
- LiteLLM or any proxy. OpenRouter serves an Anthropic-compatible endpoint
  directly; a proxy buys nothing and adds a fleet service to keep alive.
- Any change to `WORKPLAN.md` immutability, the contract-immutability guard,
  the neutral gate, or the Overseer's deterministic checks. Only the Overseer
  **LLM fallback** call site is touched (for routing), and only when enabled.
- Cross-provider prompt-cache sharing (impossible across providers by
  construction).
- Per-request OpenRouter provider-routing JSON injection through the wrapper.
  ZDR and approved-upstream-set controls are **account/key-level** on the
  dedicated key (set out of band, verified at setup), not per-request body
  fields the loop injects - this keeps the wrapper bash-only (D4) and Claude
  Code owns the request body.

## Decisions Made

Resolved 2026-08-07 from three owner-level questions (AskUserQuestion), an
owner-level ZDR hard constraint, plus design decisions settled from the code
and revised after an external architect review (v2).

### Owner decisions (from the three questions + ZDR preamble)

**O1. Budget model: no in-loop USD enforcement; spend is bounded externally.**
The existing `SIMPLELOOP_DAILY_TOKEN_BUDGET` (Max-plan-shaped `quota_tokens`)
is kept and scope-fixed to `max_quota` ticks. No in-loop USD budget engine is
added. **Revised from v1:** rather than relying on an operator watching the
OpenRouter dashboard during an 8h unattended window (not a real mitigation for
this use case), a dedicated OpenRouter key with an enforced hard `limit` is a
**prerequisite** for unattended third-party routing, verified at setup time
against the current-key endpoint. System = `SimpleLoop Max guard + OpenRouter
USD hard guard`. O1's narrow form (no USD budget *code* in SimpleLoop) is
preserved; the enforcement moved outside the loop.

**O2. Recommended mixed-provider profile (renamed from v1 "Per-mode default"):
coder -> OpenRouter glm-5.2; supervisor + regrounding + overseer-fallback stay
Anthropic.** This is the *recommended configuration after validation*, distinct
from the **runtime safe default** (all four modes Anthropic, byte-clean native
path). Every mode's provider remains env-configurable; the recommended profile
keeps the highest-stakes judgement on Anthropic Opus and the cheap residual
auditor on Anthropic Haiku, while moving the highest-volume mode (coder) to the
per-dollar model. The recommended coder-on-OpenRouter default is gated on
Phase 0b's outcome; the routing mechanism ships regardless.

**O3. Build approach: spike first, and the spike must bound autonomous-coder
suitability, not just protocol compatibility.** Before finalising the
parser/log change, capture one real `claude --print --output-format json`
response through OpenRouter (Phase 0a) AND run a miniature SimpleLoop dogfood
exercising the coder's real harness contract (Phase 0b). The 0a JSON is
committed as a *sanitised* test fixture. See Build Phases.

**O4 (owner hard constraint). Zero Data Retention for third-party routing.**
Only route to provider endpoints that do not store SimpleLoop's data; reject
configurations that would require data retention. Applies to provider routing
only, not to plugins/tools the operator chooses to enable. Enforced as a
prerequisite: the dedicated OpenRouter key must have account-level ZDR/privacy
controls configured (opt out of routing to providers that train on / retain
data), verified at setup. Per-request data-policy filtering exists on OpenRouter
but lives in the request body Claude Code owns; the loop relies on the
account-level setting (set out of band, audited) to keep the wrapper bash-only.

### Design decisions (settled from the code, revised after review)

**D1. Clean-baseline environment at every call, isolation in BOTH directions.**
Each `claude` invocation runs in a subshell that establishes its routing
environment from a known clean baseline. The `anthropic` route actively
unsets/empties `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_API_KEY`
(native Max/OAuth, no inherited gateway override). A third-party route exports
its own `ANTHROPIC_BASE_URL`/`ANTHROPIC_AUTH_TOKEN` and `ANTHROPIC_API_KEY=`.
The v1 "byte-identical native invocation" requirement is **dropped**;
isolation beats literal identity. `CLAUDE_CONFIG_DIR` is never set (D14
intact).

**D2. Provider definitions are bash-sourceable env vars, not a TOML registry.**
SimpleLoop's runtime constraint is **bash-only** (D4; `jq` is install-time only
per D15). Parsing `claude-profiles.toml` at runtime needs Python/jq, breaking D4
and coupling SimpleLoop to workstation-dotfiles. A provider is defined by:

```
SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL=https://openrouter.ai/api
SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV=OPENROUTER_API_KEY
```

The base URL value is **derived from** the validated interactive spec (not
re-discovered). Adding a provider is defining these vars and naming it in a
`SIMPLELOOP_PROVIDER_<MODE>` - one logical stanza, no code edit.

**D3. `ANTHROPIC_API_KEY=""` is unconditional for any non-`anthropic` provider.**
The interactive spec proved a stale non-empty `ANTHROPIC_API_KEY` silently
reroutes the call to Anthropic. The worst silent failure is severe: the
operator believes the coder is on OpenRouter but it is billing Max quota. So
this is a hard contract of the third-party branch, not a configurable default.

**D4. Missing third-party token => loud pre-dispatch halt, not a 401 retry.**
If a mode is routed to a third-party provider but its `token_env` is unset, the
orchestrator refuses to dispatch that tick, writes `STATUS: NEEDS_HUMAN`
naming the missing env var, exits 0. Converts a silent three-ticks-to-FATAL into
a single loud halt (Principle 5).

**D5. The existing budget is scope-fixed via `budget_scope`, not extended; and
legacy same-day entries count.** The usage log gains `"budget_scope":"max_quota"`
(anthropic) or `"budget_scope":"external_usd"` (third-party). The Max budget sums
`budget_scope=max_quota` ticks only. **Three-way legacy rule:** a log line with
no `budget_scope` field (pre-upgrade, same-day) counts as `max_quota` - so a
mid-day upgrade does not silently widen the guard from 500k to 800k. OpenRouter
ticks are parsed and logged for visibility but excluded from the Max budget.
`budget_scope` (not bare `provider`) is the accounting field, because it
describes the *constraint* the metric matches, and leaves room for a future
`anthropic-api` scope without corrupting accounting.

**D6. `model_family` derivation extended for `vendor/model[1m]`.** Recognise
`vendor/model` ids and the `[1m]` suffix so the per-mode summary tool still
segments correctly.

**D7. The Overseer LLM fallback is routed through the same mechanism, defaults
to Anthropic, in its own clean subshell.** It gets
`SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK` (default `anthropic`) at its own call
site. It is not swept into the coder's provider - the residual auditor reviewing
the supervisor stays on the same provider family as the supervisor for
consistency unless the operator deliberately says otherwise.

**D8. Explicit four-mode map; no clever string conversion.** The four logical
modes are `coder`, `supervisor`, `regrounding`, `overseer-fallback`. The
resolver maps each explicitly to its `SIMPLELOOP_PROVIDER_<MODE>` var (note
`OVERSEER_FALLBACK`, with an underscore - a `tr` uppercasing `overseer-fallback`
would yield the invalid `OVERSEER-FALLBACK`). Unknown mode => fail-closed loud
halt.

**D9. Provider + model compatibility validated before unattended dispatch.**
The two axes are orthogonal but not unrestricted (`anthropic` + `z-ai/glm-5.2`
is syntactically valid, meaningless). Phase 0 establishes the known recommended
pairs; setup validates configured combinations where practical; the first
runtime incompatibility is loud, not three-ticks-to-FATAL.

**D10. Secrets via subshell exports, not a word-split env string.** No
`env $_route_env claude ...` with an `SC2086` exception and a secret in argv.
The routing helper runs `claude` inside a subshell that `export`s its provider
env with properly quoted values, then `exec`s. Cleaner, bash-only (D4-safe),
eliminates the exception, and keeps the token out of a split-able string.

**D11. OpenRouter upstream nondeterminism handled at the account/key level,
accepted as a documented residual.** OpenRouter is a router, not one inference
host; `provider=openrouter` + `model=z-ai/glm-5.2` does not fully say "what
ran this tick." Rather than rename the field, the dedicated key's
account-level provider policy (approved upstream set, data-collecting
providers filtered out per ZDR) is set out of band and verified at setup. The
approved set is a fixed audited configuration, so `provider=openrouter` stays
meaningful for reconstructability; the residual (which upstream *within* the
approved set served a given tick) is accepted and noted, not silently hidden.

### Safe-default review

Per `.claude/rules/safe-defaults.md`, every new default this spec introduces
gets the four-question review.

**Default 1: `SIMPLELOOP_PROVIDER_<MODE>` defaults to `anthropic` for all four
modes; the `anthropic` route establishes a clean baseline.**

- *Default value:* `anthropic` (native Max/OAuth) for all modes; the route
  unsets inherited `ANTHROPIC_BASE_URL`/`ANTHROPIC_AUTH_TOKEN`/`ANTHROPIC_API_KEY`.
- *Worst silent failure:* if the `anthropic` route did *not* clean the baseline
  (the v1 defect), a polluted parent env makes a "native" tick silently run
  through OpenRouter while logged as `budget_scope=max_quota` - silent
  mis-accounting of the exact kind routing observability exists to prevent.
- *Why safe:* cleaning the baseline makes `anthropic` mean Max/OAuth by
  construction, not by env-luck. On an unpolluted install (the common case) the
  unset/export-empty is a no-op equivalent to today; on a polluted install it
  is the difference between correct and silent-wrong.
- *Loud-failure escape hatch:* setting `SIMPLELOOP_PROVIDER_<MODE>=<provider>`
  opts a mode into third-party routing. The per-tick log records
  `provider=`/`budget_scope=` so the active route is visible every tick.

**Default 2: a third-party mode with an unset token env var halts at
`NEEDS_HUMAN` on the first tick.**

- *Default value:* refuse-and-halt (not skip-and-retry).
- *Worst silent failure if wrong:* skip-and-retry burns cron slots silently
  until three-strikes FATAL's, cause (missing key) buried in a log; operator
  finds out in the morning, night wasted.
- *Why safe:* loudest signal at earliest tick; message names the missing env
  var so the fix is one `export` away.
- *Loud-failure escape hatch:* set the token env var in the cron/sourced env.
  No "ignore missing key" flag - that re-opens the silent failure.

**Default 3: `ANTHROPIC_API_KEY=""` unconditional in the third-party branch.**

- *Default value:* always cleared, not configurable.
- *Worst silent failure if wrong:* a stale `ANTHROPIC_API_KEY` makes a
  "third-party" tick silently hit Anthropic, billing Max quota while the
  operator believes they are spending OpenRouter USD - the cost-regression this
  spec exists to control, inverted.
- *Why safe:* safe by construction; no toggle to forget.
- *Loud-failure escape hatch:* none needed; the native path does not clear the
  key, so an all-Anthropic install is unaffected.

**Default 4: the budget sums `budget_scope=max_quota` ticks, including legacy
absent-field lines.**

- *Default value:* budget scope = `max_quota` (all pre-change ticks plus
  post-change Anthropic ticks).
- *Worst silent failure if wrong:* (a) summing all ticks: OpenRouter ticks trip
  the Max budget from non-Max spend, halting overnight with a misleading
  "budget exceeded"; (b) requiring the `budget_scope` field: legacy same-day
  entries are dropped, widening a 500k guard to 800k on upgrade day.
- *Why safe:* `quota_tokens` is a proxy for Max-plan load; OpenRouter ticks
  produce no Max-plan load, so excluding them keeps the metric honest
  (Principle 31). The three-way legacy rule keeps the guard at its configured
  width across the upgrade.
- *Loud-failure escape hatch:* `SIMPLELOOP_DAILY_TOKEN_BUDGET=0` disables
  enforcement (existing behaviour). Per-tick logging still runs.

**Default 5: a successful Max-scoped invocation with unparseable usage is a
loud accounting failure, not a zero-token tick.**

- *Default value:* fail-closed for `max_quota`; `quota_tokens` unset/zero on a
  *successful* Max tick => loud halt, not a silent 0.
- *Worst silent failure if wrong:* a telemetry format change silently produces
  `quota_tokens=0`, disabling the budget - the budget stops protecting
  overnight with no signal.
- *Why safe:* fail-closed preserves the guard; the operator is told the parser
  broke rather than the loop running unbounded on Max quota.
- *Loud-failure escape hatch:* for `external_usd` ticks (no in-loop USD
  enforcement), unknown cost is logged loud-but-not-necessarily-halt - an owner
  choice recorded in Open Questions.

**Default 6: third-party routing requires `THIRD_PARTY_EGRESS_OK=1` per project.**

- *Default value:* unset => any `SIMPLELOOP_PROVIDER_<MODE>=<non-anthropic>`
  halts loudly at setup/first tick with a data-boundary message.
- *Worst silent failure if wrong:* a fleet-wide inherited
  `SIMPLELOOP_PROVIDER_CODER=openrouter` silently makes every project egress
  source/prompts/tool-results to a third party, including projects with
  confidentiality constraints the operator never evaluated.
- *Why safe:* per-project explicit opt-in makes the data-boundary decision a
  deliberate act per repo, not an inherited default.
- *Loud-failure escape hatch:* set `THIRD_PARTY_EGRESS_OK=1` in the project's
  own config (not a fleet file), having configured the dedicated key's ZDR +
  spend limit.

## Constraints

- **D4: bash-only at runtime.** No Python, no `jq`, no new binary in the hot
  path. Provider config is bash env vars; routing is subshell exports. The
  OpenRouter setup-time verification (current-key endpoint) may use `curl`
  once at install (install-time, like `jq` per D15), never per-tick.
- **D14 cwd anchoring is load-bearing and must not break.** The routing
  mechanism must not set `CLAUDE_CONFIG_DIR`. Single most important invariant
  for a maintainer touching this code.
- **Zero Data Retention (owner hard constraint, O4).** Third-party routing is
  only permitted against a provider endpoint configured for ZDR. The dedicated
  OpenRouter key must have account-level privacy controls (opt out of
  data-collecting providers) set out of band and verified at setup. Applies to
  provider routing only, not to plugins/tools the operator enables.
- **External spend-limit prerequisite (O1 revised).** Unattended third-party
  routing requires a dedicated OpenRouter key with an enforced hard `limit`.
  `simpleloop-setup.sh` queries the current-key endpoint and refuses/warns
  loudly if `limit` is null.
- **Per-project egress opt-in.** `THIRD_PARTY_EGRESS_OK=1` must be set in the
  project's own config before any mode routes to a third party.
- **Clean baseline both directions (D1).** Every `claude` call - including the
  `anthropic` route - establishes its routing env from a clean baseline.
  Polluted-parent test is an architectural acceptance blocker.
- **Budget correctness across upgrade (D5).** Legacy same-day entries count as
  `max_quota`; the guard does not widen on upgrade day. Mixed legacy/new
  regression test is an acceptance blocker.
- **Backwards compatibility.** An install with none of the new env vars set
  behaves cleanly-native to today (all-Anthropic, existing budget semantics).
  `simpleloop-setup.sh --migrate` must not regress existing installs.
- **No secrets in tracked files.** Provider definitions name the *env var*,
  never the key value. The Phase 0a fixture is sanitised before commit; the
  raw capture is gitignored/deleted.
- **The spike precedes the parser change (O3).** The provider-aware parser/log
  change is not finalised until Phase 0a has captured a real response and 0b
  has exercised the coder harness contract. Building on an assumed JSON shape
  violates Principle 33; declaring glm-5.2 the recommended coder without a
  multi-turn dogfood declares unvalidated suitability.

## Prior Art

- `workstation-dotfiles/docs/plans/2026-08-06-claude-multi-provider-design.md`
  - the interactive multi-provider design. Source of the validated OpenRouter
  env-var contract and the "base URL has no `/v1`" gotcha.
- `workstation-dotfiles/config/claude-profiles.toml` - the registry pattern
  (provider = data, not code) this spec mirrors in a bash-sourceable form.
- `simpleloop/docs/plans/2026-05-11-simpleloop-token-optimisation.md` - the
  per-mode model selection and `quota_tokens` budget this spec extends.
- `simpleloop/bin/simpleloop-run.sh:591-639` - existing per-mode model
  resolution; provider resolution mirrors its precedence shape.
- `simpleloop/bin/simpleloop-run.sh:732-740` and `:900-901` - the two `claude`
  call sites; clean-baseline routing lands at both.
- OpenRouter API docs (verified 2026-08-07): current-key endpoint returns
  `limit`/`limit_remaining`/`limit_reset`/`usage*`; privacy/provider-logging
  docs describe account-wide data-policy filtering and per-request
  data-policy requirements (the loop uses the account-level layer).

## Dependencies

**Internal:**

- `bin/simpleloop-run.sh` - the orchestrator; both `claude` call sites and the
  usage parser/log live here.
- `bin/simpleloop-usage-summary.sh` - per-mode usage breakdown; needs
  `budget_scope`/`provider` and `vendor/model[1m]` family derivation.
- `bin/simpleloop-setup.sh` - install scaffolding; emits new env vars, runs
  the OpenRouter current-key + ZDR verification, prints accepted-risk notes.
- `templates/settings-patch.json` - unchanged (permissions, not routing).
- `tests/model_pinning.bats`, `tests/token_budget.bats` - extended; new
  `tests/provider_routing.bats` (resolution, clean-baseline both directions,
  four-mode map, missing-token halt, compatibility), `tests/budget_scope.bats`
  (three-way legacy rule, parser-failure-loud).

**External:**

- Claude Code 2.1.224+ - honours `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`,
  `--model` (incl. `vendor/model[1m]`), `--print`, `--output-format json`,
  `--append-system-prompt`. The `ANTHROPIC_API_KEY`-empty contract is required
  for OpenRouter routing.
- OpenRouter Anthropic-compatible endpoint - base URL `https://openrouter.ai/api`
  (no `/v1`). Requires `OPENROUTER_API_KEY`. Current-key + privacy/provider
  controls verified 2026-08-07.
- `curl` - install-time only, for the current-key endpoint verification (D15
  parity: install-time tooling).
- The fleet `webdav` CLI - for archiving this spec to Alchemy.

## Proposed Design (illustrative)

Design, not implementation; exact idioms finalised during TDD. Shown so the
reviewer can see the shape and the review fixes.

### Provider definition (operator sets once, in a sourced cron env file)

```bash
# One stanza per third-party provider. Names a token ENV VAR, never the key.
SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL=https://openrouter.ai/api
SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV=OPENROUTER_API_KEY
```

### Per-mode provider assignment (the new axis) + egress opt-in

```bash
# Runtime safe default for every mode is "anthropic" (clean native Max/OAuth).
SIMPLELOOP_PROVIDER_CODER=openrouter
SIMPLELOOP_PROVIDER_SUPERVISOR=anthropic
SIMPLELOOP_PROVIDER_REGROUNDING=anthropic
SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK=anthropic
# Per-project explicit data-boundary opt-in (not inherited fleet-wide).
THIRD_PARTY_EGRESS_OK=1
```

Model selection (`SIMPLELOOP_MODEL_<MODE>`) is unchanged and orthogonal. The
recommended profile pairs them:

```bash
SIMPLELOOP_MODEL_CODER=z-ai/glm-5.2[1m]          # OpenRouter
SIMPLELOOP_MODEL_SUPERVISOR=claude-opus-4-7      # Anthropic
SIMPLELOOP_MODEL_REGROUNDING=claude-opus-4-7    # Anthropic
```

### Routing helper (bash, subshell exports, explicit four-mode map, clean baseline)

Sketch (uses bash indirect expansion `${!var}`, not `eval`; provider ids
validated against a whitelist):

```bash
# Maps a logical mode to its provider var name. Explicit; no tr-based coercion.
_provider_var_for_mode() {
    case "$1" in
        coder)             echo SIMPLELOOP_PROVIDER_CODER ;;
        supervisor)         echo SIMPLELOOP_PROVIDER_SUPERVISOR ;;
        regrounding)        echo SIMPLELOOP_PROVIDER_REGROUNDING ;;
        overseer-fallback)  echo SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK ;;
        *) return 1 ;;   # fail-closed: unknown mode
    esac
}

# Runs claude with a clean-baseline routing env for $1=mode, passing all
# remaining args as claude's properly-quoted argv. Exits non-zero on halt.
run_routed_claude() {
    local mode="$1"; shift
    local pvar; pvar="$(_provider_var_for_mode "$mode")" || {
        halt_needs_human "unknown logical mode '$mode'"; exit 0; }
    local provider="${!pvar:-anthropic}"

    # Clean baseline: start from no inherited routing creds in EITHER branch.
    (
        unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY

        if [ "$provider" = "anthropic" ]; then
            : # native Max/OAuth; creds resolved by claude from ~/.claude
        else
            # Validate provider id against a whitelist before indirect lookup.
            case "$provider" in openrouter) ;; *) halt_...; exit 0;; esac
            local p="SIMPLELOOP_PROVIDER_$(echo "$provider" | tr '[:lower:]' '[:upper:]')"
            local base_url="${!p_BASE_URL:-}" token_env="${!p_TOKEN_ENV:-}"  # (resolved explicitly)
            # ...missing-config / missing-token loud halt (D4)...
            export ANTHROPIC_BASE_URL="$base_url"
            export ANTHROPIC_AUTH_TOKEN="${!token_env}"
            export ANTHROPIC_API_KEY=          # D3: unconditional empty
        fi
        exec claude "$@"
    )
}
```

(The `${!p_BASE_URL}` indirection is illustrative; the real implementation
constructs the two var names explicitly to avoid the v1 mode-name bug. The
point is: subshell + exports + quoted argv, no word-split secret string.)

### Call-site change (both sites)

```bash
# Main dispatch (:734)
run_routed_claude "$LOGICAL_MODE" \
    --append-system-prompt "$(cat "$PROMPT_FILE")" \
    --print --output-format json --model "$MODEL" "$USER_MSG" \
    >"$CLAUDE_OUT" 2>&1 || EXIT_CODE=$?

# Overseer fallback (:901) - same helper, LOGICAL_MODE=overseer-fallback
```

The `anthropic` branch unsets inherited creds and `exec`s `claude` with no
overrides - clean native, not "inherit whatever." A polluted parent env cannot
make a native tick route elsewhere.

### Usage-log + budget scope (D5/D6) + parser-failure (D5/Default 5)

The log line gains `"provider":"$provider"` and `"budget_scope":"$scope"`. The
budget sum narrows with the three-way legacy rule:

```bash
# max_quota = lines with budget_scope=max_quota, PLUS legacy lines with no
# budget_scope field (pre-upgrade same-day entries count).
TODAY_TOKENS=$( { awk '
    /"budget_scope":"max_quota"/ { ok=1 }
    /"budget_scope":"external_usd"/ { ok=0 }
    /"quota_tokens"/ && ok!=0 { match($0,/quota_tokens.../); ... }
    # legacy line (no budget_scope) => ok defaults to 1 (max_quota)
  ' "$USAGE_LOG"; } || true )
```

(Awk, not nested grep, so the legacy-absent-field case is first-class; exact
implementation finalised in TDD. The invariant is: absent `budget_scope` =>
`max_quota`; `external_usd` ticks excluded.)

Parser-failure: if a `max_quota` tick's `quota_tokens` cannot be parsed on a
*successful* (exit 0) claude invocation, write a loud `NEEDS_HUMAN` accounting
failure, not a 0. For `external_usd` ticks, unknown cost is logged loud but
does not halt (no in-loop USD enforcement).

The exact JSON field names for OpenRouter usage are **confirmed by Phase 0a
before this is finalised** - if the schema differs, the parser forks by
`budget_scope` rather than assuming one shape.

## Build Phases

**Phase 0a - Real-output spike (gate, O3, [R&D]).** Throwaway, scratch dir.
Run one `claude --print --output-format json` call through OpenRouter with
`z-ai/glm-5.2[1m]` against a trivial prompt exercising one tool (`Read` a small
file). Capture: (1) does the JSON contain `input_tokens`,
`cache_creation_input_tokens`, `cache_read_input_tokens`, `output_tokens`,
`total_cost_usd` in the shape the parser greps? (2) did the tool call execute?
(3) is `--output-format json` honoured through OpenRouter at all? **Sanitise**
the capture (remove secrets/identifiers/non-contract metadata, keep authentic
usage/schema structure, explicit placeholders), commit as
`tests/fixtures/openrouter-print-usage.json`; `.gitignore`/delete the raw
capture. Go/no-go for the parser shape.

**Phase 0b - Mini-dogfood (gate, O3, [R&D]).** A disposable tiny repo, 3+ tasks
that exercise the real coder harness contract: read existing source; make a
constrained edit (`Edit`); run a test through `Bash`; correct a deliberately
failing result; update `HANDOFF` correctly; respect a denied operation; leave
`WORKPLAN` unchanged. More than one coder turn. This is the go/no-go for
making glm-5.2 the **recommended coder configuration** (not for the routing
mechanism, which ships regardless). If it fails, the recommended profile
reverts to coder-on-Anthropic until a more capable OpenRouter coder exists.

**Phase 1 - Provider routing with clean-baseline isolation (the main change).**
TDD: `tests/provider_routing.bats` first. `run_routed_claude`, the explicit
four-mode map, clean-baseline at both call sites, missing-token loud halt,
`anthropic`-route unsets inherited creds, polluted-parent isolation test,
compatibility check. Native path produces a clean (unset-creds) `claude`
invocation, asserted by intercepting the command in a stub.

**Phase 2 - Usage log + budget_scope + parser-failure.** TDD: extend
`tests/token_budget.bats`, new `tests/budget_scope.bats`. Add
`provider`/`budget_scope` fields; three-way legacy rule; parser-failure-loud
for `max_quota`; extend `model_family` for `vendor/model[1m]`; update
`simpleloop-usage-summary.sh` to segment by `budget_scope`.

**Phase 3 - Setup: external prerequisites + egress opt-in + templating.**
`simpleloop-setup.sh` emits the new env vars (commented), runs the OpenRouter
current-key verification (refuse/warn if `limit` null), verifies ZDR/privacy
controls configured on the key, enforces `THIRD_PARTY_EGRESS_OK=1` before
allowing third-party config, prints the O1 operational note. `--migrate`
additive-merge safe.

Each phase is a green-to-green commit (Principle 15). 0a/0b are `[R&D]`
(genuine technical uncertainty per fleet git convention).

## Acceptance Criteria

- An install with none of `SIMPLELOOP_PROVIDER_*` set produces a clean native
  `claude` invocation (inherited routing creds unset, flags unchanged), proven
  by a bats test that intercepts the dispatched command.
- **Polluted-parent isolation (both directions):** given a parent env
  containing fake `ANTHROPIC_BASE_URL`/`ANTHROPIC_AUTH_TOKEN`, an `anthropic`
  supervisor tick still takes the native Max path (creds unset before
  invocation) - asserted by test. And a `coder=openrouter` tick in the same
  polluted env uses the OpenRouter creds, not the polluted ones.
- With `SIMPLELOOP_PROVIDER_CODER=openrouter` and the OpenRouter stanza set, a
  coder tick invokes `claude` with `ANTHROPIC_BASE_URL=https://openrouter.ai/api`,
  `ANTHROPIC_AUTH_TOKEN` from `$OPENROUTER_API_KEY`, `ANTHROPIC_API_KEY` empty -
  asserted by test.
- With `SIMPLELOOP_PROVIDER_CODER=openrouter` but `OPENROUTER_API_KEY` unset,
  the first coder tick writes `STATUS: NEEDS_HUMAN` naming `OPENROUTER_API_KEY`
  and does **not** invoke `claude` - asserted by test.
- A supervisor tick on the same install (no `SIMPLELOOP_PROVIDER_SUPERVISOR`)
  invokes `claude` with no `ANTHROPIC_BASE_URL`/`ANTHROPIC_AUTH_TOKEN` override
  (clean native) - the mixed-provider, same-shell case, asserted by test.
- The Overseer LLM fallback, enabled with
  `SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK` unset, routes clean-native Anthropic,
  asserted by test.
- The four-mode map is explicit: `overseer-fallback` resolves
  `SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK` (underscore), not the invalid
  `OVERSEER-FALLBACK` - asserted by test; an unknown mode fails closed.
- The usage log line includes `"provider"` and `"budget_scope"`; the daily
  budget sums `max_quota` ticks only, AND counts legacy absent-field same-day
  lines as `max_quota` - proven by a test seeding an over-budget mix of
  legacy + new anthropic + new openrouter ticks and asserting the budget trips
  on the anthropic tokens (legacy + new) and excludes openrouter.
- A successful `max_quota` tick with unparseable `quota_tokens` writes a loud
  `NEEDS_HUMAN` accounting failure, not a zero-token log line - asserted by
  test.
- `tests/fixtures/openrouter-print-usage.json` exists, is a real captured
  response, and is sanitised (no secrets/identifiers; raw capture gitignored).
- `SIMPLELOOP_PROVIDER_CODER=openrouter` without `THIRD_PARTY_EGRESS_OK=1`
  halts loudly with a data-boundary message at setup/first tick - asserted.
- `simpleloop-setup.sh --migrate` on an existing install is a clean no-op for
  routing and additively records the new env vars.
- `simpleloop-setup.sh`, when a third-party provider is configured, verifies
  the dedicated key has a non-null `limit` (refuses/warns otherwise) and ZDR
  configured, and prints the O1 note (external USD guard, operator sets
  OpenRouter per-key cap).
- `ruff check`/`shellcheck` (per project tooling) clean on changed files;
  `bats tests/` green.
- `grep` for any secret value across changed tracked files returns nothing.

## Open Questions

None blocking. Items flagged as accepted risk, owner choice, or follow-up:

- **OpenRouter `--print` tool-use reliability (settled by Phase 0b - PASS).**
  The 0b mini-dogfood (`tools/phase0b-dogfood.sh`) ran glm-5.2 as coder on
  OpenRouter over 2 multi-turn ticks against a disposable repo with a 2-task
  WORKPLAN. Result: PASS - both tasks completed (Edit + Bash(pytest) + git
  commit + STATUS=BLOCKED completion-claim each), conventional-commit messages,
  green-to-green (2→3 tests passing), WORKPLAN left untouched by the coder. The
  model even *refused* to advance past Task 1 while a supervisor had not
  ticked the box - correct contract adherence over premature progress. glm-5.2
  is the recommended coder on OpenRouter. (Cost: ~$10.81 across all 0b
  iterations; a clean single run is ~$1-2.)
- **OpenRouter usage JSON schema (settled by Phase 0a).** Confirmed: the
  OpenRouter `usage` block uses the SAME field names as Anthropic, and the
  camelCase `modelUsage` block cannot match the underscore-grep parser. No
  parser fork needed; extraction is provider-agnostic. Fixture:
  `tests/fixtures/openrouter-print-usage.json`.
- **`external_usd` parser-failure disposition (owner choice).** For
  `external_usd` ticks, unknown cost is currently specified as log-loud-but-
  not-halt (no in-loop USD enforcement). The owner may prefer to halt on any
  unparseable usage regardless of scope for uniformity. Open; not blocking
  because the `max_quota` fail-closed path is the safety-critical one and is
  decided.
- **OpenRouter upstream nondeterminism (accepted residual, D11).** `provider=
  openrouter` does not name the specific upstream inference host that served a
  tick. Mitigated by a fixed, audited approved-upstream set on the dedicated
  key; the residual (which upstream within the set) is accepted and documented,
  not silently hidden. If future reconstructability needs the specific upstream,
  OpenRouter response headers may carry it - a follow-up, not in scope.
- **Permission-mode gap (FOLLOW-UP surfaced by 0b, not in this spec's scope).**
  The orchestrator invokes `claude --print` with NO `--permission-mode` flag,
  so it runs in DEFAULT permission mode - which blocks on interactive approval
  for any tool not explicitly matched in `.claude/settings.json`. The real loop
  works because target projects pre-approve exact source-file paths there. But
  0b found that even broad `Edit(*)`/`Write(*)`/`Bash(*)` allow rules do NOT
  auto-approve in default mode; the 0b dogfood injects `--permission-mode
  acceptEdits` via a PATH wrapper to isolate the glm-5.2 question. This is a
  latent SimpleLoop gap (affects Anthropic too, not just OpenRouter): the
  orchestrator could pass `--permission-mode acceptEdits` itself so the
  allow-list is sufficient without a human at the read-loop. Worth its own
  follow-up; deliberately NOT fixed here to keep the multi-provider change
  focused.

  **RESOLVED 2026-08-07 (later the same day), outside this spec as intended.**
  `SIMPLELOOP_PERMISSION_MODE` (default `acceptEdits`) is now resolved once and
  passed at both `claude` call sites; unrecognised modes and
  `bypassPermissions` refuse pre-dispatch. The 0b dogfood's PATH wrapper is
  removed and an authorised re-run returned `VERDICT: PASS` with the flag
  coming from the orchestrator. See `tests/permission_mode.bats`, the closed
  entry in `docs/plans/OUTSTANDING-WORK.md`, and §9 of the implementation
  report.

- **Provider/model coherence (D9) shipped late, not with the original phases.**
  D9 was decided in this spec but no phase implemented it; a post-review pass
  added `_model_provider_incoherence()` in `bin/simpleloop-run.sh`. A
  `claude-*` model id is now coupled to the `anthropic` provider in both
  directions, refusing pre-dispatch rather than failing three ticks into
  FATAL. Consequence for anyone editing tests or configs: routing a mode to a
  third party REQUIRES also setting that mode's `SIMPLELOOP_MODEL_*`. See
  `tests/provider_model_coherence.bats`.

## Notes for whoever implements this

1. Run Phase 0a then 0b first; do not write the parser change until the 0a
   fixture is sanitised and committed, and do not declare glm-5.2 the
   recommended coder until 0b passes. Both are `[R&D]`-prefixed in git.
2. The load-bearing invariant: **never set `CLAUDE_CONFIG_DIR` from the loop**
   - it undoes D14. Route via env vars only, in a clean subshell.
3. The second load-bearing invariant: **every `claude` call cleans its
   baseline, including the `anthropic` route.** Isolation in both directions
   or the budget silently mis-accounts.
4. Keep provider selection and model selection orthogonal but validate
   compatibility (D9); do not collapse them into one var.
5. The "no in-loop USD budget" owner decision (O1) means no USD engine in
   SimpleLoop; it does **not** mean "spend is unbounded" - the external
   OpenRouter key `limit` is the guard. And it does **not** mean "do not touch
   the parser" - the existing budget still needs the `budget_scope` three-way
   fix (D5) to stay correct under mixed providers and across upgrade day.
6. Two physical `claude` call sites, four logical modes, both get the
   clean-baseline routing helper.
7. Sanitise the 0a fixture before commit; the raw capture never enters the repo.
