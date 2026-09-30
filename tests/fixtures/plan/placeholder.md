# WORKPLAN - smoke

## Notes for the executor
- Every claim about existing code is a hypothesis; re-check before each task.

## Stage 1
- [ ] Task 1: REPLACE WITH a real task: build `tools/smoke.sh` that greps README.md. Done when: `bash tools/smoke.sh` exits 0.
  Check: test -x tools/smoke.sh
- [ ] Task 2: STAGE GATE - human runs `tools/smoke.sh` and confirms README.md is found. Human review required.
