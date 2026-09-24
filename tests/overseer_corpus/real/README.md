# Overseer calibration corpus - synthetic stand-ins

These 18 fixtures replace a private corpus of real supervisor ticks captured on
2026-05-17. Each keeps the original's filename and header fields (TICK, VERDICT, TASK,
CITED, CITED_HASHES_RESOLVABLE, RATIONALE_CHARS); only the rationale text is replaced,
at the same length. `bin/simpleloop-overseer-checks.sh` reads those fields, so the
calibration the tests assert - zero false positives, and a rationale floor of 605 =
the corpus minimum - is unchanged. The labels in `../corpus_manifest.tsv` were verified
against the originals.

SYNTHETIC-STAND-IN: `tools/overseer_corpus_freeze.py` refuses to overwrite this directory
while this file is here, so the private originals cannot be frozen back into it.
