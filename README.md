# SimpleLoop

**Delegate the work. Retain the authority.**

Human-directed autonomous software development with AI coding agents, deterministic checks and independent verification.

SimpleLoop lets a coding agent work through a human-approved development plan, resolve routine blockers and submit its work for review. A deterministic runner controls the loop, records evidence and decides whether work is authorised to advance.

I built it to explore a question that becomes more important as coding agents get more capable: **how much of software development can we delegate to AI without giving up responsibility for deciding what is correct?**

The coordination is deliberately simple: files, Git, structured proposals and sequential agent execution. There is no message broker, orchestration server or database to maintain.

[Try SimpleLoop](docs/QUICKSTART.md) · [Understand the architecture](docs/ARCHITECTURE-OVERVIEW.md) · [Read the lessons](docs/LESSONS.md)

## Why this exists

Getting an AI agent to write code is one thing. Knowing that the code satisfies the original requirements, that the checks actually ran and that an approval still applies to the current implementation is another.

A model that implements a change can also review it. But the explanation that helped it build the change can influence the judgement of a reviewer that inherits the same explanation.

SimpleLoop separates the jobs. The human owns the specification, the builder implements it, the supervisor helps resolve blockers, and a fresh verifier assesses the work against evidence. Ordinary software controls the consequential state transitions.

## How it works

```mermaid
flowchart TD
    H["Human-owned workplan"] --> R["Deterministic runner"]
    R --> B["Builder: implement and test"]
    B -->|Blocker proposal| S["Supervisor: resolve or escalate"]
    S -->|Bounded decision| R
    B -->|Review request| G["Runner executes gate and prepares evidence"]
    G --> V["Fresh verifier: specification, candidate, raw evidence"]
    V -->|Material defects| R
    V -->|Approval proposal| R
    R -->|Authorised closure| N["Next task or complete"]
    N -->|More work| R
    R -->|Human decision needed| H
    S -.-> O["Overseer: audit supervisory decisions"]
```

The diagram shows the fresh-verification path. Roles take turns within a project; they are not parallel, continuously running agents. The runner also supports a comparison path where the continuity supervisor handles acceptance.

| Responsibility | How SimpleLoop approaches it |
| --- | --- |
| Specification | A human-authored `WORKPLAN.md` is immutable to agents during a dispatch. |
| Implementation | The builder makes scoped changes, runs project checks and proposes a review or a blocker. |
| Continuity | The supervisor considers the shared context, resolves in-scope blockers and escalates decisions outside its authority. |
| Acceptance | A fresh verifier receives a runner-built review packet and a separate workspace, without the builder's narrative in that workspace. |
| Authority | The runner validates structured proposals, checks identities and gate results, and owns execution state and task closure. |
| Oversight | The Overseer audits supervisory behaviour; the operator can inspect or intervene through an audited control command. |

## What makes the design interesting

**Evidence before opinion.** The runner executes configured deterministic checks independently of the model's account. A missing required check is not a pass. A deliberately gate-free project is explicitly distinguished from one whose check could not run.

**An approval has a specific subject.** Git-tree identity, specification identity, policy and generation counters bind acceptance to what was actually reviewed. Repairing the code or changing the requirements can invalidate an earlier verdict.

**Independence is about information.** A reviewer that shares the builder's reasoning is doing a different job from one that starts fresh with the specification, exact candidate changes and raw gate output. SimpleLoop separates continuity from acceptance and creates a new review workspace for each fresh review.

**AI proposes; software decides.** Agent responses are structured, dispatch-specific proposals, not commands to advance state. The runner checks them against the execution contract. An agent saying that a task is complete does not, by itself, close the task.

**Autonomy has boundaries.** Repair attempts, repeated failure and lack of progress have stopping conditions. Human stage gates remain human decisions. Execution is recorded so that you can reconstruct what happened and why.

[Read the current architecture and contracts](docs/ARCHITECTURE-OVERVIEW.md).

## Where it came from

I started building SimpleLoop in May 2026 through a conversation with Claude Code on the drive home.

It wasn't a particularly smooth conversation. At one point I was shouting, "No, no, no. Stop, stop, stop. Listen to me!"

The initial design was relatively straightforward. I had already tried manually passing messages between a coding agent and a supervisor. I wanted to turn that pattern into something repeatable without building an elaborate coordination system.

What interested me was how much of the work was design rather than typing code. I was working through the division of responsibilities, challenging assumptions and trying to explain precisely what I wanted the system to do.

The subsequent development became an investigation into harder questions. Who can change the plan? What is evidence of completion? Can a reviewer inherit the builder's blind spots? What happens when the thing we approved changes? How do we distinguish a successful check from a check that never ran?

SimpleLoop evolved through real use, failures, experiments and successive architectural revisions. I've kept much of that record because the lessons apply beyond coding agents.

## What I learned building it

One particularly useful failure: the repository records a production defect in September 2026 where **389 synthetic tests were passing**, yet the real Claude Code response format prevented fresh verification from being dispatched as intended. The tests had reproduced an assumption about the interface rather than the actual interface.

The fix was not just to add more tests. It was to test the real provider path and change how agents deliver consequential proposals.

There are other examples in the documentation, including stale approvals, unavailable checks, permission failures and the limits of reviewer isolation.

| Read | What you will find |
| --- | --- |
| [Lessons from building SimpleLoop](docs/LESSONS.md) | Five practical engineering lessons and the evolution of the architecture. |
| [37 design principles](docs/DESIGN-PRINCIPLES.md) | The original numbered principles, with notes on later contracts. |
| [Detailed development learnings](docs/2026-05-10-autonomous-loops-learnings.md) | The historical incident record, anti-patterns and worked examples. |
| [Experiment 02 harness](docs/EXPERIMENT-02-HARNESS.md) | A documented A/B comparison design for continuity-based and fresh verification. It describes the harness, not a claim that one arm has won. |

## Try it

Start with a disposable Git repository and an authenticated Claude Code installation on Linux. SimpleLoop's installer requires Bash, Git, jq and cron; the runner uses standard Linux command-line tools, including flock.

**The installer creates a cron entry and modifies project-level Claude Code permissions.** Read the [quickstart](docs/QUICKSTART.md) before installing it into any project. The example starts halted and walks through manual ticks before you choose to schedule work.

- [Quickstart and operator controls](docs/QUICKSTART.md)
- [Configuration and speed profiles](docs/CONFIGURATION.md)
- [Example workplan and acceptance criteria](templates/WORKPLAN.md)

## What it does not guarantee

SimpleLoop does not prove that AI-generated code is correct, secure or fit for production. The quality of the specification and the checks still matters, and an AI verifier can make mistakes.

A fresh review workspace provides content separation and mutation detection, not a hardened security sandbox. Agents and the runner may share the same OS identity; a determined agent with sufficient shell authority could reach files outside its workspace or invoke operator tooling. Use appropriate external isolation, restricted credentials and human review for consequential work.

Token-budget checks are pre-dispatch admission thresholds, not hard spending caps. An invocation may overshoot the threshold. Provider configuration and third-party data egress also require operator judgement.

See the [workspace isolation contract](docs/WORKSPACE-ISOLATION.md), [runner authority contract](docs/RUNNER-AUTHORITY.md) and [proposal protocol](docs/PROPOSAL-PROTOCOL.md) for precise limitations.

## Project status

This is working experimental software and a record of engineering research, not a production assurance product. The frozen September harness record reports 412 passing synthetic tests at its recorded revision; that is historical evidence, not a claim about a new test run. The separate provider-contract preflight exercises the real Claude Code invocation path and consumes tokens.

The repository does not currently declare a software licence. Please do not assume permission to redistribute or reuse the code beyond applicable law and GitHub's terms.

## About

Created by Alastair McDermott, [HumanSpark](https://humanspark.ai/).

My wider interest is how we build useful AI-assisted systems while retaining human authority, making failures visible and checking that the intended result really happened.
