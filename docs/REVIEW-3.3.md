# Independent review of the merged 3.3 result

Part of [the 3.3 goal](GOAL-3.3.md). Reviewed range: from the 3.2.0 public baseline to the merge of
PR #21, which is all of 3.3. Prompt used: read-only review, no commands that mutate anything, asking
for defects with `file:line`, what breaks for a Thai meeting-minutes user, and what was overbuilt.

## How it was reviewed, and by what

Two independent passes were asked for. Only one completed.

| pass | model | outcome |
| --- | --- | --- |
| Claude Code, read-only | the usual second opinion | **did not run** — the account's five-hour window was exhausted (`resets 1pm Asia/Tokyo`). Re-run recorded below once it completes. |
| `pi -p` on a gateway model | `qwen3.8-flash-next` | ran, 21 findings, quoted `file:line` throughout |

That is a weaker second opinion than the plan asked for: the reviewing model is one the product itself
calls, so it is not fully independent of the code's assumptions. It is recorded as what it is rather
than counted as the planned review. The Claude Code pass has to land before this document can be
called complete, and the goal's exit says so.

Every finding below was re-checked against the source before anything was changed. Three of the
reviewer's claims were wrong in their details, and those corrections are recorded too — a review is
not a specification.

## Verdicts

`adopted` means the claim was true and the code changed. `partly` means the defect is real but the
reviewer's diagnosis or fix was not. `rejected` means the claim is not true, with the evidence.
Deferred items were filed as issues, and are listed as deferred rather than as non-findings.

### Adopted and fixed here

- [x] **MF-1** The board counted a meeting's actions once per note record.
  `Board.swift` iterated `store.notes`, which can still hold several records per recording until the
  migration runs. Reproduced before fixing: two records over one `MoM.json` produced `actions: 2`
  for a single action, with the deliverable listed twice under one owner. A user reading "Ann — 2"
  would chase work that does not exist. Fixed by keeping one record per minutes file, newest first.
  The repro was driven by hand through `--action-board` on a fixture store before and after; a
  permanent regression case in `tests/test_action_board.py` is still to be written, and is claimed as
  outstanding rather than as done.
- [x] **MF-2** An answer about an inline-only transcript was labelled `unsupported · not in this meeting`
  for every sentence. `askSegments` is empty when there is no `transcript.json` — true for every
  pre-3.2 meeting, which is most of the library — and `grounded` could only match a segment, so
  `traced` was structurally pinned to zero while `unsupported` equalling the number of sentences made
  the answer look caught. Confirmed by reading the only two paths through `receivedQuestion`. Fixed
  with `MeetingQnA.groundedInTranscript`, checked against the transcript the answer was actually
  generated from, labelled "in this transcript · no timestamps available".
- [x] **MF-3** A late answer was applied to whichever meeting was open. `askNoteID` was assigned only
  in the callback, so `loadSelection`'s reset could never fire for the in-flight question, and the
  callback mutated `askThread` unconditionally. `App.swift` keeps no `current` either, so the answer
  text itself does not say which meeting it belongs to. Fixed: the note id is captured when the
  question is sent and the answer is refused out loud if the operator has moved on.
- [x] **MF-4 / MF-5** A question and a minutes run could overlap, and nothing could cancel a question.
  `ask()` never set `phase`, so Generate MoM, New Meeting and Start stayed live; `runPipeline` guarded
  only `phase == .idle`; the child inherited the API key over stdin; `cancelQuestion` was unreachable
  dead code because the Cancel button is hidden unless `phase == .generating`; and quitting while a
  question ran left an orphaned child holding the key, since `applicationShouldTerminate` only looked
  at `phase`. Fixed with an `asking` flag that drives the same busy/cancel affordances, cancels
  through the existing button, and terminates the child on quit.
- [x] **MF-6** Up to 450 KB was written to the child's stdin on the main thread before the background
  hop, against a ~64 KB pipe: the UI would freeze for as long as the interpreter took to start and
  drain it. `run()` and the write now happen on the background queue, with the failure path returning
  to the main queue.
- [ ] **MF-7** DEFERRED, see the deferred list below. The rate-limit wait bought nothing. `remote_api.py` slept and then raised, so
  `mom_pipeline.py`'s `ProviderHealth` retired the provider after two waits and never retried the
  request that had just been waited for. A single 429 cost the wait, the provider, and every later
  chunk's chance of using it. **Still true**: changing the transport's retry semantics needs the four
  rate-limit cases in `tests/test_request_budget.py` rethought at the same time, which did not fit
  beside everything else in this pass. Filed as #26. The fallback-counting half of the finding *is*
  fixed, under MF-19.
- [x] **MF-8** A citation whose quote had no letters or digits was accepted as verbatim evidence.
  `"some text".contains("")` is **true** — the reviewer predicted the opposite for Swift, and measured
  it here: `contains empty -> true`. Either way the hole was real on both sides, and on Thai text it
  is easy to hit because `speech()` strips marks and spacing. Fixed in both implementations.
- [x] **MF-9** A transcript with no anchors was labelled `window 00:00–00:00`. `mom_pipeline.py`
  emitted `window: [0, 0]` for the whole-text fallback and `citationLabel` preferred the window.
  Claiming a time the store cannot support is the thing #13 was closed for refusing to do. Fixed on
  both sides: no window when the anchors are not the segment json, and the label says so.
- [x] **MF-10** The migration stamped `keep['updated'] = now`, so every merged meeting would be marked
  "possibly stale" by the board and jump to the top of the list. `merge()` already took the newest
  `updated` in the group, so the line added nothing but a false claim. Removed.
- [x] **MF-13** `P5` printed `PASS` whether or not the output matched the designated requirement; the
  DR text only decorated the note. Now a mismatch is a failure, since "release-quality" is the claim.
- [x] **MF-14** The same skip-blindness I had fixed in `P13` was still in `P1`, `P9` and `P14`:
  `skipped=3` on three cases emits `PASS`. All four now go through one `suite_verdict`, which fails a
  run where every case skipped.
- [x] **MF-16** The bundle-seal test's negative case wrote a real `__pycache__` into the signed bundle
  it exists to protect, and left it there if the run was interrupted — breaking `P5` and `P17` from
  inside the suite that certifies them. The control case now runs against a copy of the same layout,
  and asserts the bundle stayed clean afterwards.
- [x] **MF-19** `spend.fallbacks` was always zero on the ask path: `provider_chain` already puts the
  fallback provider second, so nothing ever called `note_fallback()`, while `#4`'s claim is that the
  spend record shows where the run actually went. Counted in both the pipeline and the harness.
- [x] **MF-20** One of the migration's two "is the app open" probes could never match: `pgrep -f
  'MeetRecorder.app'`, while the bundle is `Meet Recorder.app`, with a space. Removed rather than
  widened, since a looser match would fire on unrelated command lines.
- [x] **MF-12** `P12` was a grep on a view file. `--ask-self-test` — the one test that exercises the
  Q&A logic — was run by no test, no CI job and no predicate, and a line in the PR claimed CI ran it.
  `P12` now runs it, and still requires the tab to be wired.

### Adopted after measurement corrected the diagnosis

- [x] **MF-15** The two sides really did disagree about what counts as the same words, but not the way
  the reviewer said, and the test they cited
  (`tests/test_ask_eval.py::test_the_normalisation_rules_are_the_same_on_both_sides`) **does not
  exist** — `grep -n "def test" tests/test_ask_eval.py` has no such case, and no test compared the two
  implementations at all. Measured with the app's own binary:

  | input | app | harness |
  | --- | --- | --- |
  | `ตัด` | `ตัด` | `ตด` |
  | `é` (decomposed) | `é` | `é` |
  | `Αθήνα` | `αθήνα` | `αθήνα` |
  | `Москва` | `москва` | `москва` |

  The disagreement is exactly on **Thai vowel and tone marks**: Foundation's `alphanumerics` is
  `IsAlphabetic`, which admits them, while Python's `str.isalnum()` is category-based and drops them.
  Every Thai quote carrying marks — nearly all of them — was verbatim evidence in the app and
  invention in the score harness, which is the one language pair this product exists for. Both sides
  now name the alphabet (letters, digits, the whole Thai block) instead of inheriting it from a
  library, and `--speech-fold` publishes the app's rule so the harness compares against the shipped
  behaviour rather than against its own re-implementation.

### Partly adopted

- [x] **MF-11** Correct that `transcriptText` preferred the inline copy, so a note whose file was
  regenerated in place would keep answering from the stale text while reading the fresh file for the
  windows it cites. Fixed: the file is the source, an inline copy is only a fallback when the file is
  gone, and it is never preferred. Rejected the "destroyed the note's own copy" framing: the copy was
  the *pre-regeneration* text, so keeping it is the bug the issue was filed to fix, and
  `scripts/audit-notes.py` already fails the migration on unreadable files.

### Rejected, with evidence

- [x] "The 450,000-character cap is arbitrary and silently refuses ordinary meetings." The cap is
  measured, not invented: the largest record in the shipped store is 134,654 characters
  (`tests/verification-3.3.0.json`), so it allows roughly three times the largest meeting the code has
  ever seen. It is not silent — the refusal names the size, the limit and what to do — and the same
  figure is printed in the inspector beside the length. A user who does hit it gets a number and an
  instruction. Raising it is a preference, not a defect; the number is in one constant.
- [x] "The safe subscript helpers are defensive coding against impossible states." The empty-subscript
  crash in this codebase is documented in `CHANGELOG.md` as having actually happened — a terminated
  child's `JSONSerialization` threw `NSRangeException` — and one of the helpers carries that comment.
  This is the codebase's own response to its own history, not speculation.
- [x] "The 60-second wait cap is arbitrary." It is bounded by something real: `RequestBudget` also
  caps the number of waits per run, and the ceiling exists because a server-suggested wait longer than
  a minute is a server telling us to come back later, not to sit there. Both numbers are named
  constants with the reasoning beside them.
- [x] "Placeholders could flip an existing install from gateway to local." Not through that path:
  `API.swift` reads `endpoints.json` **once** at process start, which is why the Settings pane says a
  restart is required. A real endpoint whose host happens to contain `test` is a fair risk, though, so
  it is now named out loud in the config summary rather than treated as impossible.

### Deferred, filed as issues

- **Board canvas layout.** `Notes.swift` put an `NSScrollView` inside the scroll view's document view
  and pinned the canvas on all four edges with autoresizing left on, which the file itself warns
  against twelve lines above. Over-constrained, and possibly unable to scroll past the first screen.
  Needs a pointer to confirm — the lane this machine cannot run. Filed as #22.
- **A missing minutes folder is silent.** `Board.swift` `continue`s when `MoM.json` is absent, while
  `scripts/audit-notes.py` counts the same shape; a minutes folder pruned by hand would shrink the
  board with no message. Filed as #23.
- **The gateway models are hardcoded defaults** (`mom_pipeline.py`) in a product whose stated point is
  endpoint-independence, so an endpoint that does not serve `mantis-flash-asr` gets a provider error
  rather than a suggestion. Filed as #24.
- **The rate-limit wait still buys nothing** (MF-7), filed as #26: `remote_api.py` sleeps and then
  raises, so the provider is retired without the waited-for request ever being retried.
- **`--action-board` reads only `MoM.json`**, unlike the board itself, which also reports damaged
  files; the CLI cannot show what the UI counts as damaged. Filed as #25.

## What the review said was overbuilt

Accepted: the action board's filter, link-to-meeting and possibly-stale affordances are speculative —
3 of 135 actions carry a parseable date, so "due within 7 days" is a control for data that barely
exists. The board still ships them because they cost nothing when empty and #7 was signed off; they
are the first things to cut if the board earns its keep without them.

Rejected: the store-shape migration. It is the one change that makes the list honest about duplicate
recordings, and `P8` holds it until an operator runs it deliberately.

- [ ] Claude Code second pass completed, findings verified the same way.

## Claude Code re-run

To be appended here when the usage window reopens: the same prompt, the same read-only constraint, the
same requirement to quote `file:line`. Findings will be verified the same way before anything changes.
