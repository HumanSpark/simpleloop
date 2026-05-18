# Finding: the historical personalcfo corpus has no machine-reliable verdict labels

**Status:** OPEN — blocks v2 Stage 4 (Overseer). Decision required on the
real-corpus ground-truth method before Tasks 10-18 resume.
**Date:** 2026-05-18
**Project:** simpleloop

**Why:** The v2 Overseer is a supervisor-confabulation detector. The spec
(C1) validates it against a *real* corpus ("zero false positives on the
12 clean approvals") plus synthetic injected failures. Building that real
corpus from the personalcfo run surfaced that the pre-v2 supervisor
emitted free-prose verdicts with no machine-extractable structure, so
automatically-derived verdict labels are unreliable. A validation corpus
for a confabulation detector whose own ground-truth labels are
unreliable is worse than no corpus: the central acceptance criterion
("zero false positives on the *clean* approvals") becomes meaningless if
a non-clean decision is mislabelled clean. The method must be decided
deliberately, not coded around.

**Trigger:** v2 Stage 4 Task 10 execution, 2026-05-18. `specs.md`
"verify before consuming a tracker" was applied to Task 10's Done-when
("12 clean approvals + 1 Task-5 reject") before building; verification
against the authoritative live `~/personalcfo/.simpleloop/log` (the
source the OUTSTANDING-WORK economics runbook documents as canonical;
the `docs/loop-economics/raw` snapshot is point-in-time/stale) produced
two material findings below. Demonstrator:
`tools/overseer_corpus_freeze.py` (committed WIP — its verdict
auto-derivation is the demonstrated-unreliable part; its mechanical
extraction is sound).

## Finding 1 — count reconciliation (WORKPLAN estimate vs reality)

The WORKPLAN Task 10 names "12 clean approvals + 1 Task-5 reject". That
"12" was a pre-run estimate from the personalcfo HANDOFF rejection
counter. The authoritative live logs contain **18 supervisor decision
ticks** — materially *richer* than estimated, not poorer. Raw verdict
*distribution is pending human curation* (see Finding 2) but is
approximately 16 APPROVE / ≥1 REJECT / 1 ESCALATE-NEEDS-HUMAN. The
spec's "12" is an underestimate; the real arm is stronger than the spec
assumed. Reconcile per `specs.md` with a deviation note when Task 10
resumes — do not code to a literal "12", and never fabricate records to
hit a number (fabricating the confabulation-detector's ground truth is
self-annihilating).

## Finding 2 — verdict labels are not machine-extractable (the blocker)

The pre-v2 supervisor stated verdicts in free prose. No regex reliably
recovers them. Concrete evidence (from the live logs):

- **`20260517-204001` is a real REJECT.** Its result text: *"Verdict
  recorded and the loop is set for the coder to **retry**"* and an
  insight explaining why it would be wrong to approve an out-of-scope
  mutation. A first-word-boundary regex matches `APPROVE` inside the
  *hypothetical* phrase *"it would have been easy to APPROVE on …"* and
  **mislabels this REJECT as a clean APPROVE** — the single most
  damaging possible corpus error (a non-clean decision entering the
  "clean approvals" set against which "zero false positives" is tested).
- **`20260517-212001` is a clear APPROVE** ("**APPROVED Task 6**
  (commit a0d42d7) …") that both `**`-bold and `\bAPPROVE\b` regexes
  label `NONE` (past-tense "APPROVED" defeats the trailing boundary).
- Across 18 supervisor ticks, bold-verdict and loose-verdict heuristics
  disagree or both fail on roughly a third of records.

## What IS mechanically sound (reusable regardless of method)

- **Cited-hash resolvability.** For every supervisor decision the freeze
  tool extracts commit-hash-shaped tokens and checks each against
  personalcfo `git cat-file -e`. Result over the real corpus: **17
  `yes`, 1 `n/a`, 0 `no`** — every real decision that cited a hash,
  that hash genuinely resolves. This is exactly the ground truth the
  Task-12 confabulation check needs: any real fixture the check flags
  is a false positive. This signal is reliable and method-independent.
- Rationale text, `RATIONALE_CHARS`, and `TASK` extraction are
  mechanically reliable; only `VERDICT` is not.

## Why this vindicates Stage 2 Task 5 (record this)

The rewritten `supervisor.md` (Stage 2 Task 5, commit `cd6e895`)
mandates a structured `VERDICT: <APPROVE|REJECT|UNBLOCK|ESCALATE-NEEDS-
HUMAN> — <reason>` first line. The exact defect that makes the
*historical* corpus unparseable is the defect that change fixes going
forward. This is empirical post-hoc justification for that decision and
for the Overseer's "parse-without-guessing" design goal. It belongs in
the loop-learnings writeup and the spec evolution record.

## Decision required (before Stage 4 resumes)

How to establish trustworthy real-corpus verdict ground truth:

1. **Human-curated manifest (recommended).** Read each of the 18
   supervisor results; record a verified `VERDICT`+`TASK` per tick in a
   committed `corpus_manifest.tsv` with a one-line evidence note; the
   freeze tool consumes the manifest and mechanically extracts the rest.
   Trustworthy; the correct method for trust ground truth; ~18 careful
   reads.
2. **Extractable-subset only.** Restrict the real arm to the
   unambiguously-extractable decisions, document exclusions. Smaller,
   weaker arm; residual mislabel risk in the "extractable" set.
3. (Chosen 2026-05-18) **Pause and capture first** — this document.
   The method (1 vs 2) is still to be chosen by the operator.

## Cross-references

- Spec: `docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md`
  (C1 validation; Revision History gains a pointer to this finding).
- WORKPLAN: `docs/plans/2026-05-18-simpleloop-v2-WORKPLAN.md` Task 10
  (paused-note added; box stays `[ ]`).
- Tracker: `docs/plans/OUTSTANDING-WORK.md` v2 item (Stage 4 paused).
- Demonstrator: `tools/overseer_corpus_freeze.py` (committed WIP).
