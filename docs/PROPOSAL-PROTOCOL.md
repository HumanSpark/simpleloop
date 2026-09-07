# Dispatch proposal protocol

**Contract version: 7** (2026-09-07). Builds on `docs/RUNNER-AUTHORITY.md` (v4),
which established that agent output is a *proposal*. This one establishes how a
proposal is *delivered*.

> **What this governs.** How the runner learns what an agent decided — and why
> it is no longer by reading what the agent said.

---

## Why

Contract v4 already said agent output was untrusted proposal. It did not say how
a proposal arrives, and the answer was: by grepping the agent's prose. Three
production defects in a single day, all invisible to a green suite, came from
that one assumption:

| | assumed | actual |
|---|---|---|
| permissions | the agent can run the project's gate | `./checks.sh` and `venv/bin/*` were denied |
| transport | the response is text with lines | one line of JSON, reply inside `"result":"…"` |
| scope | the response contains the whole turn | `--print` returns the FINAL message only |

The third is why this is a file and not a better regex. A supervisor read the
diff, judged correctly, said `VERDICT: APPROVE`, made tool calls, and finished
with a summary. `--print` returned the summary. The runner recorded nothing: no
task could close, and one arm of an A/B experiment could not record acceptance
at all — while the tick logged as healthy.

**"Put the structured line last" is not a fix.** It is an instruction the model
may follow, and a protocol is something it cannot accidentally satisfy or
accidentally miss. Conversational prose is not a machine interface.

## The surface

The runner creates a fresh, uniquely named path for **every** dispatch and tells
the agent about it in three space-delimited machine tokens at the top of the
user message:

```
PROPOSAL_PATH=<absolute path>  PROPOSAL_DISPATCH_ID=<id>  PROPOSAL_ROLE=<role>
```

Those tokens appear **only** there, never in a prompt template. An earlier draft
put the path inside a sentence — the path then ended in the sentence's full
stop — and used a bare `DISPATCH_ID=` that matched a placeholder in the system
prompt first. Both were the same lesson as the rest of this contract: anything
meant to be parsed gets an unambiguous token.

**Outside candidate identity by construction.** The default path is under
`.simpleloop/dispatch/`, which is gitignored, so a proposal can never become
part of the thing under review. The verifier's path is inside its own isolated
workspace instead, so satisfying the protocol never requires it to reach into
the project it is isolated from.

## The format

Plain `KEY=VALUE` lines, nothing else, written once.

```
PROPOSAL_PROTOCOL=1
DISPATCH_ID=<the id from PROPOSAL_DISPATCH_ID>
ROLE=<coding-agent | supervisor | verifier>
TYPE=<see table>
SUMMARY=<one line>
VERDICT=<when TYPE=verdict>
COMPLETED_TASK=<optional, supervisor, VERDICT=APPROVE>
```

| Role | Legal `TYPE` | Legal `VERDICT` |
|---|---|---|
| `coding-agent` | `review_request`, `blocker`, `in_progress`, `noop` | — |
| `supervisor` | `verdict`, `noop` | `APPROVE`, `REJECT`, `UNBLOCK`, `ESCALATE-NEEDS-HUMAN` |
| `verifier` | `verdict`, `noop` | `APPROVE`, `MATERIAL_DEFECTS` |

**`noop` exists on purpose.** Without it the protocol would force a reviewer
that could not decide to invent a verdict, which is exactly the false-green
pressure the rest of this system removes. A noop proposes nothing and
transitions nothing — but it is still a proposal, so silence remains a
violation.

## Validation, and what it does not do

Validation answers only *"is this a well-formed claim, from the agent I
dispatched, this tick, in the role I gave it?"* It never answers *"is the claim
true"*. Truth is still the v2–v6 invariants: specification, candidate,
generation, policy, gate and review are all re-checked before any consequential
transition. **A structured proposal is a tidier way to make a claim, not a way
to make it true.**

Every one of these fails closed, with no fallback to reading prose:

| Condition | Refusal |
|---|---|
| no file written | `no proposal was written to <path>` |
| empty file | `the proposal file is empty` |
| `PROPOSAL_PROTOCOL` ≠ 1 | unsupported protocol |
| `DISPATCH_ID` mismatch | stale or replayed proposal |
| `ROLE` ≠ dispatched mode | wrong-role proposal |
| `TYPE` illegal for role | not legal for this role |
| `TYPE=verdict`, `VERDICT` missing or illegal | verdict required / not legal for role |
| `SUMMARY` missing | required field |
| any key repeated | conflicting proposal — written once, not amended |

A refusal halts the tick: `STATUS: NEEDS_HUMAN`, reason `proposal_refused`,
recoverable with `bin/simpleloop-control.sh resume`. **There is deliberately no
fallback.** Falling back to prose would reintroduce the defect this protocol
replaces, and would do it on the exact tick where the protocol was already
broken.

The runner also deletes any file at the path before dispatch, so a leftover from
an earlier tick can never be read as this tick's proposal.

## What the agent's prose is now

Narrative. It is logged, it reaches the Overseer for confabulation and
rationale checks, it is included in `defects.md` as context, and it is read by
the human in the morning. **Nothing the runner acts on is parsed from it.**

## Two layers of evidence, and what each proves

This distinction is the reason the protocol exists, so it is stated plainly
rather than left to be inferred from a passing suite.

| Layer | Command | Proves | Cannot prove |
|---|---|---|---|
| **Synthetic** | `bats tests/` | the runner's logic, given an agent that behaves a certain way | that a real agent behaves that way |
| **Provider contract** | `tools/provider_contract_preflight.sh` | real Claude Code, through the production invocation path, delivers a proposal the runner accepts and acts on — for all three roles, including one that makes several tool calls first | any judgement quality |

The synthetic suite was green through all three production defects. Its stubs
were written by the same hand as the assumption under test, which is precisely
what a stub cannot check. Run the provider preflight before an experiment,
after touching dispatch or the prompts, and after any Claude Code upgrade. It
costs real tokens; that is the price of the claim.

## Also in this contract

**The daily token budget is an ADMISSION THRESHOLD, not a hard ceiling.** The
check runs before each dispatch against tokens already spent, so the last
admitted invocation overshoots by whatever it costs. Measured 2026-09-07: two
arms with a 500,000 budget halted at 519,475 and 558,337. Size it for the
overshoot you can afford and never quote it as a spend cap.

**The budget halt now records `daily_token_budget_exceeded`.** It previously
recorded `provider_model_incoherent` — a copy-paste that sent an operator
reading machine state after a configuration fault that had not occurred. The
HANDOFF prose was always correct; only the machine-readable reason lied.

## Explicitly NOT in this contract

Topology semantics; candidate identity; workspace isolation; worktree
orchestration; Experiment 02 feature code. None of them are touched here.
