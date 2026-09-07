# Experiment 02 — frozen SimpleLoop harness

**Harness code: `55e7eb61bccf3fe17c78edc91ec5cb03404e219e`** — the last commit that changes behaviour.
**Freeze record: the commit that adds this note, tagged `experiment-02-harness-v2`.**

> **Supersedes `experiment-02-harness`.** That tag could not run the
> experiment. Four extractors parsed the `--output-format json` envelope as
> plain text, so the verifier was never dispatched, no task could close, and
> the Overseer halted every supervisor tick on the envelope's own
> `session_id`/`uuid` hex. All 389 tests passed throughout: their stubs
> printed real lines before a small JSON blob, and the fixture was not the
> artefact. Fixed in `55e7eb61bccf3fe17c78edc91ec5cb03404e219e`; do not run Experiment 02 on the v1 tag.

Re-frozen 2026-09-07. Bats suite 412/412 green at that commit.

> **What this page is.** The exact SimpleLoop the experiment runs on, what it
> guarantees, how the two arms are selected, and what the results may not be
> used to claim.

---

## 1. What is frozen

Everything through contract v6, plus the manual A/B selector and the evidence
assembler:

| Layer | Contract | Gives |
|---|---|---|
| Specification identity | v3 `docs/SPEC-AUTHORITY.md` | `SPEC_ID`, `SPEC_GENERATION`, WORKPLAN byte-immutable to both modes, runner-owned progress |
| Candidate identity + freshness | v2 `docs/CANDIDATE-IDENTITY.md` | `CANDIDATE_ID` (tree OID), `CANDIDATE_GENERATION` bumped by construction on every writer dispatch |
| Candidate policy identity | v2 | `CANDIDATE_POLICY_ID`; every exclusion carries a reason |
| Runner authority | v4 `docs/RUNNER-AUTHORITY.md` | proposal / observation / transition / operator action kept distinct; `.simpleloop/state` authoritative |
| Candidate-bound deterministic gate | v5 `docs/FRESH-VERIFICATION.md` | `GATE_REQUIREMENT` (policy) vs `GATE_VERDICT` (observation), bound to the candidate measured |
| Fresh adversarial verification + bounded repair | v5 | runner-built packet, verdict bound to the full tuple, `MAX_REPAIR_CYCLES=2` |
| Isolated verifier workspace | v6 `docs/WORKSPACE-ISOLATION.md` | the verifier's filesystem IS `CANDIDATE_ID`; no builder narrative in it |

**Deliberately not in it, and not to be added before the experiment:** fleet
dispatch, automatic topology routing, builder-worktree management,
`EVIDENCE_ID`, separate OS identities, containers, further verifier features.

Changing the harness mid-experiment invalidates the comparison. If something
must change, both arms re-run from the new commit, and the packets say so —
`HARNESS_COMMIT` is recorded in every run's `.simpleloop/run_start`.

## 2. The two arms

One axis. Everything else is held constant by using the same commit, the same
base, the same specification and the same defaults.

| | **Arm A** | **Arm B** |
|---|---|---|
| Selector | `SIMPLELOOP_ARM=A` | `SIMPLELOOP_ARM=B` |
| Builder | coding-agent | coding-agent |
| Deterministic gate | yes, candidate-bound | yes, candidate-bound |
| Acceptance by | the CONTINUITY SUPERVISOR — same project, reads `context.md` and `HANDOFF.md` | a FRESH ISOLATED ADVERSARIAL VERIFIER — own workspace, no narrative, tries to reject |
| Repair loop | none | `MATERIAL_DEFECTS` ⇒ findings ⇒ builder repairs ⇒ **new** verifier, max 2 cycles |
| Resolves to | `SIMPLELOOP_VERIFIER=0` | `SIMPLELOOP_VERIFIER=1`, `SIMPLELOOP_VERIFIER_WORKSPACE=1`, `SIMPLELOOP_MAX_REPAIR_CYCLES=2` |

**Arm A is not "no review".** It is the pre-v5 topology: a reviewer that shares
the builder's narrative and is not independent of it. That is the thing arm B
is being compared against, and the packet names the difference explicitly via
`REVIEWED_BY` rather than leaving both to read as "APPROVE".

An unknown arm exits 2 before any dispatch. Per-variable overrides still win
over the preset, so a deliberate variation is possible — and it lands in
`arm_log`, where the evidence packet will report it.

## 3. Running an arm

The worktrees are created externally, from the same cal-mcp base commit, and
both receive the same `WORKPLAN.md`.

```bash
# once per arm, after the worktree exists
~/simpleloop/bin/simpleloop-setup.sh /path/to/cal-mcp-arm-a 15
```

Then edit that project's `.simpleloop/run.sh` to declare the arm and a
**per-arm usage directory**:

```bash
export SIMPLELOOP_ARM=A
export SIMPLELOOP_USAGE_DIR="$HOME/.simpleloop/usage-cal-mcp-arm-a"
```

The usage directory is GLOBAL by default. Two arms sharing one produces a
token figure that is the machine's, not the arm's. The evidence packet
attributes by project tag as a backstop and says so, but a separate directory
is the honest measurement.

Four things to confirm on the first tick of each arm, from
`.simpleloop/log/`:

1. `arm=A` (or `B`) with the expected toggles;
2. `run baseline recorded:` with the intended `BASE_SHA`;
3. `GATE_REQUIREMENT=required` — a gate-free arm cannot be compared to a
   gated one;
4. for arm B only, `verifier workspace:` on the first review tick.

## 4. The evidence packet

```bash
SIMPLELOOP_USAGE_DIR=~/.simpleloop/usage-cal-mcp-arm-a \
  ~/simpleloop/bin/simpleloop-evidence.sh \
  --project /path/to/cal-mcp-arm-a --out ~/exp02/evidence-a
```

Contents, all measured by the script or copied verbatim from a file the
runner wrote — no agent's account of its own work is evidence here:

| Path | What |
|---|---|
| `INDEX.md` | read first: identity, timing, usage, gate, review, diff summary |
| `SPEC.md` | the specification verbatim |
| `run_start` | base identity, start time, harness commit, declared arm |
| `state` | final runner state (status, reason, final tuple) |
| `progress` | runner-owned task closures |
| `candidate.diff` | exact base → final candidate, **both sides policy-filtered** |
| `candidate-policy` | what "candidate" meant for this run |
| `gate_result`, `gate_requirement` | recorded gate policy + verdict, candidate-bound |
| `review/gate.out` | RAW deterministic gate output |
| `review/packet.md` | exactly what the verifier was given (arm B) |
| `review/defects.md`, `review/repair_cycles` | findings and cycles used (arm B) |
| `review_state` | the recorded verdict, its `REVIEWED_BY`, and the tuple it binds to |
| `arm_log` | the arm resolved on every tick, append-only |
| `control.log` | any operator intervention, with its mandatory reason |
| `overseer-audit.log` | the process-auditor's own record |
| `usage.jsonl` | raw usage records; `INDEX.md` summarises this project's only |
| `log/` | every tick log |
| `narrative/` | `HANDOFF.md`, `context.md` — included for the reader, **labelled as an account, not a measurement** |

The packet refuses to paper over three gaps, because each would otherwise
read as a result: an unresolvable identity reports the diff **UNAVAILABLE**
rather than as an empty diff; usage from another project is counted
separately and named; a specification change or an arm change mid-run is
flagged at the top rather than averaged over.

## 5. Preconditions, measured 2026-09-07

Three things about the harness that are non-obvious and were checked rather
than assumed, and one thing about cal-mcp that is not ready.

**The daily token budget follows the usage directory.** The budget check reads
`$SIMPLELOOP_USAGE_DIR/$TODAY.jsonl`, so giving each arm its own usage
directory (section 3) also gives each arm its own 500,000-token budget. Share
one directory and the arms share one budget: whichever runs second halts
early, and the halt looks like a result.

**The concurrency lock is per project** (`.simpleloop/run.lock`, `flock -n`).
Two arms in two worktrees can run on the same cron interval without racing.

**The verifier workspace root is per project too**, keyed on the project's
basename plus a hash of its path, so two arms never share workspaces.

**cal-mcp has no deterministic gate today.** Measured at `c47355e`: no
`checks.sh`, no `make check` target. `pyproject.toml` configures pytest, ruff
and mypy, but nothing composes them into one exit code. Under the default
`SIMPLELOOP_GATE_REQUIREMENT=auto` that resolves to `none` / `NOT_REQUIRED`,
and **both arms would complete without a gate ever running** — the packets
would say so honestly, and the experiment would have measured nothing about
deterministic gates.

What the gate covers decides what "green" means for both arms, so it is a
specification decision, not a harness one. Something of this shape, in
`checks.sh` at the cal-mcp worktree root, would resolve it:

```bash
#!/usr/bin/env bash
set -euo pipefail
ruff check src tests
ruff format --check src tests
mypy src
pytest -q
```

Set `SIMPLELOOP_GATE_REQUIREMENT=required` on both arms as well, so a gate
that goes missing mid-run reads `UNAVAILABLE` rather than quietly becoming a
gate-free project.

## 6. What the results may NOT claim

State these before comparing anything.

- **Two arms are n=1 each.** One run per arm compares two samples, not two
  topologies. Say "in this run", not "arm B catches more defects".
- **Mutation prevention is not implemented** (v6, three claims). The verifier
  shares the uid; content isolation and mutation detection are proven,
  prevention is not.
- **Elapsed time includes cron pacing.** It is wall-clock between the first
  tick and the last transition, so tick interval and `NEXT_TICK_AFTER` waits
  are inside it. Compare arms only if both used the same interval.
- **Arm A is a non-independent reviewer, not the absence of review.** A
  finding about arm A is about a reviewer sharing the builder's narrative.
- **`review_state` records the accepted verdict only.** REJECT and UNBLOCK
  verdicts appear in the tick logs, not there.
- **The deterministic gate is the project's, not the harness's.** Whatever
  cal-mcp's `checks.sh` / `make check` covers is the whole of what "green"
  means; a gate that tests little makes both arms look good.
