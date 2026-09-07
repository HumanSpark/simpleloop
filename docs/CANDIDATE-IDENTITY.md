# Candidate identity contract

**Contract version: 2** (v1 was the bespoke sha256 digest, 2026-09-07, superseded same day)

> **What this governs.** What "the thing being reviewed" *is*, how it is named,
> and when a verdict about it stops being valid. This is part of the assurance
> contract, not an implementation detail: if the identity is wrong, an approval
> can survive the change it was supposed to catch.

---

## The three names

`REVIEWED_SHA` is gone. It was wrong: the object it named was never a commit,
and a name that says `SHA` invites a reader to `git show` it.

| Field | What it is | Git object? |
|---|---|---|
| `BASE_SHA` | The starting commit — `git rev-parse HEAD` | **Yes**, a commit |
| `CANDIDATE_ID` | The exact candidate content, as a Git **tree OID** | **Yes**, a tree |
| `REVIEWED_CANDIDATE_ID` | The `CANDIDATE_ID` the current verdict was issued for | **Yes**, a tree |

All three are inspectable with ordinary Git tooling:

```bash
git cat-file -t <CANDIDATE_ID>      # -> tree
git ls-tree -r <CANDIDATE_ID>       # -> exactly what was reviewed
git diff <BASE_SHA> <CANDIDATE_ID>  # -> the candidate's diff from base
```

## How `CANDIDATE_ID` is produced

The loop reviews a working tree that is mostly uncommitted, so the identity has
to cover uncommitted content. It does that **without committing anything** and
**without touching the project's real Git state**:

```
HEAD
 ↓ git read-tree              (into a TEMPORARY index, never .git/index)
temporary index
 ↓ git add -A                 (honours .gitignore BY CONSTRUCTION)
 ↓ git rm --cached <policy>   (the versioned exclusion policy, if any)
 ↓ git write-tree
CANDIDATE_ID (a tree OID)
```

`GIT_INDEX_FILE` points the whole sequence at a temp file that is deleted
afterwards. Measured properties are in **Git behaviour, measured** below.

## Scope: what is in the candidate

**The default is deliberately simple, and is the whole contract for most projects:**

```
candidate = all Git-tracked content
          + all non-ignored untracked content
```

That is it. There is no hard-coded exclusion list in the orchestrator.

**Infrastructure noise is excluded BY CONSTRUCTION**, not by a growing list of
"probably non-semantic" paths:

1. **`.gitignore` does the work.** `git add -A` already honours it, so anything
   a project ignores is already outside the candidate. SimpleLoop's own runtime
   state (`.simpleloop/`) is added to the project's `.gitignore` at setup time
   for exactly this reason.
2. **Anything further needs a versioned, reasoned exception** — see below.

### `.simpleloop-candidate-policy` — the exception mechanism

Exclusions beyond `.gitignore` live in a **file in the repository**, not in an
environment variable and not in shell. It is versioned, reviewable, and diffable,
so a change to what is being reviewed shows up in a code review like any other
change.

```
# <path>    <reason — REQUIRED>
HANDOFF.md    the loop's own bookmark, rewritten by the orchestrator every tick
context.md    shared agent notebook, appended every tick
WORKPLAN.md   the specification the candidate is reviewed AGAINST, not part of it
```

**Every entry MUST carry a reason.** A path with no reason is refused loudly and
the tick fails closed — an unexplained exclusion is exactly the drift this file
exists to stop. The policy is applied by removing paths from the *temporary*
index before `write-tree`, so it never touches the real index.

Keep it short. If this file is growing, the runtime artefacts probably belong
outside the worktree instead — which is what worktree isolation will eventually
fix, by moving run state outside the project so the worktree *is* the candidate.

> **This file acquired a second job in contract v6**
> (`docs/WORKSPACE-ISOLATION.md`). The verifier's isolated workspace is
> materialised from `CANDIDATE_ID` and holds nothing else, so **these entries
> are also what keeps the builder's narrative out of the reviewer's
> filesystem.** One rule decides both what is reviewed and what is visible,
> which is deliberate — a second exclusion list could drift from this one.
> The corollary: a path you legitimately make part of the candidate IS seen by
> the verifier, as it must be, since the verdict is about it.

### Why `WORKPLAN.md` is excluded, and what that costs

**Decision, 2026-09-07.** The candidate is the *implementation under review*.
`WORKPLAN.md` is the *goal it is reviewed against* — human-authored, immutable to
agents, and the supervisor's one sanctioned edit is a checkbox flip on APPROVE.

Including it would mean the supervisor's own approval tick moves the candidate
and invalidates the verdict it just issued, in the same tick, forever. That is
the same deadlock the contract-immutability guard is mode-aware to avoid.

**The cost this carried, now CLOSED.** Under v2 a human editing acceptance
criteria mid-flight did not invalidate a standing verdict. Contract v3
(`docs/SPEC-AUTHORITY.md`) closed it by giving the specification its OWN identity
(`SPEC_ID`) rather than folding WORKPLAN back into the candidate — so WORKPLAN
remains excluded here, and there is no double counting.

### ✅ DONE 2026-09-07 (contract v3): `SPEC_ID` and restored WORKPLAN immutability

The underlying problem is that SimpleLoop has drifted from its own architecture.
**WORKPLAN was specified as human-owned and immutable**, yet the supervisor now
flips its checkboxes — which is why it cannot cleanly be part of the candidate.

The target shape, explicitly NOT built in this change and NOT to be solved with a
hashing hack:

```
WORKPLAN.md  -> immutable specification      -> SPEC_ID
implementation tree                          -> CANDIDATE_ID
progress / completion bookkeeping            -> runner state / HANDOFF
```

Review validity then binds to `SPEC_ID + CANDIDATE_ID + CANDIDATE_GENERATION`,
giving all three properties at once with no normalisation anywhere:

- implementation change → invalidates;
- human acceptance-criteria change → invalidates;
- progress bookkeeping → does **not** invalidate.

This shipped in contract v3. Progress moved to runner-owned
`.simpleloop/progress`, the supervisor reports closure with `COMPLETED_TASK:`
instead of ticking a box, and WORKPLAN.md is now byte-immutable to BOTH modes.
Full contract, including the one-time adoption of historical checkbox state:
`docs/SPEC-AUTHORITY.md`.

## Validity: when a verdict still holds

A verdict is valid **only** when all three hold:

```
REVIEWED_SPEC_ID      == SPEC_ID              (same requirement)      [v3]
AND
REVIEWED_SPEC_GENERATION == SPEC_GENERATION   (spec not moved since)  [v3]
AND
REVIEWED_CANDIDATE_ID == CANDIDATE_ID         (same content)
AND
REVIEWED_GENERATION   == CANDIDATE_GENERATION (no writer turn since)
AND
REVIEWED_POLICY_ID    == CANDIDATE_POLICY_ID  (same definition of "candidate")
```

> **Content identity tells us WHAT was reviewed. Generation tells us WHETHER
> anything has happened since. Policy identity tells us what "candidate" even
> MEANT at the time.** All three must match.

### Why identity alone is not enough — the A→B→A hole

**Decision, 2026-09-07: freshness governs, not content-addressing.**

Git tree OIDs are content-addressed, so a candidate that changes to B and back to
byte-identical A gets *exactly* the original OID back. This is measured, not
assumed (step 4 below). Pure content reasoning therefore says the old PASS is
valid again.

**It is not, and it is refused.** The reviewer approved the code **plus the
runtime evidence it cited** — a gate result, a test count, an exit code. The
Overseer's consistency check actively *requires* an APPROVE to cite that
quantitative evidence. Identical bytes do not mean identical external state:
dependencies, fixtures, services and the gate outcome may all have moved in
between. A verdict is about code *and* the evidence layer, so identity alone
cannot revalidate it.

**`CANDIDATE_GENERATION` is a monotonic counter, and it is NOT derived from
observing the OID.** It increments on **every writer (coder) dispatch**, before
the agent runs, whether or not the bytes end up different.

This is the load-bearing part of the design. A generation inferred by *noticing*
a different OID is sampled once per tick, so an A→B→A that happens **inside a
single coder turn** is invisible to it — the loop would see A before and A after
and conclude nothing changed, when in fact a writer ran and the evidence
underneath may have moved. Bumping on the turn itself closes that hole by
construction: **a writer ran, therefore the verdict is stale**, independent of
bytes.

The supervisor does not bump the generation — it is the reviewer, and bumping
would invalidate its own verdict.

The generation also advances when the runner observes a candidate change it did
not expect — a candidate that moved outside a writer turn is unexplained work,
and unexplained work invalidates a verdict exactly like explained work does.

Content-addressed verdict reuse is therefore **available in principle but OFF**.
Turning it on would require verdicts to declare their own scope (code-only vs
code+runtime-evidence), which is fresh-review / review-packet work.

### What this does NOT solve

Generation closes **intervening-work freshness**. It does not close **time-based
or runtime-evidence freshness**: a dependency, fixture or live service can change
while the candidate is untouched and no generation bump occurs. That is
`EVIDENCE_ID` territory and is deliberately out of scope here.

## `CANDIDATE_POLICY_ID` — the policy cannot exempt itself

`.simpleloop-candidate-policy` defines what counts as the candidate, so a change
to it is a change to the assurance claim. Without this, the following is a false
green:

```
same source bytes + changed exclusion policy = apparently the same assurance
```

Two mechanisms, deliberately belt-and-braces:

1. **It cannot exclude itself, and it cannot hide.** An entry naming the policy
   file is refused, and the tick fails closed if the policy file is `.gitignore`d.
   Because it is therefore an ordinary tracked file, editing it moves
   `CANDIDATE_ID` through the Git tree on its own.
2. **It is also recorded explicitly** as `CANDIDATE_POLICY_ID` — the blob OID of
   the policy file (`git hash-object`), or the literal `none` when no policy file
   exists. This makes the claim legible in state and evidence rather than only
   implicit in the tree, and it is compared as part of validity above.

## Fail closed

An identity that cannot be determined is **never** treated as verified. Unknown
is not passed. All of these refuse:

| Condition | Why it must fail |
|---|---|
| Not a Git repository | Nothing to identify content against |
| `HEAD` does not resolve (no commits) | `read-tree HEAD` fails; the temp index would not reflect base |
| `git write-tree` fails | No identity produced |
| Result is the **empty-tree OID** `4b825dc642cb6eb9a060e54bf8d69288fbee4904` | Measured hazard: an empty repo returns this *successfully* (step 11). A "valid-looking" OID for no content is precisely a silent wrong answer |

## Git behaviour, measured

Spike run 2026-09-07 against a scratch repository. Every claim above rests on
these, not on reasoning about what Git ought to do.

| # | Property | Result |
|---|---|---|
| 1 | Real index, HEAD, refs, `status` and working tree all unchanged by identification | **PASS** |
| 2 | Determinism — same content, same OID | **PASS** |
| 3 | Tracked modification moves the OID | **PASS** |
| 4 | Restoring identical content restores the *original* OID | **PASS** (this is what forces the freshness decision) |
| 5 | Staged vs unstaged representation of identical content | **PASS** — same OID |
| 6 | `.gitignore`d paths excluded by construction | **PASS** |
| 7 | Untracked non-ignored source counted | **PASS** |
| 8 | Un-ignored `.simpleloop/` moves the OID | confirmed — hence it is gitignored at setup |
| 9 | Ignored `.simpleloop/` does not move the OID | **PASS** |
| 10 | Object-database side effect | `write-tree` writes **loose objects**, unreferenced and therefore `gc`-able. This is the one real cost: identification is not perfectly read-only at the object layer, though it is read-only at the *state* layer (index/HEAD/refs/worktree) |
| 11 | Empty repo | `read-tree HEAD` fails **rc=128** but `write-tree` then *succeeds* with the empty-tree OID — the fail-closed hazard the table above guards |

## Explicitly NOT in this contract

Topology routing, worktree isolation, fleet dispatch, state-machine
restructuring, and the authoritative-state / explicit-human-override work.
`SIMPLELOOP_REQUIRE_REVIEW` remains as **scaffolding, deprecated in design** —
it should become a property of a topology's policy bundle, not a standalone
configuration surface that can disagree with the workflow actually running.
