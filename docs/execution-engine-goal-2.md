This is a strong checkpoint. The candidate identity model is now much cleaner than the original reviewed-SHA idea:

```text
BASE_SHA                 where the run started
SPEC_ID                  what success means             ← next
CANDIDATE_ID             exact implementation content
CANDIDATE_GENERATION     whether a writer has acted
CANDIDATE_POLICY_ID      what "candidate" includes
EVIDENCE_ID              what was actually measured     ← later
```

The especially good decisions are the Git tree OID, the generation counter independent of observed bytes, and the explicit policy identity. The empty-repo guard and the `coding-agent`/`coder` defect are exactly the sort of failures worth finding now.

### I would accept the object-database side effect

`git write-tree` creating unreferenced objects is fine. I would describe candidate identification as:

> **repository-state preserving, but Git-object producing**

rather than "read-only".

It doesn't alter HEAD, refs, index or working tree; the loose objects are content-addressed and garbage-collectable. I wouldn't invent bespoke hashing merely to avoid that.

### The next task should be `SPEC_ID`

This is now the sharpest known hole because you have a test deliberately proving it exists:

```text
review issued against WORKPLAN A
        ↓
human changes acceptance criteria to WORKPLAN B
        ↓
candidate unchanged
        ↓
old verdict currently remains valid
```

That's not theoretical.

And the original SimpleLoop architecture was actually cleaner here: `WORKPLAN.md` was explicitly human-owned and immutable to agents.  The checkbox mutation has blurred specification and progress state.

I'd restore that separation.

The target validity contract becomes:

```text
VALID REVIEW iff

current SPEC_ID
    == REVIEWED_SPEC_ID

AND current CANDIDATE_ID
    == REVIEWED_CANDIDATE_ID

AND current CANDIDATE_GENERATION
    == REVIEWED_GENERATION

AND current CANDIDATE_POLICY_ID
    == REVIEWED_POLICY_ID

AND verdict == APPROVE
```

Each field answers a different question:

| Dimension           | Question                                |
| ------------------- | --------------------------------------- |
| `SPEC_ID`           | Was **this requirement** reviewed?      |
| `CANDIDATE_ID`      | Was **this implementation** reviewed?   |
| generation          | Has a writer acted since?               |
| policy ID           | Did “candidate” mean the same thing?    |
| later `EVIDENCE_ID` | Was **this measured reality** reviewed? |

That is becoming a proper review attestation.

## How I'd implement SPEC_ID

Use a Git blob OID for the exact WORKPLAN bytes.

Something equivalent conceptually to:

```bash
git hash-object WORKPLAN.md
```

No need for the WORKPLAN to be committed just to identify it.

Then stop agents mutating WORKPLAN as progress bookkeeping.

Move:

```text
[x] Task 4
```

out of the specification authority and into runner-owned progress state/HANDOFF.

The WORKPLAN may still *contain* checkboxes for human readability, but SimpleLoop shouldn't flip them. Completion becomes something like:

```text
task_4:
    state: complete
    verified_against_spec: <SPEC_ID>
```

The important bit is architectural:

```text
WORKPLAN
   ↓
SPECIFICATION AUTHORITY
agents read only

state.json / HANDOFF
   ↓
EXECUTION PROGRESS
runner/agents update
```

Then a genuine human edit to WORKPLAN automatically produces a different `SPEC_ID` and invalidates the old review without hacks or checkbox normalisation.

### Capture it on both sides of verification

I would also make the verifier bind the IDs explicitly.

Before verifier dispatch:

```text
SPEC_ID = S
CANDIDATE_ID = C
GENERATION = G
POLICY_ID = P
```

After verifier returns APPROVE, only record the attestation if those still match.

That protects against a verifier unexpectedly altering something it was supposed merely to review.

---

## Don't solve `EVIDENCE_ID` yet

The runtime freshness ambiguity is genuine, but it is the next abstraction layer.

A review today may say:

> pytest 295 passed

and tomorrow identical source could encounter a different dependency/runtime state.

Eventually you'll want something like:

```text
EVIDENCE_ID
    ↓
manifest of:
- commands
- exit codes
- timestamps
- candidate ID
- environment/runtime identity where relevant
- raw output hashes
- evidence layer
```

and review validity may have freshness rules by evidence layer.

But don't add that while doing SPEC_ID.

You are doing something important here: **allowing each independently discovered assurance dimension to earn its own field rather than creating one giant “verified=true” flag.**

---

## `.gitignore` is worth recording, not fixing yet

The current behaviour is defensible:

> tracked content + non-ignored untracked content.

And changing a tracked `.gitignore` itself changes the tree, so a new ignore-rule edit is visible to review.

The residual problem is a repository whose **existing** ignore rules already hide something semantically important.

There is no generic solution without introducing a richer definition of "semantic files".

I would leave this as an explicit assumption:

```text
Repository .gitignore is part of the candidate-scope trust boundary.
```

Later, worktree isolation and a repo-owned candidate policy may let you make that stronger.

Don't turn SimpleLoop into a `.gitignore` correctness analyser now.

---

## Then I would change the order slightly

My v3 path from here would be:

```text
DONE
1. Reviewed-candidate invariant
2. Git-native candidate identity
3. Candidate generation + policy identity

NEXT
4. SPEC_ID + immutable specification/progress split

THEN
5. Fresh verifier / review packet
6. Runner-authoritative state + explicit human override
7. Topology A/B as policy bundles
8. Worktree isolation
9. Evidence bundle / EVIDENCE_ID
10. Fleet dispatcher
```

I moved **fresh verifier semantics ahead of the larger state-authority refactor** because that's where Experiment 01B gave us direct evidence of value.

Once SPEC_ID exists, you have exactly the clean packet a fresh verifier needs:

```text
original immutable spec
base commit
candidate tree
candidate diff
candidate policy
raw gates
```

No builder notebook required.

## Instruction I'd give SimpleLoop now

/goal Add explicit specification identity to SimpleLoop and restore the separation between immutable human intent and mutable execution progress.

The current candidate-identity implementation deliberately excludes WORKPLAN.md from CANDIDATE_ID, and a regression test now proves the known gap: changing WORKPLAN acceptance criteria does not invalidate an existing review.

Close that gap without changing topology, worktree behaviour, runtime-evidence semantics or fleet orchestration.

Treat WORKPLAN.md as the specification authority, not execution state.

Introduce:

* `SPEC_ID`: Git blob OID of the exact WORKPLAN content against which work is being performed;
* `REVIEWED_SPEC_ID`: specification identity associated with an APPROVE verdict.

A review requiring verification is valid only when specification identity, candidate identity, candidate generation and candidate-policy identity all still match the values recorded with the review.

Restore the original SimpleLoop doctrine that agents do not mutate WORKPLAN.md. If current supervisor behaviour flips WORKPLAN checkboxes or otherwise records progress there, move that execution-progress mutation to the existing runner/HANDOFF state rather than normalising WORKPLAN before hashing it.

Do not silently rewrite existing human plans merely to make them immutable. Preserve compatibility where possible, but make agent attempts to change the specification fail loudly.

Capture specification and candidate identities before reviewer/supervisor dispatch. An APPROVE verdict may only be recorded if the relevant identities remain unchanged after the review invocation.

Add negative controls proving at minimum:

* unchanged spec + unchanged candidate + unchanged generation + unchanged policy permits the reviewed completion path;
* changing only WORKPLAN changes SPEC_ID and invalidates the old verdict;
* changing acceptance criteria then restoring byte-identical WORKPLAN does not silently reactivate an old verdict if an explicit specification-generation/freshness mechanism is required; investigate this question rather than assuming blob equality alone is sufficient;
* supervisor/reviewer mutation of WORKPLAN cannot result in a valid APPROVE;
* ordinary progress bookkeeping no longer changes SPEC_ID;
* moving progress bookkeeping out of WORKPLAN does not prevent tasks reaching COMPLETE;
* failure to identify the specification fails closed rather than reading as reviewed;
* the existing known-gap test is replaced by tests proving the gap is closed.

Do not add EVIDENCE_ID yet. Record runtime/time freshness as a separate later requirement.

Report:

1. the resulting specification authority contract;
2. where task progress now lives;
3. the exact review-validity tuple;
4. any backward-compatibility issue with existing WORKPLANs;
5. tests and negative controls;
6. any new authority ambiguity exposed by removing agent writes to WORKPLAN.

One subtle question will probably surface immediately: **A → B → A for the specification**, just as it did for candidate content.

My prior would again be freshness-governed: once the specification changes during a run, an older review should not spontaneously revive merely because the text is later restored. That probably means a `SPEC_GENERATION` eventually joins the tuple.

If the agent's spike demonstrates that cleanly, I would take that result seriously rather than trying to keep the field count aesthetically small.

What is happening here is quite valuable: SimpleLoop is moving from **“an LLM supervisor approved it”** toward **a cryptographically inspectable statement of exactly what specification, implementation and policy the approval applied to**. That's a material upgrade in the kind of autonomous engineering you can safely run overnight.
