# Workspace isolation contract

**Contract version: 6** (2026-09-07). Builds on `docs/FRESH-VERIFICATION.md`
(v5), `docs/RUNNER-AUTHORITY.md` (v4), `docs/SPEC-AUTHORITY.md` (v3) and
`docs/CANDIDATE-IDENTITY.md` (v2).

> **What this governs.** Which filesystem each role gets, and therefore what
> a role can know rather than what it was told not to look at.

---

## Why

v5 shipped with one gap stated plainly in its own text: *"that the verifier
does not go and read `context.md` and `HANDOFF.md` anyway"* was enforced by
prompt alone. It could not be enforced any other way at that layer. A verifier
reading the builder's narrative leaves no trace distinguishable from a
verifier reading source, because both are ordinary file reads by a process
entitled to make them.

Detection was unavailable, so the answer was never going to be a better
detector. It is containment: **there is no `context.md` in front of the
verifier to read.**

## The two workspace classes

| | **Builder workspace** | **Verifier workspace** |
|---|---|---|
| What it is | the project checkout | a fresh directory per invocation |
| Lifetime | permanent | one review |
| Writable | yes | no, where the OS allows (see the three claims) |
| Holds the candidate | as mutable working files | as `candidate/`, materialised from `CANDIDATE_ID` |
| Builder narrative | `context.md`, `HANDOFF.md` | absent |
| Runner state | `.simpleloop/` | absent |
| Specification | `WORKPLAN.md` | `review/SPEC.md` (a copy) |
| Used by | coding-agent, supervisor, overseer | verifier only |

The **continuity supervisor keeps the builder workspace**. It is supposed to
read the narrative — that shared context is what makes it good at unblocking a
stuck coder. Only acceptance is isolated, because only acceptance is corrupted
by the author's account of the work.

## Layout

```
$SIMPLELOOP_WORKSPACE_ROOT/<project-slug>/v<gen>-<candidate12>.XXXXXX/
    candidate/      git checkout-index of CANDIDATE_ID, verbatim
    review/         packet.md, candidate.diff, gate.out, SPEC.md
    .claude/        copied settings.json (D14 permission grants travel too)
    WORKSPACE.md    the identity tuple this workspace is bound to
```

Default root is `~/.simpleloop/workspaces`, **outside the project**. Two
reasons, both load-bearing:

1. A workspace under `PROJECT_DIR` would be untracked, non-ignored content
   and would therefore enter the **next** `CANDIDATE_ID` — the reviewer's own
   scratch space becoming part of the thing reviewed.
2. Verifier material must not be reachable from the builder's tree by a
   relative path.

`.claude/settings.json` is copied because D14 travels with the cwd. A
workspace without the project's permission grants puts claude back in the mode
where it looks healthy on cron and accomplishes nothing.

## How `CANDIDATE_ID` is materialised

Git-native, from the tree OID the review tuple already names:

```
git read-tree <CANDIDATE_ID>        (into GIT_INDEX_FILE, a temporary index)
git checkout-index -a -f --prefix=$WS/candidate/
```

The project's index, `HEAD`, refs and working files are untouched — the same
temporary-index discipline `CANDIDATE_ID` itself is built with. **This is not
a copy of the builder's checkout at some later moment**, which is precisely
the distinction the tuple exists to make: the workspace is the tree that was
captured, so a builder mutation arriving mid-review cannot reach the verifier.

No `.git` is materialised. The verifier gets files, not a repository, and it
has no history to mine for the author's reasoning.

### Proving correspondence

The workspace is re-measured **the same way the candidate was**: read-tree the
candidate into a temporary index, `add -A` over the directory, `write-tree`.
Starting from an empty index instead would silently drop tracked-but-gitignored
files and manufacture a difference living in the ruler rather than the data.

That measurement runs after every review. If it does not equal
`CANDIDATE_ID`, the verdict is discarded and the loop halts `NEEDS_HUMAN`
with reason `verifier_mutated_candidate`.

## Why the narrative is absent BY CONSTRUCTION

This is the part worth stating precisely, because it is what makes the
guarantee hold rather than merely hold today.

The workspace is nothing but `CANDIDATE_ID`. `context.md`, `HANDOFF.md` and
`WORKPLAN.md` are absent from it because **the candidate policy already
excludes them from `CANDIDATE_ID`** (`.simpleloop-candidate-policy`, seeded by
setup, every entry carrying its reason). `.simpleloop/` is absent because the
project gitignores it, which is what keeps it out of the candidate too.

So one rule decides both *what is reviewed* and *what is visible*, and the two
cannot drift apart. There is no second exclusion list to forget to update. The
corollary is the honest one: **if a project's policy legitimately makes a file
part of the candidate, the verifier sees it** — as it must, since its verdict
is about that file.

## Lifecycle

```
verifier dispatch
   ├─ packet built into .simpleloop/review/   (runner-owned, stays for the
   │                                           morning reviewer)
   ├─ mktemp -d  $WS_ROOT/v<gen>-<cand12>.XXXXXX   ← NEW every invocation
   ├─ materialise candidate/ from CANDIDATE_ID
   ├─ copy packet, diff, gate.out, SPEC.md, settings.json
   ├─ write WORKSPACE.md and $WS_ROOT/CURRENT
   ├─ chmod -R a-w candidate/ review/
   ├─ dispatch claude with cwd = the workspace
   ├─ re-measure candidate/  →  breach ⇒ verdict discarded, NEEDS_HUMAN
   └─ prune to SIMPLELOOP_WORKSPACE_KEEP (default 3), newest kept
```

**Reuse is not a code path.** Every dispatch `mktemp`s a new directory, so a
stale workspace cannot be mistaken for a fresh one — the freshness question is
answered by construction rather than by a staleness check that could itself be
wrong. A failed cleanup therefore wastes disk and nothing else.

**Repair gets a new workspace for free.** A writer dispatch bumps
`CANDIDATE_GENERATION` (v2) and the next review is a new invocation, which
means a new directory built from the new tree. Nothing needed adding for this;
it falls out of the existing freshness rule.

### Failing closed

If the workspace cannot be materialised — no repository, no resolvable tree
OID, an unwritable root — **no verifier runs, and none runs in the builder's
checkout as a fallback.** `STATUS: NEEDS_HUMAN`, reason
`verifier_workspace_unavailable`, recoverable with
`bin/simpleloop-control.sh resume`.

The fallback is the tempting bug and the reason it is refused is worth saying:
an un-isolated review is a weaker claim than the one this loop makes, and it
would have been recorded as the stronger one, with no way to tell the two
apart afterwards.

## Three claims, kept separate

The whole value of this milestone is lost if these are collapsed.

| Claim | Status | Basis |
|---|---|---|
| 1. **Filesystem content isolation** | **achieved** | the workspace is exactly `CANDIDATE_ID` plus the runner's packet; measured after every review, and canary-tested |
| 2. **Mutation detection** | **achieved** | the workspace is re-measured post-dispatch; a mutated copy discards the verdict, APPROVE included |
| 3. **Mutation prevention** | **NOT achieved** | same uid: `chmod u+w` undoes the read-only bits. The hostile test does exactly that, on purpose |

The read-only bits are **friction and honesty, not prevention**. They stop an
absent-minded write. They do not stop a determined one, and the tests
demonstrate that rather than hiding it.

Equally: isolation removes the narrative from the verifier's *workspace*, not
from its *machine*. `cat /home/user/project/context.md` still works. The
prompt forbids it; nothing enforces it. What changed is that reading the
narrative is now a deliberate act against an explicit instruction, requiring
a path the verifier was never given, rather than the incidental result of
`ls` in the directory it happens to be standing in.

## Runner state: direction, not yet migration

`.simpleloop/` still lives inside the builder workspace. Moving it wholesale
would touch the control script, the setup script, every test fixture and every
existing install's on-disk layout — a migration wider than this change, and
one that earns its own contract.

What this change establishes is the **layout that makes it possible**:

- `SIMPLELOOP_WORKSPACE_ROOT` demonstrates runner-owned material living
  outside every agent workspace, addressed by configuration rather than by a
  relative path from the project.
- The verifier workspace already contains no runner state, so the consumer
  side of that migration is done.
- `.simpleloop/review/` is already written by the runner and only *copied*
  into a workspace, so the authoritative copy is never the agent's copy.

Intended direction: `.simpleloop/state`, `progress`, `review_state`,
`candidate_generation` and `gate_result` move under a runner root beside
`workspaces/`, leaving the project checkout holding project content only.
`PROJECT_DIR` then stops being the union of three different owners' data.

## Configuration

| Variable | Default | Meaning |
|---|---|---|
| `SIMPLELOOP_VERIFIER_WORKSPACE` | `1` | `0` reviews in the builder checkout (pre-v6). Any other value exits 2 before dispatch. |
| `SIMPLELOOP_WORKSPACE_ROOT` | `~/.simpleloop/workspaces` | parent of the per-project workspace root |
| `SIMPLELOOP_WORKSPACE_KEEP` | `3` | workspaces retained for the morning reviewer |

## Explicitly NOT in this contract

Fleet dispatch; topology auto-routing; distributed scheduling; separate Unix
identities or containers; a general `EVIDENCE_ID`; the full runner-state
directory migration.
