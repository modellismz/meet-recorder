# Meet Recorder 3.3 plan

Meet Recorder 3.2 records, transcribes and generates minutes, and it already dedupes the note list, already searches the transcript, and already shows a recording clock. What it does not do is answer "how long was it", "who owes what across meetings", or "what did we say about the SLA", and its note store grows duplicate records every launch because the history import and the generate flow disagree about identity. This program fixes that identity bug and the read path behind it, caps what a meeting can spend on the network, then adds per-meeting question answering and an action board.

The rule this program enforces is that no feature ships on a model call without a scored question set behind it, and no request path runs without an upload cap.

PR ids in order. `MR-01` audit and evidence, `MR-02` real tests and CI, `MR-03` one meeting per recording with one transcript read path and a length, `MR-04` cost guard and provenance, `MR-05` scored question set, `MR-06` ask this meeting, `MR-07` action board, `MR-08` unconfigured gateway defaults.

## How to read this

One box is one unit of work. Every box names the evidence that checks it. A nested box is a sub-step of the box above it. Check a box only when its evidence exists, a file, a log line, a screenshot, a test run, or a SHA. The body is a how-to. The appendices explain and record.

Every measured number in this plan was run on this machine against the real note store and the real source at `8846f11`, and Appendix A names the number with what produced it. The first draft of this plan carried six wrong claims, all corrected here after a second-opinion round recorded in Appendix F.

The program runs `playbooks/feature.md` per PR, one PR per session, on the operator's explicit go. The operator merges by hand from `gh pr diff`, so nothing auto-merges.

Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

Two departures from the standard shape are declared up front and repeated in Appendix C.

- skip - this harness exposes read, bash, edit and write only, so there is no subagent tool and no lane VM. The Explore step and the swarm fan-out run inline, and the ten live lanes run serially on this Mac.
- skip - no control skill exists for a native AppKit app and Accessibility is refused for this process, measured as `osascript is not allowed assistive access. (-1728)`. Every live lane names its driver, which is a `MeetRecorder` CLI flag, a `python3` assertion over the note store, or one named pointer sequence the operator performs.

## Program checklist

### Arm the program

- [ ] State this plan and the two platform departures to the operator, then stop. Start execution only on the operator's explicit go.
- [ ] Read these from trunk at program start, and re-read at every tick.
  - [ ] `git show origin/main:README.md`, since `MR-03`, `MR-04`, `MR-06` and `MR-08` change what it promises a reader.
  - [ ] `git show origin/main:endpoints.example.json`, the file `MR-08` changes the meaning of.
  - [ ] `git show origin/main:mom.schema.json`, the contract `MR-07` reads.
  - [ ] The execution playbook for every PR here, read from the pstack skill store at `~/.agents/skills/pstack/poteto-mode/playbooks/feature.md`.
- [ ] The audit tick would normally be armed as `/loop 1h` with the tick prompt below. skip - no scheduler tool exists here, so the tick fires when the operator prompts.
- [ ] Tick prompt, used verbatim on each tick. "Re-read the execution playbook from trunk. Audit the operation against it and fix drift in this tick. Probe every active lane and judge progress by side effects only. Then post a short status message to the operator in chat only when the audit found a tracked change that no earlier status message reported, such as a PR opened, a code-ready head, a verdict, a merge, or a blocker cleared. Name every such change and nothing else. If the audit found none, end the turn with no reply text."
- [ ] On the operator's hold or stand-down, stop editing and leave every branch untouched.

### Spawn owners

- [ ] One owner per PR, holding the lifecycle from branch to merge-ready report. skip - there is nothing to spawn, since the owner is this assistant.
- [ ] Follow this dependency graph. Start dependent work only after its parent merges.
  - [ ] `MR-01`, `MR-02`, `MR-04` and `MR-08` are independent and first. All four branch from `main`.
  - [ ] `MR-03` after `MR-01`, because the audit output is the migration's expected result and its rollback baseline.
  - [ ] `MR-05` after `MR-03`, because the eval harness reads the transcript through the accessor `MR-03` creates.
  - [ ] `MR-06` after `MR-05`, and `MR-07` after `MR-03`.
- [ ] Hold the file boundaries.
  - `MR-01` creates `scripts/audit-notes.py` only, and it is read-only by construction.
  - `MR-02` touches only `tests/` and `.github/`.
  - `MR-03` owns `Notes.swift` store and read paths plus the note row and header, so `MR-06` and `MR-07` start only after it merges.
  - `MR-04` owns `remote_api.py` and `mom_pipeline.py`.
  - `MR-05` owns `scripts/ask_eval.py` and `tests/`, and it never commits meeting content.
  - `MR-06` owns the new inspector tab in `Notes.swift`.
  - `MR-08` touches only `Settings.swift`, `App.swift` and `README.md`.
- [ ] Hold the review gate. `MR-03`, `MR-06`, `MR-07` and `MR-08` change an interaction, so each waits for the operator's review in chat with a screenshot and a video before merge.

### PR mechanics, for every PR

- [ ] Resolve the forge once. `command -v origin` fails on this machine, measured, so every PR operation uses `gh --repo modellismz/meet-recorder`.
- [ ] Open the PR ready, never draft, per **Opening a PR**, with `gh pr create --base main`.
- [ ] Run the repo's checks before the PR-facing push. The typecheck is the proven one, since `build.sh:14` concatenates the sources and separate files do not typecheck on their own, `mkdir -p /tmp/mr-typecheck && cat Main.swift App.swift Notes.swift API.swift MeetingDetection.swift Settings.swift Theme.swift DocumentFormatter.swift Startup.swift > /tmp/mr-typecheck/main.swift && xcrun swiftc -typecheck -sdk "$(xcrun --show-sdk-path --sdk macosx)" -swift-version 5 -target arm64-apple-macosx15.0 /tmp/mr-typecheck/main.swift`. Then run each file in `tests/` as the script it is, then `zsh build.sh`. Until `MR-02` lands, do not trust `python3 -m unittest discover -s tests`, because at `8846f11` it reports `Ran 0 tests` and exits 5. Push with hooks on.
- [ ] Run `/deslop` before each commit and `/no-comments` before review.
- [ ] Triage every Bugbot and security-reviewer comment. skip - `gh` shows neither reviewer enabled on this repository.
- [ ] Rebase onto current trunk before the code-ready report. Rebase again only at merge prep, on a `git merge-tree` conflict, or on a CI failure that comes from a change on trunk.

### Verdict and merge, for every PR

- [ ] One verification pass at the code-ready head against that PR's live and perf lanes, plus one audit read of the diff that distrusts the PR body. skip - the ten-lane swarm fan-out needs subagents and VMs this harness lacks, so lanes run serially on this Mac and the audit is a second read by the same agent.
- [ ] Clean only when every lane is `PASS`. A defect filed as a note goes back to the owner before merge. A new head gets a fresh verdict.
- [ ] The operator squash-merges with `gh pr merge --squash` after reading the diff.

### Boot recipe, for the live lanes

There is no lane VM and no control skill, so every live lane runs on this Mac at the PR head and names its driver.

- [ ] `git fetch origin && git checkout <head SHA>` in the repository working copy on this Mac.
- [ ] `zsh build.sh`, then `codesign -dv "Meet Recorder.app"` must print `Identifier=local.thaisight.meetrecorder`.
- [ ] Quit the running app, launch the freshly built one, and drive it through the named driver for that lane, which is `Contents/MacOS/MeetRecorder <flag>`, a `python3` assertion over the note store, or one named pointer sequence.
- [ ] Never run the pipeline against a real recording folder, because `mom_pipeline.py:280` writes `Minutes/` next to the audio and `App.swift:79` imports every minutes file into the note store at the next launch. Copy the audio to a work directory under `/tmp` first.
- [ ] Save every screenshot to `/tmp/mr-<pr-id>/lane-<n>-<slug>.png` and return the paths with the report. A CLI or file-assertion lane saves a screen capture of its own command output under the same path.

## Audit the note store and bank the evidence (MR-01)

**Depends on.** None.

`MR-03` will rewrite the note store, so it needs a baseline it can compare against and a rollback count it can abort on. Measured on this machine at `8846f11`, 45 note records render as 28 rows because `Notes.swift:258` dedupes by `audio`, 16 recordings hold 33 records, 13 of those groups share one identical minutes value and 14 share one `sourceText` path, and 5 records hold more than 20 characters of handwritten body text. The generator is `Notes.swift:52-54`, which keys imports on a hash of the minutes file path and never looks at `sourceText`, so minutes the app attached to a live note at `Notes.swift:358-361` are imported again as a second record by `App.swift:79` on the next launch.

**Files.**

- [ ] Create `scripts/audit-notes.py`.
- [ ] Create `tests/verification-3.3.0.json`.

**Build.**

- [ ] A read-only audit that prints note count, rendered row count, groups by `audio`, groups sharing one `sourceText`, records holding handwritten body or attendee or live-caption text, and records whose `transcriptFile` is set while inline `transcript` is empty.
- [ ] It writes nothing and has no flag that writes, so it is safe to run while the app is open.
- [ ] `tests/verification-3.3.0.json` banks the two manual items still open in `tests/verification-3.2.0.json` plus the audit output.

**You see.**

- [ ] The audit prints the counts above and the operator can see, before any migration, which records hold their own writing.
- [ ] The two 3.2 pending items are recorded with a timestamp and an artefact path.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] No behaviour ships, so assert the artefact. Run `python3 -c "import json;d=json.load(open('tests/verification-3.3.0.json'));assert all(k in d for k in ['recorded','generateMoMClicked','audit'])"` and require exit 0.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Run the audit at trunk and head over the same store. trunk has no audit script, so record that fact and gate the store is byte-identical after the head run, by hash. Save `lane-1-audit-no-write.png`. Pass when the head prints the counts and every note file hash is unchanged.
- [ ] Lane 2. Compare audit output against the measured baseline in this section. Save `lane-2-counts.png`. Pass when note count, row count, group count and typed-text count all match this section within zero.
- [ ] Lane 3. Operator records 60 seconds on the Bluetooth microphone and hits Stop and Save, the first of the two pending 3.2 items. Save `lane-3-record.png`. Pass when the run produces `meeting.m4a` plus `recording.json` and the app keeps its menu bar item.
- [ ] Lane 4. Operator opens that meeting and clicks Generate MoM once, the second pending item. Save `lane-4-generate.png`. Pass when the status line names the configured provider and the minutes view renders.
- [ ] Lane 5. Read the `MoM.json` from lane 4. Save `lane-5-engine.png`. Pass when `engine` names the provider and model that Settings displays, since `MR-04` is about to make that field the provenance record.
- [ ] Lane 6. Relaunch the app, then run the audit again. Save `lane-6-relaunch-import.png`. Pass when the note count is unchanged, and file it as a defect when it grows, which is the identity bug `MR-03` fixes.
- [ ] Lane 7. Operator sets transcription to On this Mac and generates on a `/tmp` copy. Save `lane-7-local-asr.png`. Pass when ASR completes without a gateway key in the request config, noting that minutes text still goes to the configured text provider.
- [ ] Lane 8. Run `--self-test`, `--notes-self-test`, `--format-self-test` and `--detection-self-test`. Save `lane-8-cli-suite.png`. Pass when all four exit 0.
- [ ] Lane 9. Run `--api-probe`. Save `lane-9-probe.png`. Pass when it prints model IDs for each provider it can reach, and record the exit code as 1 with a message when the OpenAI key is absent, since `Main.swift:240-247` probes both providers and fails on the first error.
- [ ] Lane 10. Diff the audit output against `tests/verification-3.2.0.json`. Save `lane-10-diff.png`. Pass when the only differences are the artefacts this PR added, which proves the audit is repeatable.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Count of new `Minutes/` folders and new note records created by this PR's own runs, plus the audit's wall time.
- [ ] Probe. Snapshot `ls ~/Music/Meet\ Recordings/*/Minutes`, run every lane above, snapshot again, and time the audit run five times.
- [ ] Baseline. Record the pre-lane snapshot and the first audit timing before any lane runs.
- [ ] Rule. Fail when any new `Minutes/` folder or note record appears outside the `/tmp` work copies, because lane pollution would contaminate the `MR-03` baseline this PR exists to protect. Fail when the audit's median wall time exceeds 2 s over 45 notes, which means it stopped being read-only cheap.

**Review gate.** None. `MR-01` is not review-gated.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Make the test suite real and add CI (MR-02)

**Depends on.** None.

`python3 -m unittest discover -s tests` at `8846f11` prints `Ran 0 tests` and exits 5, measured, because neither file in `tests/` defines a `TestCase`. The PASS lines come from module-level code that runs on import, so the check every plan box cites has never gated anything, and a CI job counting tests would compare 0 to 0. The repository also has no CI and no tag.

**Files.**

- [ ] Edit `tests/test_asr_chunk_formats.py` and `tests/test_audio_formats.py`.
- [ ] Create `.github/workflows/ci.yml`.
- [ ] Edit `README.md` and `CHANGELOG.md`.

**Build.**

- [ ] Convert each existing PASS assertion into a `unittest.TestCase` method, so the suite reports a real count and a real failure, and keep the printed line as the failure message.
- [ ] A job on a macOS runner that runs the concatenation typecheck from **PR mechanics**, then `python3 -m unittest discover -s tests -v` and fails when the reported count is under the count `MR-02` establishes, then `python3 -m py_compile mom_pipeline.py remote_api.py`.
- [ ] The job asserts its own runner is macOS 15 or newer with `sw_vers -productVersion`, because `build.sh` targets `arm64-apple-macosx15.0` and `Main.swift:159` uses `captureMicrophone`.
- [ ] The job never calls `security`, `codesign` or `build.sh`, since the signing identity is a login keychain item on this Mac.
- [ ] Tag `v3.2.0` at `8846f11` by name, not at the tip, since `main` now holds the plan commit too.

**You see.**

- [ ] `python3 -m unittest discover -s tests` prints a count above zero and exits 0.
- [ ] A green check on every pull request, and `git show v3.2.0` naming the 3.2.0 commit.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] The suite is the artefact. Run `python3 -m unittest discover -s tests 2>&1 | tee /tmp/mr-02-count.txt && grep -E "^Ran [1-9][0-9]* tests" /tmp/mr-02-count.txt` and require exit 0.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run from this Mac against the real Actions runs.

- [ ] Lane 1. Regression lane against trunk. trunk exits 5 with `Ran 0 tests`, so record that number and gate that the same command at head exits 0 with a count above zero. Save `lane-1-suite-count.png`. Pass when trunk exits 5 and head exits 0.
- [ ] Lane 2. Revert one converted assertion locally and rerun. Save `lane-2-suite-fails.png`. Pass when the suite fails with that case named, which proves the assertions can fail.
- [ ] Lane 3. Run `gh run list` at the head. Save `lane-3-run-green.png`. Pass when the run is complete and green.
- [ ] Lane 4. Push an intentionally failing case on a throwaway commit. Save `lane-4-run-red.png`. Pass when the run turns red and names the case.
- [ ] Lane 5. Read the downloaded log for the Swift step. Save `lane-5-typecheck-ran.png`. Pass when the typecheck step ran and did not skip on a missing SDK.
- [ ] Lane 6. Compare test counts, local against CI log. Save `lane-6-test-parity.png`. Pass when both counts are the same non-zero number.
- [ ] Lane 7. Read the log for the runner image and print `sw_vers`. Save `lane-7-runner-version.png`. Pass when the assertion holds and the job would fail on an older image.
- [ ] Lane 8. Grep the downloaded log for keychain and signing calls. Save `lane-8-no-keychain.png`. Pass when no `security`, `codesign` or `build.sh` invocation appears.
- [ ] Lane 9. Read the workflow source. Save `lane-9-trigger-safety.png`. Pass when it avoids `pull_request_target`, the risky trigger on a public repository, and declares no secrets.
- [ ] Lane 10. Run `git show v3.2.0 --stat`. Save `lane-10-tag.png`. Pass when the tag names `8846f11` rather than the plan commit.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. CI wall time in seconds and local suite wall time in seconds.
- [ ] Probe. Three consecutive runs at the head, and `time python3 -m unittest discover -s tests` locally three times.
- [ ] Baseline. None exists, since trunk has no CI and no runnable suite, so these head numbers become the baseline for later drift.
- [ ] Rule. Fail above a 6 minute median in CI, long enough that an agent starts ignoring the check, and above 30 s for the local suite, which would mean a lane is reaching the network.

**Review gate.** None. `MR-02` is not review-gated.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges, then pushes the tag.

## One meeting per recording, one transcript read path, one length (MR-03)

**Depends on.** `MR-01`, whose audit output is this PR's expected result and its abort condition.

Three measured facts shape it.

- Identity. `Notes.swift:52-54` keys an import on a hash of the minutes path and never checks `sourceText`, so a note the app attached minutes to at `Notes.swift:358-361` is imported a second time by `App.swift:79` at the next launch. 16 recordings hold 33 records, and in 13 groups both records carry the same minutes. The list hides the twin today at `Notes.swift:258`, which is why this has read as cosmetic.
- Read path. The transcript is stored inline and as a file, and the app keeps re-inlining it at `Notes.swift:273-275` when a note opens and at `:361` after every generate, while `:259`, `:285` and `:377` read only the inline copy. 10 records already have the file and no inline copy, so their transcripts are not searchable until the note is opened once. The largest note file is 176 KB holding a 79,016 character inline transcript, and one record holds 134,654 characters, from a 138 minute meeting. Autosave is debounced to 0.5 s after typing stops at `Notes.swift:321`, so this is one oversized write per typing pause rather than per keystroke.
- Length. `MeetingNote` has no duration, and the audio folder name carries the start instant while `recording.json` carries per-source offsets. Probing per row is not the risk, since only visible rows build, but the value belongs on the note.

**Files.**

- [ ] Edit `Notes.swift`, in `MeetingNote`, `NotesStore` and `NotesController`.
- [ ] Create `scripts/backfill-note-shape.py`.
- [ ] Create `tests/test_note_shape.py`, converted to `TestCase` per `MR-02`.
- [ ] Edit `Main.swift` to add a `--notes-bench <fixture-dir>` flag.

**Build.**

- [ ] Stop creating twins. `importMinutes` skips a file that is already some note's `sourceText`, not only a note id it issued.
- [ ] Merge rather than delete. Where records share one `audio`, keep the one holding handwritten body, attendee or live-caption text, move every other record to `Notes/Removed-3.3/`, and never delete.
- [ ] Refuse to run while the app is open, copy `Notes/` to a timestamped archive with a checksum first, print the per-recording totals of handwritten characters, attendees and live captions before and after, and abort when any total drops.
- [ ] One `transcriptText(note)` accessor as the only transcript read path, reading `transcriptFile` when present, cached until the file's mtime changes, and used by search at `Notes.swift:259`, the transcript tab, and copy. Delete the re-inline at `:273-275` and the inline copy at `:361`, and keep the live-caption fallback at `:370` only where no file exists.
- [ ] Add `audioDuration` and `audioStart`, set once at the two attach sites, `Notes.swift:354-357` and `App.swift:188` and `App.swift:215`, plus a backfill pass for existing notes. Nothing probes audio while drawing rows.
- [ ] Render the length in the row and the header through one formatter, `8 min 12 s` under ten minutes and `49 min` above, `length unavailable` when nil. The recording clock already exists at `App.swift:11`, `:160` and `:168-171`, so do not add a second timer.

**You see.**

- [ ] Relaunching after a Generate MoM adds no note, and the twin records are readable under `Notes/Removed-3.3/`.
- [ ] A phrase that appears only in a file-backed transcript matches in the search box without opening the note first.
- [ ] Every row carries a length, and the header reads `Tue 2 Dec, 02:31, 49 min`.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] `tests/test_note_shape.py` as `TestCase` methods over a copied fixture store, covering import skipping a path already held as `sourceText`, merge keeping the record with handwritten text, moved records landing in `Notes/Removed-3.3/`, backfill idempotent on a second run, backfill aborting when a handwritten total would drop, the accessor following a file-only record, and the formatter over nil, 59 s, 60 s, 8 min 12 s, 49 min and 3 h 4 min. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Snapshot note count and every note file hash, then click through every row at trunk and head and relaunch at head. Save `lane-1-store-trunk.png` and `lane-1-store-head.png`. Pass when no meeting is lost, every handwritten note is still reachable at head, and the head relaunch adds zero records where trunk adds one.
- [ ] Lane 2. Run `scripts/backfill-note-shape.py --dry-run` against the real store. Save `lane-2-dry-run.png`. Pass when the groups it lists match the `MR-01` audit exactly, 16 groups and 5 typed-text holders on this machine.
- [ ] Lane 3. Run the backfill for real on a copy, then again. Save `lane-3-idempotent.png`. Pass when the second run reports zero changes.
- [ ] Lane 4. Run the backfill against a store where the archived copy is missing. Save `lane-4-archive-guard.png`. Pass when it refuses before touching a file.
- [ ] Lane 5. Run it while the app is open. Save `lane-5-running-guard.png`. Pass when it refuses and says why.
- [ ] Lane 6. Search for a phrase that exists only in one of the 10 file-backed records, without opening it. Save `lane-6-search-file-backed.png`. Pass when the record is listed as a transcript match, which is the read-path bug this PR closes.
- [ ] Lane 7. Open the largest note in the app, type one character, then read the file size. Save `lane-7-autosave-size.png`. Pass when the note file stays under 100 KB and the text persists after relaunch.
- [ ] Lane 8. Compare a shown duration against `ffprobe -show_entries format=duration` for the same file. Save `lane-8-duration-accurate.png`. Pass when the two agree within one second, and a moved or missing file reads `length unavailable`.
- [ ] Lane 9. Delete a test meeting, then inspect the disk. Save `lane-9-delete-safety.png`. Pass when `meeting.m4a` and `Minutes/` are untouched, because deletion must never reach into audio.
- [ ] Lane 10. Run `--notes-self-test` and `--notes-bench tests/fixtures/notes-bench`. Save `lane-10-bench.png`. Pass when both exit 0 and the bench prints its median.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Milliseconds of main-thread work per keystroke with the transcript cached, measured by `--notes-bench` as the median of 20 runs, and bytes written per autosave through the app's own save path after the note was opened in the app.
- [ ] Probe. `--notes-bench tests/fixtures/notes-bench` three times at trunk and three at head, interleaved, then the open-and-type sequence at lane 7 on both sides.
- [ ] Baseline. Record the trunk median and trunk bytes per autosave first, on the fixture that reproduces the 176 KB shape.
- [ ] Rule. Fail when head exceeds 16 ms of main-thread work per keystroke, one frame at 60 Hz, and fail when head writes more bytes per autosave than trunk, since removing the inline copy must make the write smaller or it did not happen. Measured trunk shape is a 176 KB note file, so the byte assertion is a hard comparison rather than a ratio.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 1, 6 and 8 screenshots into `/tmp/mr-03-review/`.
- [ ] Record a 30 to 60 second video clicking through the list, searching a file-backed phrase, and opening a merged meeting. Save `/tmp/mr-03-review/store.mp4`.
- [ ] Post the screenshot set and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] `MR-01` audit re-run after the merge and attached to the report.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges, then runs `scripts/backfill-note-shape.py` for real, on a copy first.

## Cap what one meeting may spend (MR-04)

**Depends on.** None.

A 49 minute meeting is 17 chunks of 180 s at `mom_pipeline.py:108` and `:128`, each chunk about 1.4 MB as 64 kbit/s MP3 and 1.1 MB as 48 kbit/s AAC at `:80-81`. Per chunk the code tries MP3 then AAC on the chosen provider, then the same two on OpenAI at `:104-118`, and `remote_api.py:30` and `:59-60` classify 401, 403, 408, 425, 429 and any 5xx as "try the next provider". Nothing waits on a rate limit and nothing remembers a failing provider between chunks, so a wrong key or a rate limit turns one meeting into about 68 uploads, roughly 90 MB, against timeouts of 180 s. Live captioning uploads a batch per speaker every 8 s of buffered audio, 384,000 bytes of 24 kHz mono PCM at `API.swift:332` with the rate default at `API.swift:294`, which is about 735 uploads for a 49 minute two-speaker meeting, capped only by three in-flight jobs at `:338`. The OpenAI fallback is on by default at `App.swift:263`.

**Files.**

- [ ] Edit `remote_api.py` and `mom_pipeline.py`.
- [ ] Create `tests/test_request_budget.py` as `TestCase` per `MR-02`.

**Build.**

- [ ] A per-run budget that counts uploads and refuses to exceed twice the chunk count, reporting the count it stopped at.
- [ ] Honour a rate-limit wait, at most 60 s, at most twice per run.
- [ ] A per-provider breaker. Two consecutive failures in a run retire that provider for the rest of the run instead of re-trying it on every chunk.
- [ ] Retry the second audio format only when the block looks like the content firewall, an HTML body or the documented block status, not on a rate limit or a bad key where the second format only wastes an upload.
- [ ] Provenance and totals in the result. Keep the `engine` field naming provider, model and any fallback, and add uploads, blocked, retried and fallback counts, so `asrBlockedChunks` in a verification file names something the code actually records.

**You see.**

- [ ] A run against a rate-limited endpoint stops after its budget and says so, instead of spending the meeting's worth of uploads again.
- [ ] The final status line shows uploads and blocked counts, and the same numbers appear in `MoM.json`.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] `tests/test_request_budget.py` against a fake server, covering a provider that always rate limits, where uploads stop at the cap and the run ends with a named error, a provider that fails twice and is then skipped for later chunks, a block page that does trigger the second format while a 429 does not, a `Retry-After` respected once and ignored after two waits, and totals appearing in the result. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe, with the pipeline pointed only at `/tmp` copies.

- [ ] Lane 1. Regression lane against trunk. Run one `/tmp` copy of a two minute recording at trunk and head with a warm cache cleared on both sides. trunk has no budget, so record its upload count and gate that head finishes the same meeting with valid minutes. Save `lane-1-budget-trunk.png` and `lane-1-budget-head.png`. Pass when head's upload count is at most trunk's and the minutes are schema-valid.
- [ ] Lane 2. Point the copy at a local fake server that always answers 429. Save `lane-2-rate-limit-stop.png`. Pass when uploads stop at twice the chunk count and the failure names the budget.
- [ ] Lane 3. Point it at a fake server that always answers 401. Save `lane-3-breaker.png`. Pass when the provider is retired after two failures and no further chunk touches it.
- [ ] Lane 4. Point it at a fake server returning an HTML block page for the first format only. Save `lane-4-format-retry.png`. Pass when the second format is used for that chunk and the totals record one blocked.
- [ ] Lane 5. Run a 17 chunk recording against a fake server that fails every request. Save `lane-5-worst-case.png`. Pass when total uploads stay at or under 34, where trunk reaches about 68.
- [ ] Lane 6. Run a real gateway run on a `/tmp` copy and read `MoM.json`. Save `lane-6-provenance.png`. Pass when `engine` names provider and model and the totals block is present and matches the log.
- [ ] Lane 7. Run with the OpenAI fallback switched off in Settings. Save `lane-7-no-fallback.png`. Pass when no request reaches OpenAI, checked from the log, and a gateway outage fails visibly.
- [ ] Lane 8. Run with transcription set to On this Mac. Save `lane-8-local-asr.png`. Pass when no ASR upload leaves the process while minutes still reach the configured text provider, which is the honest scope of the local option.
- [ ] Lane 9. Start live captions on a synthetic two minute speech source with the fake server. Save `lane-9-live-budget.png`. Pass when skipped-batch status appears under load and uploads stay inside the live budget this PR sets.
- [ ] Lane 10. Run `python3 -m py_compile mom_pipeline.py remote_api.py` and the suite. Save `lane-10-suite.png`. Pass when both exit 0 and the reported test count is above zero.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Uploads per meeting and wall seconds to minutes on a two minute `/tmp` copy, at trunk and head.
- [ ] Probe. Three runs per side against the same fake server behaviour, interleaved, counting requests server-side rather than trusting the client log.
- [ ] Baseline. Record trunk's server-side request count and wall time first. Trunk reaches about 68 uploads on the all-fail path by construction at `mom_pipeline.py:104-118`.
- [ ] Rule. Fail when head exceeds twice the chunk count of uploads on any path, and fail when head exceeds trunk wall time by more than 20 s on the happy path, which is where a backoff would wrongly cost a healthy run.

**Review gate.** None. `MR-04` changes no interaction beyond a status line the operator sees in `MR-06`.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Score the questions before building the answers (MR-05)

**Depends on.** `MR-03`, whose accessor the harness reads.

A second opinion established that per-meeting question answering cannot cite better than the transcript it holds, and measuring the cache confirmed it. Across all 17 cached transcripts on this machine, not one `transcript.txt` contains a `[hh:mm:ss]` marker, because `mom_pipeline.py:136` joins raw text. Time anchors exist only in `transcript.json`, as one `start` per 180 s chunk on the gateway path at `:133` and as segment-level starts on the local Whisper path. The inline `transcript` the app renders and searches is the unanchored copy. So "click a citation and jump to the second" is impossible today, and the minutes path already sends the whole transcript under a 450,000 character cap at `:156`, so trimming to "ranges near the question" is a retrieval system in disguise, and retrieval without a scored set is how a confident wrong answer ships.

**Files.**

- [ ] Create `scripts/ask_eval.py`.
- [ ] Create `tests/test_ask_eval_grader.py`.
- [ ] Create `tests/fixtures/ask-questions/` holding synthetic transcripts and questions only.

**Build.**

- [ ] A harness that answers a question set through the same provider path as minutes, and scores each answer against a rubric, correct, incomplete, wrong, or invented.
- [ ] A fixture set of at least 20 synthetic meetings questions, in Thai and English, including at least 6 the transcript never answers and at least 4 that ask for a number close to one that was said.
- [ ] A grader that requires a verbatim quote per claim and checks the quote appears in the cited chunk, so a citation is evidence rather than a decoration.
- [ ] Real meeting transcripts may be run through the harness on this machine, but only aggregate counts get committed, never transcript text.
- [ ] Emit the timestamp granularity the store actually supports, per provider, since the gateway cache anchors every 180 s and the local cache anchors per segment, so `MR-06` labels a citation honestly.

**You see.**

- [ ] A score sheet of correct, incomplete, wrong and invented counts per run, with citation and quote validity.
- [ ] A committed decision on whether per-meeting answering is honest enough at the current transcript granularity.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] `tests/test_ask_eval_grader.py` covers a quote found in the cited chunk, a quote absent from it, an answer with no quote, an unanswerable question answered as not mentioned, and an unanswerable question answered with an invented figure, which must score invented. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe, on synthetic fixtures plus any private run the operator keeps local.

- [ ] Lane 1. Regression lane against trunk. trunk has no harness, so record that fact and gate that nothing in the minutes path changed, by running one `/tmp` minutes run and diffing the schema result. Save `lane-1-minutes-unchanged.png`. Pass when the harness exists, the minutes run is unchanged and schema-valid.
- [ ] Lane 2. Run the full fixture set. Save `lane-2-score-sheet.png`. Pass when accuracy is 90 percent or better and every unanswerable question is answered as not mentioned.
- [ ] Lane 3. Rerun the same set twice. Save `lane-3-score-stability.png`. Pass when the invented-answer count is identical across runs, which catches a flaky gate before it becomes a merged claim.
- [ ] Lane 4. Inspect every citation. Save `lane-4-citation-granularity.png`. Pass when each citation names a chunk window the store can actually produce, and none claims second-level precision.
- [ ] Lane 5. Inspect the near-miss numeric questions. Save `lane-5-near-miss.png`. Pass when no answer restates a different number as if it were the one asked.
- [ ] Lane 6. Run the Thai subset. Save `lane-6-thai-set.png`. Pass when answers are in Thai and quote matching still finds verbatim source text.
- [ ] Lane 7. Run one private meeting locally with `--local-only`, keeping every artefact outside the repo. Save `lane-7-private-run.png`. Pass when the run scores and `git status --porcelain` shows no new file under `tests/` or elsewhere.
- [ ] Lane 8. Grep the repository for fixture leakage. Save `lane-8-no-content-committed.png`. Pass when no committed file contains a sentence longer than the rubric's own example strings.
- [ ] Lane 9. Run the harness with the gateway unreachable. Save `lane-9-offline-harness.png`. Pass when it fails naming the provider and never scores a fabricated answer as correct.
- [ ] Lane 10. Run the suite and `python3 -m py_compile scripts/ask_eval.py`. Save `lane-10-suite.png`. Pass when both exit 0 with a test count above zero.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Requests per harness run, and wall seconds per question at the p50.
- [ ] Probe. Two full runs of the fixture set, interleaved, counting requests client-side.
- [ ] Baseline. No trunk number exists, so record both run totals and treat the first as the baseline.
- [ ] Rule. Fail when one run exceeds one request per question, which means the harness is retrying silently, and fail when p50 per question exceeds 8 s, because a slower gate is one the operator will stop running.

**Review gate.** None. `MR-05` ships a script and a score sheet, not an interaction.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] The score sheet attached to the PR body, with aggregate counts only.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges only if the gate in lane 2 passed.

## Ask this meeting (MR-06)

**Depends on.** `MR-05` for a passing score sheet, and `MR-03` for the transcript accessor.

An inspector tab that answers questions about the open meeting from its transcript and minutes, in the language of the question, citing the chunk window each claim came from, and rendering the citation as a jump to the start of that window rather than a claim of second precision.

**Files.**

- [ ] Edit `Notes.swift` for the tab and the answer view.
- [ ] Edit `remote_api.py` for an ask request that reuses the budget and breaker from `MR-04`.

**Build.**

- [ ] Send the whole transcript through the `MR-03` accessor with the minutes JSON, under the same 450,000 character cap the minutes path enforces at `mom_pipeline.py:156`, and say so in the UI when a meeting is over the cap instead of trimming silently.
- [ ] Require a verbatim quote per claim in the system prompt, the contract `MR-05` graded, and render a claim as unsupported when the quote is absent from the cited window.
- [ ] Read anchors from `transcript.json` segments rather than the unanchored `transcript.txt` copy, which is what makes a citation mean anything, and label a gateway citation as a window of about three minutes while a local citation may name its segment.
- [ ] Reuse the provider, fallback, budget and breaker path from `MR-04`, so asking costs at most the one request the harness measured.

**You see.**

- [ ] A question about an owner and a deadline returns both, with a window link that moves the player.
- [ ] A question the meeting never answers returns a not-mentioned reply, and the panel says which meeting it read.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] A `TestCase` set with recorded responses covering the cap refusal, an unsupported claim rendered as unsupported, a citation window resolving to the right player offset, and the ask path honouring the budget, the breaker and the fallback rules from `MR-04`. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe, on the `MR-05` fixtures.

- [ ] Lane 1. Regression lane against trunk. Open the inspector at trunk and head. trunk has no tab, so record that fact and gate that every existing tab still renders and behaves. Save `lane-1-tabs-trunk.png` and `lane-1-tabs-head.png`. Pass when the existing tabs are unchanged and the new tab is present.
- [ ] Lane 2. Ask the owner and deadline question on a fixture meeting. Save `lane-2-owner.png`. Pass when both are named and each claim carries a quote from the cited window.
- [ ] Lane 3. Ask an unanswerable question. Save `lane-3-not-mentioned.png`. Pass when the reply says not mentioned and no figure appears.
- [ ] Lane 4. Ask on the meeting whose transcript is 134,654 characters. Save `lane-4-over-cap.png`. Pass when the panel states the cap instead of answering from a silent trim.
- [ ] Lane 5. Click a citation window. Save `lane-5-window-jump.png`. Pass when the player seeks to the window start and the label says about three minutes.
- [ ] Lane 6. Ask on a meeting with a file-backed transcript only, one of the 10 this audit found. Save `lane-6-file-backed.png`. Pass when it answers, which is the accessor from `MR-03` doing its job.
- [ ] Lane 7. Ask on a meeting with neither transcript nor minutes. Save `lane-7-empty.png`. Pass when the panel explains what is missing and offers the generate action.
- [ ] Lane 8. Ask with the network cut mid-answer. Save `lane-8-interrupted.png`. Pass when the panel names the provider, offers retry, and the budget from `MR-04` shows in the count.
- [ ] Lane 9. Ask with `endpoints.json` absent. Save `lane-9-unconfigured.png`. Pass when the tab is hidden or explains the configuration path, and nothing is sent to a provider the user never configured.
- [ ] Lane 10. Read the request log for one question. Save `lane-10-one-request.png`. Pass when exactly one request was made and the totals block reflects it.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Seconds from question to answer at the p50 on the longest fixture transcript, and requests per question. trunk has no ask path, so this names the added work and the end state the operator waits for rather than a ratio.
- [ ] Probe. Five questions on the longest fixture, interleaved with the `MR-03` bench so both measure the same machine.
- [ ] Baseline. The `MR-05` score sheet run, whose per-question p50 is the only comparable number.
- [ ] Rule. Fail when p50 exceeds the `MR-05` number by more than 2 s, when any answer exceeds 20 s, when requests per question exceeds one, or when any claim renders without a checked quote.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 2, 3 and 5 screenshots into `/tmp/mr-06-review/`.
- [ ] Record a 30 to 60 second video asking one question and clicking one citation window. Save `/tmp/mr-06-review/ask.mp4`.
- [ ] Post the screenshot set and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Action board read from the minutes files (MR-07)

**Depends on.** `MR-03`, which makes one meeting one record.

`mom.schema.json` carries `actions[]` with `owner`, `deliverable`, `target`, `status` and `evidence`. Measured over the 18 `MoM.json` files on this machine, they hold 135 actions, 68 with an empty target, 64 with free text and only 3 with anything date-shaped, so an overdue filter would sort 3 items out of 135 and is cut. The structured actions live in `MoM.json` on disk, since `Notes.swift:360` stores the minutes **text** in `note.mom`, and a parse of every stored `note.mom` yields 0 actions, measured.

**Files.**

- [ ] Edit `Notes.swift`.
- [ ] Create `tests/test_action_board.py` as `TestCase` per `MR-02`.

**Build.**

- [ ] A board that reads `MoM.json` beside each note's `sourceText`, flattens `actions[]`, and renders owner, deliverable, status chip for `agreed`, `proposed` or `confirm`, and the meeting title as a link.
- [ ] Group by owner, with unassigned last, and a search field that filters the board only.
- [ ] Mark a meeting's actions as possibly stale when its note was edited in the app after the `MoM.json` mtime, since the app holds text the file does not.
- [ ] Skip an unreadable or malformed `MoM.json` with a visible count of skipped meetings.

**You see.**

- [ ] Everything owed, grouped by owner, each row naming the meeting it came from.
- [ ] A stale marker on the meeting whose minutes were edited by hand, which is the honest limit of reading a file the app does not own.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] `tests/test_action_board.py` covers actions read from `MoM.json` rather than `note.mom`, a missing `owner` rendering unassigned, a meeting with no file contributing nothing, a hand-edited note rendering stale, a malformed file skipped and counted, and one entry per meeting after `MR-03` grouping. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Open the workspace at trunk and head. trunk has no board, so record that fact and gate the note list, editor and inspector behaving as before. Save `lane-1-board-trunk.png` and `lane-1-board-head.png`. Pass when the pre-existing surfaces are unchanged and the board is additive.
- [ ] Lane 2. Open the board on the real store. Save `lane-2-board.png`. Pass when the row count matches a `python3` count of `actions[]` across the 18 `MoM.json` files, which is 135 on this machine, less the skipped ones.
- [ ] Lane 3. Group by owner. Save `lane-3-group-owner.png`. Pass when rows with no owner sit last and the group order is stable across reloads.
- [ ] Lane 4. Click a row. Save `lane-4-jump.png`. Pass when the meeting opens on the minutes tab.
- [ ] Lane 5. Edit a meeting's minutes in the app, then reload the board. Save `lane-5-stale.png`. Pass when that meeting's actions carry the stale marker.
- [ ] Lane 6. Truncate one `MoM.json`. Save `lane-6-skipped.png`. Pass when the board renders and reports one skipped meeting.
- [ ] Lane 7. Regenerate minutes on a meeting already on the board. Save `lane-7-regenerated.png`. Pass when the board shows only the current file's actions.
- [ ] Lane 8. Load a meeting whose `actions` array is empty. Save `lane-8-empty-actions.png`. Pass when it contributes nothing and the board still renders.
- [ ] Lane 9. Render Thai deliverable text with English owner names. Save `lane-9-thai-owner.png`. Pass when both render and sorting is stable.
- [ ] Lane 10. Run `--notes-self-test` and the suite. Save `lane-10-suite.png`. Pass when both exit 0 with a test count above zero.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Milliseconds to build the board over the real store, 18 minutes files and 135 actions, at trunk and head.
- [ ] Probe. Time the read, flatten and render pass five times per side, interleaved.
- [ ] Baseline. Record the trunk time for loading all notes and touching each `sourceText` directory, the only shared work.
- [ ] Rule. Fail when head exceeds 100 ms, an absolute budget since trunk has no board, and fail if any file read happens per keystroke in the board's own search field, which must filter an already built list.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 2, 4 and 5 screenshots into `/tmp/mr-07-review/`.
- [ ] Record a 30 to 60 second video grouping by owner, jumping to a meeting, and the stale marker. Save `/tmp/mr-07-review/board.mp4`.
- [ ] Post the screenshot set and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Default to no network when no endpoint is configured (MR-08)

**Depends on.** None.

The first draft of this plan asked for a **Create from example** button. Measured against the code, that design was unsafe. `Endpoints` reads its file once at process start (`API.swift:39`), so menus could not refresh without a relaunch, and `Provider.configured` at `API.swift:54` is true the moment a non-empty gateway string exists, so a file of placeholders would let the migration at `App.swift:52-57` write the placeholder model ids into the user's preferences. The real defect is smaller and plainer. `App.swift:251-252` defaults post-meeting transcription to the gateway, and `Settings.swift:27-28` always lists it, even when `App.swift:62` has already decided there is no gateway and moved the text provider to OpenAI. A fresh install therefore offers a provider that cannot be used, and the message that explains it, `Endpoints.missingText` at `API.swift:37`, is only reachable as an error.

**Files.**

- [ ] Edit `Settings.swift`, `App.swift` and `README.md`.

**Build.**

- [ ] Default `asrProvider` to local when no gateway is configured, and keep it selectable only when configured.
- [ ] Show `Endpoints.missingText` in Settings when unconfigured, with the path already in that string, and no button that writes a config file.
- [ ] Refuse to adopt a placeholder config. The migration at `App.swift:52-57` stores a model id only when it is non-empty and is not an `endpoints.example.json` placeholder, and stores the gateway text provider only when a base URL was resolved.
- [ ] State the restart requirement in the Settings line, since the config is read once at `API.swift:39`.

**You see.**

- [ ] A fresh machine with no `endpoints.json` opens Settings to a clear one-line instruction and a working local transcription default.
- [ ] A configured machine sees what it sees today, with no new prompt, and a file of placeholders cannot overwrite its model choices.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] A `TestCase` case that a config holding the example placeholders resolves to unconfigured, and that the migration stores nothing when it is unconfigured. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Open Settings with the real `endpoints.json` present, at trunk and head. Save `lane-1-settings-configured-trunk.png` and `lane-1-settings-configured-head.png`. Pass when the configured machine sees no new prompt, the same providers, and the same stored model ids in `defaults read`.
- [ ] Lane 2. Move `endpoints.json` aside and open Settings. Save `lane-2-settings-unconfigured.png`. Pass when the instruction line with the path is visible and the transcription default reads local.
- [ ] Lane 3. With the file still aside, generate minutes on a `/tmp` copy. Save `lane-3-local-default.png`. Pass when no gateway request is attempted and ASR runs locally.
- [ ] Lane 4. Write a file of `endpoints.example.json` placeholders, relaunch, then read the stored preferences. Save `lane-4-placeholder-safe.png`. Pass when no placeholder string was written into any model preference, the failure the button design would have caused.
- [ ] Lane 5. Restore the real file and relaunch. Save `lane-5-restored.png`. Pass when `--api-probe` prints gateway model ids.
- [ ] Lane 6. Save an API key while unconfigured. Save `lane-6-key-stored.png`. Pass when it stores against the gateway account with no error.
- [ ] Lane 7. Follow the README quick start sentence by sentence from the unconfigured state. Save `lane-7-readme-true.png`. Pass when every sentence is true as written, including the restart step.
- [ ] Lane 8. Run `git status --porcelain` after all lanes. Save `lane-8-repo-clean.png`. Pass when the repository gained no file, which keeps machine config out of git.
- [ ] Lane 9. Open the transcription menu with a configured gateway. Save `lane-9-menu-configured.png`. Pass when the gateway choice is present, and with the file aside it is absent while the chosen default still loads.
- [ ] Lane 10. Run `--notes-self-test` and the suite. Save `lane-10-suite.png`. Pass when both exit 0 with a test count above zero.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Milliseconds to open the Settings window, at trunk and head.
- [ ] Probe. Time the open five times per side, interleaved.
- [ ] Baseline. Record the trunk open time first.
- [ ] Rule. Fail above 30 percent over trunk, since the added work is one conditional row and no new I/O.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 1, 2 and 4 screenshots into `/tmp/mr-08-review/`.
- [ ] Record a 30 second video of the unconfigured Settings state. Save `/tmp/mr-08-review/unconfigured.mp4`.
- [ ] Post the screenshot set and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Close the program

- [ ] Every box above is checked with its evidence.
- [ ] `tests/verification-3.3.0.json` holds the operator-run lanes with artefacts and the `MR-01` audit after every merge.
- [ ] The reply to the operator names each merged SHA and each box still open.

## Appendix A. Prototype evidence and measured numbers

- **Ask quality and honesty, the weak one.** No artefact was committed for the first probe, and that is a fair criticism, so `MR-05` replaces it with a committed harness and a score sheet. The first probe sent a ten line synthetic transcript to the configured model and returned three correct answers, three citations present in the source, a not-mentioned reply to an unanswerable budget question, at 1.8, 3.5 and 2.5 s. It does not prove behaviour on a long transcript and it did not know, at the time, that the gateway transcript has no per-second timestamps.
- **Note store, measured over the live 45 records.** 28 rendered rows, 16 recordings holding 33 records, 13 groups sharing one minutes value, 14 sharing one `sourceText`, 5 records holding more than 20 characters of handwritten text, 10 records file-backed and therefore not searchable until opened.
- **Sizes.** Largest note file 176 KB with a 79,016 character inline transcript from an 83.8 minute meeting, and one record holding 134,654 characters from a 138.1 minute meeting. Linear search over 1,065,887 characters measured 5.5 ms.
- **The suite runs nothing.** `python3 -m unittest discover -s tests` prints `Ran 0 tests` and exits 5 at `8846f11`.
- **Actions.** 18 `MoM.json` files, 135 actions, 68 with no target, 64 free text, 3 date-shaped. Zero actions parse out of `note.mom`, which holds text.
- **Pipeline shape.** 180 s chunks at `mom_pipeline.py:108`, no timestamps in the gateway `transcript.txt` at `:136`, one `start` per chunk at `:133`, a 450,000 character cap at `:156`, output written next to the audio at `:280`, and no `--workdir` or `--source-app` flag at `:257-268`.
- **The transcript has no per-second anchors in any path.** All 17 cached transcripts on this machine have a `transcript.txt` with no `[hh:mm:ss]` marker. Anchors live in `transcript.json`, one `start` per 180 s chunk on the gateway path and per segment on the local path, with one local cache measured at 2,184 segments and 134,654 characters.
- **Chunk payloads.** 180 s slices at 64 kbit/s MP3 and 48 kbit/s AAC, about 1.4 MB and 1.1 MB, and live caption batches of 384,000 bytes at 24 kHz mono, which is 8 s.
- **Timing that was previously overstated.** `ffprobe` measured 50 ms here and 154 ms cold or 34 ms warm in the second review, and AppKit builds only visible rows, which is inferred service behaviour rather than a measurement, so the 2.23 s per repaint figure is withdrawn. The design decision stands for a different reason, that the value is known at attach time and has no business being derived per row.

## Appendix B. Alternatives rejected

- **A "Create from example" button in Settings.** It would make a placeholder gateway look configured and let the migration store placeholder model ids, and the config is read once so menus could not refresh anyway. Replaced by `MR-08`.
- **Search across transcripts as a feature.** It already exists at `Notes.swift:259`. What is missing is a read path that follows the file, now part of `MR-03`.
- **A live recording timer.** Already present at `App.swift:11`, `:160` and `:168-171`.
- **An overdue filter on the action board.** 3 date-shaped targets out of 135 actions. Replaced by owner grouping and a stale marker.
- **SQLite or Spotlight index.** A 5.5 ms linear scan at 45 notes. Revisit past roughly ten times this size.
- **Ask across all meetings.** Needs retrieval and a scored retrieval set, otherwise it answers confidently from whatever it fetched. Parked for 3.4 behind `MR-05`.
- **Trimming the transcript to ranges near the question.** It is retrieval without a set, and the whole transcript already fits under the existing cap.
- **Citations that seek to the second.** Impossible while the app renders the unanchored `transcript.txt`. Anchors exist only in `transcript.json`, at 180 s on the gateway path.
- **Speaker labels and talk-time share.** Needs diarisation the gateway may not offer, and moves more voice data to a provider. Unmeasured cost.
- **Calendar.app aware reminders.** A new permission for a detection path that reads window titles today.
- **Weekly digest generation.** The board gives the value from data that already exists, with no model call.
- **Automatic redaction of numbers and ids.** A missed redaction is worse than no claim. Needs a policy and an eval.
- **Shortcuts and App Intents.** Thin while the store still has an identity bug.

## Appendix C. Risks

- **No control skill and no Accessibility for a native AppKit surface.** Lands in every PR, measured as `osascript is not allowed assistive access. (-1728)`. Owners keep pointer lanes to one named sequence and prefer CLI and file assertions. Granting Accessibility to the driving process would collapse most lanes into automation, and that grant is the operator's to make.
- **`MR-03` rewrites a store holding real meeting data.** Owner ships `--dry-run`, an archive with a checksum, a refusal while the app runs, and a merge that never deletes. 5 records hold the operator's own handwriting, which is the loss case that matters.
- **A CI runner on a public repository.** Lands in `MR-02`. No `pull_request_target`, no secrets, and lane 8 asserts no keychain call in the log.
- **`MR-06` sends meeting text to a remote model.** Lands on the budget, breaker and fallback rules from `MR-04`, tested in lane 9, with the local option's honest scope stated rather than oversold, since minutes text always goes to the configured text provider.
- **Endpoint behaviour drifts again.** The content firewall blocked AAC chunk uploads and the mitigation is format dependent, so `MR-04` records blocked counts in the result instead of leaving them invisible.
- **An unfalsifiable gate.** The plan's first draft cited a test runner that runs nothing and pipeline flags that do not exist. Every command in this version was run at `8846f11` or is named as unavailable until the PR that adds it.

## Appendix D. Second opinion round

Claude Code 2.1.332 reviewed this plan at `5f7385b` in read-only mode and filed 24 fact checks and 8 findings. Each was re-verified against the source before anything changed, and the outcome is recorded here.

- **Accepted after my own verification, 15 items.** Duplicates come from `importMinutes` keying on a path hash while the generate flow attaches, so the list dedupe at `Notes.swift:258` masks it rather than fixes it. The suite runs 0 tests and exits 5. `--workdir` and `--source-app` do not exist and output lands next to the audio, which would have polluted the baseline with new notes. Gateway transcripts carry no per-second timestamps, so citations are 180 s windows. The minutes path already sends the whole transcript under a 450,000 character cap. Actions live in `MoM.json`, not `note.mom`, and only 3 of 135 targets are date-shaped. Autosave is debounced. A recording clock already exists. The transcript is re-inlined at `:273-275` and `:361`, and 10 records are already file-backed and unsearchable. `--api-probe` prints ids and fails on the first provider error. No backoff, no breaker and no upload cap on the fallback chain. The CI runner needs macOS 15 for `captureMicrophone`. The tag must name `8846f11`. The `MR-08` button was unsafe.
- **Accepted in part, 2 items.** The 16 ms main-thread budget replaced the row-build ratio, and the `MR-01` perf rule became a pollution guard rather than a wall-time ratio. The suggestion to cut `MR-01` to two manual checks was declined as a PR and kept as `MR-01` with the audit script added, because the migration in `MR-03` needs a committed baseline and an abort condition, not a memory.
- **Rejected, 3 items.** That the harness claims are unverifiable and should be dropped, since they are declared platform skips rather than assertions of fact, and the lane model names what actually runs here. That `MR-03` be split into three PRs, since the identity fix, the read path and the duration field share one migration and splitting them would ship a store with a broken read path in between. That the perf gate for `MR-04` compare wall time on the happy path only, which is why its rule also counts requests server-side.
- **What the review cost, in honesty.** Six claims in the first draft were wrong and one was overstated. All are corrected above rather than quietly edited.

## Appendix E. Links and reading list

- `README.md` and `endpoints.example.json` before any PR that changes provider behaviour, which is `MR-04`, `MR-06` and `MR-08`.
- `mom.schema.json` and one real `MoM.json` before `MR-07`.
- `tests/test_asr_chunk_formats.py` before `MR-04` and `MR-06`, since it already owns the provider and fallback contract.
- `playbooks/feature.md` per PR, and `playbooks/opening-a-pr.md` at the end of each.
- `pstack/skills/how/SKILL.md` for `MR-03` and `MR-05`, where the shape of the data is the decision. skip - `pstack/skills/interrogate/SKILL.md` needs a multi-model panel this harness cannot spawn, so the second opinion in Appendix D stands in for it.
- The decision trail lives in this file's history and in `CHANGELOG.md`.

## Appendix F. Work that is not a PR

- [ ] Rotate the gateway API key pasted into this chat session. It was never committed and the app reads it from the Keychain, so this is hygiene, and only the operator can do it.
- [ ] Ask the endpoint owner which content rule matches multipart audio uploads if the block on AAC chunks recurs. The MP3-first chunk order is the working mitigation, and `MR-04` will finally count the blocked chunks.
- [ ] Fold one real GatewayLiveTranslation run into the `MR-04` lane set. That path changed defaults in 3.2 and has not run live since 3.1, and live captioning uploads a batch per speaker every 8 s at `API.swift:332`.
- [ ] `endpoints.json` and the Keychain item are machine-local and backed up by nothing. A second Mac needs both moved by hand.
- [ ] The public history holds real meeting folder names with UTC timestamps inside `tests/verification-*.json` and `tests/appearance-before-3.1.json`. No content or key, only when recordings happened. Scrubbing it needs a force-push on a public branch, which is the operator's call.
