# Goal 3.3, no network on a meeting that has none, no duplicate meeting records, no uncapped spend

Set on 2026-08-07 for the program in `docs/PLAN-3.3.md`. This file is the goal. `scripts/verify-goal.sh` is the predicate, and its output is the only statement of done this program accepts.

## Exit condition

Every line below passes in `scripts/verify-goal.sh`, and every issue in the tracker is closed with a merged PR.

| id | predicate | checked by | issue |
|---|---|---|---|
| P1 | The Python suite runs real cases and exits 0 with at least 20 tests | `unittest discover` output and exit code | #1 |
| P2 | Both Python modules compile | `python3 -m py_compile` | #1 |
| P3 | The concatenated Swift sources typecheck | `swiftc -typecheck` at the `build.sh:14` order | #1 |
| P4 | CI is green on `main` | `gh run list` conclusion | #1 |
| P5 | `zsh build.sh` produces a bundle whose signature verifies | `codesign --verify --strict` | #1 |
| P6 | The four CLI self-tests exit 0 | `--self-test`, `--notes-self-test`, `--format-self-test`, `--detection-self-test` | #2 |
| P7 | Importing the same meeting twice adds no record | `--import-idempotence-self-test` over a temp fixture | #3 |
| P8 | No live note record duplicates another record's recording and minutes pair | `scripts/audit-notes.py --json` on the operator store, run by the operator | #2 for the tool, #3 for the fix |
| P9 | One meeting cannot exceed twice its chunk count in uploads | fake rate-limit server case in the suite | #4 |
| P10 | Minutes result carries provider, model and upload totals | result file assertion in the suite | #4 |
| P11 | Per-meeting questions score 90 percent or better on the fixture set, with zero invented answers to unanswerable questions | `tests/ask-score.json` | #5 |
| P12 | The ask panel refuses over-cap meetings and labels citations as windows | suite case plus the operator's review of `MR-06` | #6 |
| P13 | The action board reads `MoM.json` and matches a direct count of its actions | suite case over a fixture tree | #7 |
| P14 | With no `endpoints.json` the app defaults transcription to local and no placeholder model id is stored | suite cases over a temp defaults domain | #8 |
| P15 | A Claude Code review of the merged result leaves no finding that survives verification | `docs/REVIEW-3.3.md` | #9 |
| P16 | No key, private key or home path in the tracked tree | grep over `git ls-files` | #1 |
| P17 | Running the bundled pipeline leaves the signed bundle sealed | import `remote_api` from the bundle, then look for `__pycache__` | #10 |

## What this goal does not claim

"ไร้ที่ติ" is not a checkable predicate, so it is not the exit condition. Three things stay with the operator and are reported as `awaiting-operator` rather than done.

- Pointer-driven GUI lanes. Accessibility is refused for this process, measured as `osascript is not allowed assistive access. (-1728)`, so a human must click Generate MoM, the ask tab and the action board once each.
- The migration on the real note store. `scripts/backfill-note-shape.py` runs against a copy in this run. Running it against `~/Library/Application Support/Meet Recorder/Notes` is a write to real meeting data and stays with the operator.
- Rotating the gateway API key that appeared in chat, and the decision about meeting folder names already inside published `tests/verification-*.json`.

## Invariants held for every iteration

- No commit contains a key, token, private key, real transcript, meeting title or home path. `scripts/verify-goal.sh` greps the tracked tree for these.
- Audio under `~/Music/Meet Recordings` is never a test target, because `mom_pipeline.py:280` writes `Minutes/` beside the audio and `App.swift:79` imports it as a note at the next launch. Pipeline lanes use copies under `/tmp`.
- The note store under `~/Library/Application Support/Meet Recorder/Notes` is read-only to this run.
- Nothing is force-pushed, and no published history is rewritten.

## How to resume

Read this file, then `scripts/verify-goal.sh`, then `.audit/meet-recorder-3.3.tsv` for the decision trail. The first failing line is the next unit of work.
