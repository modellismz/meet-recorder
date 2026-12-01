# Meet Recorder 3.3 plan

Meet Recorder 3.2 records, transcribes and generates minutes. It cannot yet answer "how long was it", "who owes what across all meetings", or "what did we say about the SLA". This program closes those three gaps for the person who runs the recorder every day, and it pays down the storage duplication that makes those features expensive to build on. The rule the program enforces is that no feature ships on a model call unless measured answer quality on a fixture set backs it, and no feature reads audio at paint time.

PR ids in order. `MR-01` verification closure, `MR-02` store shape, `MR-03` meeting length in the UI, `MR-04` search across everything, `MR-05` ask this meeting, `MR-06` action items board, `MR-07` CI and release hygiene, `MR-08` gateway first-run guidance.

## How to read this

One box is one unit of work. Every box names the evidence that checks it. A nested box is a sub-step of the box above it. Check a box only when its evidence exists, a file, a log line, a screenshot, a test run, or a SHA. The body is a how-to. The appendices explain and record.

The program runs `playbooks/feature.md` per PR, one PR per working session tick, on the operator's explicit go. The operator merges every PR by hand from `gh pr diff`, so nothing auto-merges. `MR-01` is the operator's own item and produces no code.

Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

Two departures from the standard shape are declared up front, both forced by this platform and both recorded in Appendix C.

- skip - no subagent tool exists in this harness, which exposes only read, bash, edit and write. The Explore step and the swarm fan-out run inline, and the ten live lanes run on this Mac instead of on lane VMs.
- skip - no control skill exists for a native AppKit app, and Accessibility is refused for this process (`osascript is not allowed assistive access. (-1728)`, measured). Every live lane below names its own driver, which is a `MeetRecorder` CLI flag, a file assertion against the note store, or one named pointer sequence the operator performs.

## Program checklist

### Arm the program

- [ ] State this plan and the two platform departures to the operator, then stop. Start execution only on the operator's explicit go.
- [ ] Read these from trunk at program start, and re-read at every tick.
  - [ ] `git show origin/main:README.md`, since every PR here changes what that file promises a reader.
  - [ ] `git show origin/main:endpoints.example.json`, which `MR-02`, `MR-05` and `MR-08` all touch.
  - [ ] `git show origin/main:mom.schema.json`, the contract `MR-06` reads.
  - [ ] The execution playbook for every PR here, read from the pstack skill store at `~/.agents/skills/pstack/poteto-mode/playbooks/feature.md`.
- [ ] The audit tick would normally be armed as `/loop 1h` with the tick prompt below. skip - no scheduler tool exists in this harness, so the tick fires when the operator prompts instead.
- [ ] Tick prompt, used verbatim on each tick. "Re-read the execution playbook from trunk. Audit the operation against it and fix drift in this tick. Probe every active lane and judge progress by side effects only. Then post a short status message to the operator in chat only when the audit found a tracked change that no earlier status message reported, such as a PR opened, a code-ready head, a verdict, a merge, or a blocker cleared. Name every such change and nothing else. If the audit found none, end the turn with no reply text."
- [ ] On the operator's hold or stand-down, stop editing and leave every branch untouched.

### Spawn owners

- [ ] One owner per PR, holding the whole lifecycle from branch to merge-ready report. skip - there is nothing to spawn, since the owner is this assistant and no subagent tool exists here.
- [ ] Follow this dependency graph. Start dependent work only after its parent merges.
  - [ ] `MR-01`, `MR-02`, `MR-07` and `MR-08` are independent and first. All four branch from `main`.
  - [ ] `MR-03`, `MR-04`, `MR-05` and `MR-06` all come after `MR-02`, because `MR-02` decides where the transcript and the duration live.
  - [ ] `MR-06` after `MR-03`. Both touch the note list, and `MR-06` counts an action once per meeting, which is only true after `MR-02` groups regenerations under one meeting.
- [ ] Hold the file boundaries.
  - `MR-02` owns the store code in `Notes.swift`, meaning `NotesStore` and `MeetingNote`.
  - `MR-03` and `MR-06` own the note list and detail view in `Notes.swift`, so `MR-06` starts only after `MR-03` merges.
  - `MR-05` owns the new inspector tab in `Notes.swift` plus `remote_api.py`.
  - `MR-07` touches only `.github/` and `tests/`.
  - `MR-08` touches only `Settings.swift`, `App.swift` and `README.md`.
- [ ] Hold the review gate. `MR-02`, `MR-03`, `MR-04`, `MR-05`, `MR-06` and `MR-08` change an interaction, so they wait for the operator's review in chat with screenshots before merge.

### PR mechanics, for every PR

- [ ] Resolve the forge once. `command -v origin` fails on this machine, measured, so every PR operation uses `gh --repo modellismz/meet-recorder`.
- [ ] Open the PR ready, never draft, per **Opening a PR**, with `gh pr create --base main`.
- [ ] Run the repo's checks once before the PR-facing push, with the typecheck the plan already proved runs clean, since `build.sh:14` concatenates before compiling and separate files will not typecheck on their own. `mkdir -p /tmp/mr-typecheck && cat Main.swift App.swift Notes.swift API.swift MeetingDetection.swift Settings.swift Theme.swift DocumentFormatter.swift Startup.swift > /tmp/mr-typecheck/main.swift && xcrun swiftc -typecheck -sdk "$(xcrun --show-sdk-path --sdk macosx)" -swift-version 5 -target arm64-apple-macosx15.0 /tmp/mr-typecheck/main.swift`. Then `python3 -m unittest discover -s tests`, then `zsh build.sh`. Push with hooks on.
- [ ] Run `/deslop` before each commit and `/no-comments` before review.
- [ ] Triage every Bugbot and security-reviewer comment. skip - `gh` shows neither reviewer enabled on this repository, so re-check only if that changes.
- [ ] Rebase onto current trunk before the code-ready report. Rebase again only at merge prep, on a `git merge-tree` conflict with trunk, or on a CI failure that comes from a change on trunk.

### Verdict and merge, for every PR

- [ ] One verification pass at the code-ready head against that PR's own live and perf lanes, plus one audit read of the diff that distrusts the PR body. skip - the ten-lane swarm fan-out needs subagents and lane VMs that this harness lacks, so the lanes run serially on this Mac and the audit is a second read by the same agent rather than a second model.
- [ ] Clean only when every lane is `PASS`. A defect a lane filed as a note goes back to the owner before merge. A new head gets a fresh verdict.
- [ ] The operator squash-merges with `gh pr merge --squash` after reading the diff.

### Boot recipe, for the live lanes

There is no lane VM and no control skill, so every live lane runs on this Mac at the PR head and names its driver.

- [ ] `git fetch origin && git checkout <head SHA>` in the repository working copy on this Mac.
- [ ] `zsh build.sh`, then `codesign -dv "Meet Recorder.app"` must print `Identifier=local.thaisight.meetrecorder`.
- [ ] Quit the running app, launch the freshly built one, and drive it through the named driver for that lane. `Contents/MacOS/MeetRecorder <flag>` for CLI lanes, a `python3` assertion over the note store for state lanes, and one named pointer sequence for pointer lanes.
- [ ] Save every screenshot to `/tmp/mr-<pr-id>/lane-<n>-<slug>.png` and return the paths with the report. A CLI or file-assertion lane saves a screen capture of its own command output under the same path.

## Close the 3.2 verification debt (MR-01)

**Depends on.** None.

**Files.**

- [ ] Create `tests/verification-3.3.0.json`.
- [ ] Edit `CHANGELOG.md` only if a manual lane finds a defect worth a fix.

**Build.**

- [ ] No product code. Take the three items `tests/verification-3.2.0.json` lists under `pending`, run each as a named lane, and record a timestamp plus the artifact path that proves it.

**You see.**

- [ ] `tests/verification-3.3.0.json` reports a real Bluetooth recording, a real GUI click on Generate MoM, and the count of ASR chunks the endpoint blocked during that run.
- [ ] The workspace shows one new meeting whose header carries the length you just recorded.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] No behaviour ships, so assert the artefact instead. Run `python3 -c "import json;d=json.load(open('tests/verification-3.3.0.json'));assert all(k in d for k in ['recorded','generateMoMClicked','asrBlockedChunks'])"` and require exit 0.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe, with the operator's hands on the pointer lanes.

- [ ] Lane 1. Regression lane against trunk. Operator records 60 seconds on the Bluetooth microphone and hits Stop and Save at trunk and at head. trunk is 3.2.0 and already has this, so compare directly. Save `lane-1-record-trunk.png` and `lane-1-record-head.png`. Pass when both sides produce `meeting.m4a` plus `recording.json` and neither leaves the app without a menu bar item.
- [ ] Lane 2. Operator opens the newest meeting and clicks Generate MoM once. Save `lane-2-generate-click.png`. Pass when the status line names the gateway provider and the JSON view renders.
- [ ] Lane 3. Read the `MoM.json` that lane 2 produced. Save `lane-3-engine.png`. Pass when `engine` names the gateway model and the string `fell back to openai` is absent.
- [ ] Lane 4. Assert the transcript cache state the next PR builds on. Save `lane-4-cache.png`. Pass when every chunk under `Meeting-*/Minutes/.transcripts/*/` has a `transcript.txt` and a sibling sidecar JSON.
- [ ] Lane 5. Operator generates on a recording whose chunks the endpoint blocks. Save `lane-5-aac-retry.png`. Pass when the blocked chunk is retried as MP3 and the run finishes, or when zero chunks were blocked and the log reports the blocked count.
- [ ] Lane 6. Operator cuts the network and clicks Generate MoM. Save `lane-6-offline-fallback.png`. Pass when the status line says the minutes fell back to OpenAI, or says the gateway was unreachable and no key is configured, and the app stays responsive.
- [ ] Lane 7. Operator sets transcription to On this Mac and generates with the gateway key emptied. Save `lane-7-local-only.png`. Pass when generation still completes, which proves nothing remote was needed.
- [ ] Lane 8. Assert the duplicate note records. Save `lane-8-duplicates.png`. Pass when the run lists exactly the ids that share one `audio` value, to hand to `MR-02` as migration input.
- [ ] Lane 9. Operator relaunches the app. Save `lane-9-relaunch.png`. Pass when the menu bar icon returns and the last opened meeting reopens.
- [ ] Lane 10. Run `--self-test`, `--notes-self-test`, `--format-self-test`, `--detection-self-test` and `--api-probe`. Save `lane-10-cli-suite.png`. Pass when all five exit 0 and the probe prints a model count.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Wall seconds for a full Generate MoM on one known recording, at trunk and at head.
- [ ] Probe. `python3 mom_pipeline.py --audio <the same 49 minute recording> --workdir /tmp/mr-01-perf --source-app Meeting`, run trunk and head interleaved, twice each.
- [ ] Baseline. Record the trunk median first, on the same file the 3.2 run used with 17 chunks, so both sides measure one input.
- [ ] Rule. Head within 10 percent of the trunk median. Fail above that, since this PR adds no work and any drift must be understood before anything is built on it.

**Review gate.** None. `MR-01` is not review-gated.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## One meeting, one source of truth (MR-02)

**Depends on.** `MR-01`, so the current behaviour is captured before the shape changes.

This is the subtraction PR, and three measured facts drive it. 45 note JSONs hold 1,065,887 characters of transcript, and the largest single note file is 177 KB, of which 79,016 characters are a copy of a transcript that already exists on disk as `transcriptFile`, because `Notes.swift:360` writes both. Autosave rewrites the whole file, so a long meeting pays for that copy on every keystroke; the duplicated bytes are measured and the stall is an inference. Three note records resolve to one recording, and the list shows each regeneration as its own meeting. Run `scripts/backfill-note-shape.py --dry-run` to print the ids on this machine. `MeetingNote` has no duration, and probing audio costs 50 ms per file, which is 2.23 s to repaint a 45 row list.

**Files.**

- [ ] Edit `Notes.swift`, in `MeetingNote` and `NotesStore`.
- [ ] Create `scripts/backfill-note-shape.py`.
- [ ] Create `tests/test_note_shape.py`.

**Build.**

- [ ] Add `audioDuration` and `audioStart` to `MeetingNote`, set once when a recording is attached, beside where `transcriptFile` is set today at `Notes.swift:79`. Nothing probes audio at paint time.
- [ ] Make `transcriptFile` the single source of transcript text. Keep inline `transcript` only when no file backs it, which is the fallback `Notes.swift:370` already handles.
- [ ] Group notes by source recording, so a note whose `audio` equals another note's `audio` is a regeneration rather than a meeting, and the newest one is what the list shows. Put the rule in one `NotesStore` method so the list, the search and the actions board read the same answer.
- [ ] Add `scripts/backfill-note-shape.py` with `--dry-run`. It fills duration and start on existing notes, drops redundant inline transcripts, and collapses duplicate-source records to one. Running it twice must be a no-op.

**You see.**

- [ ] The list shows one row for the meeting that was showing three instead of three.
- [ ] `ls -lS` over the Notes directory prints a largest file under 100 KB where it printed 177 KB before.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] `tests/test_note_shape.py` gains four cases, backfill idempotent on a copied fixture directory, a note with no `transcriptFile` keeps its inline text, two notes sharing one `audio` collapse to the newest, and a note with no audio is never collapsed. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Operator clicks through every meeting in the workspace at trunk and at head. trunk has no grouping, so record that fact and gate the end state instead, which is that every real meeting is reachable in one click at head and none vanished. Save `lane-1-list-trunk.png` and `lane-1-list-head.png`. Pass when the head list contains one row per recording that trunk listed as multiple, with no meeting lost.
- [ ] Lane 2. Run `scripts/backfill-note-shape.py --dry-run` against a copy of the real Notes directory. Save `lane-2-dry-run.png`. Pass when the listed duplicate ids are non-empty and each id shares its `audio` value with another note.
- [ ] Lane 3. Run the backfill twice on that copy. Save `lane-3-idempotent.png`. Pass when the second run reports zero changes.
- [ ] Lane 4. Assert the field shape after backfill. Save `lane-4-shape.png`. Pass when every note with `transcriptFile` has an empty inline `transcript`, and every note without one still renders its transcript tab.
- [ ] Lane 5. Operator opens a collapsed meeting and switches to the older generation. Save `lane-5-generations.png`. Pass when the older minutes are still readable.
- [ ] Lane 6. Operator types one character into the body of a meeting holding a 79,000 character transcript. Save `lane-6-autosave.png`. Pass when the editor does not stall and the text persists after relaunch.
- [ ] Lane 7. Run `MeetRecorder --notes-self-test`. Save `lane-7-notes-self-test.png`. Pass when it exits 0.
- [ ] Lane 8. Delete a test meeting, then assert the disk. Save `lane-8-delete-safety.png`. Pass when `meeting.m4a` and `Minutes/` are untouched, because deletion must never reach into audio.
- [ ] Lane 9. Operator moves one `Meeting-*` folder elsewhere and reopens the app. Save `lane-9-missing-media.png`. Pass when the meeting still lists, marked missing, and the app does not rewrite the note.
- [ ] Lane 10. Run `python3 mom_pipeline.py --audio <fixture> --workdir /tmp/mr-02 --source-app Meeting` on offline fixtures. Save `lane-10-pipeline.png`. Pass when it exits 0 with a schema-valid `MoM.json`.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Bytes written per autosave of the largest note, and milliseconds to load all 45 notes, at trunk and head.
- [ ] Probe. A script that loads every note, mutates `body`, saves, and reports bytes and elapsed per write, interleaved trunk and head.
- [ ] Baseline. Record the trunk numbers first, and note that the largest trunk note is 177 KB by `ls -lS`.
- [ ] Rule. Head writes under 100 KB for that note and loads all notes within 20 percent of trunk. Fail above either. Both sides run the same scenario, so the ratio is valid.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 1 and lane 6 screenshot pair into `/tmp/mr-02-review/`.
- [ ] Record a 30 to 60 second video of clicking through the collapsed list. Save `/tmp/mr-02-review/list.mp4`.
- [ ] Post the screenshots and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges, then runs `scripts/backfill-note-shape.py` for real rather than dry run.

## Show how long every meeting was (MR-03)

**Depends on.** `MR-02`, which puts `audioDuration` and `audioStart` on the note.

**Files.**

- [ ] Edit `Notes.swift`.

**Build.**

- [ ] Add a `durationText` formatter on `MeetingNote` that renders `49 min`, `8 min 12 s` under ten minutes, and `3 h 4 min`, reading only the stored value.
- [ ] The meeting header shows start time and duration together, so `Tue 2 Dec, 02:31, 49 min` answers how long the meeting ran without opening the audio.
- [ ] Add a live elapsed ticker to the recording UI. Nothing renders one today, so `Recorder` in `Main.swift:120` needs to publish the instant it started and the workspace needs a one second timer to read it, then freeze that value at Stop and Save.

**You see.**

- [ ] Every list row carries a duration, and the open meeting's header reads `49 min`.
- [ ] A meeting whose audio was moved shows `length unavailable` rather than a wrong number.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Assert the formatter in `--notes-self-test` over nil, 0, 59 s, 60 s, 8 min 12 s, 49 min and 3 h 4 min, and add the same expectations to `tests/test_audio_formats.py` where the duration helpers live. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Operator screenshots the note list at trunk and head. trunk shows no duration, so record that fact and gate both the added duration and the untouched behaviour, which is title, date and selection still working. Save `lane-1-duration-trunk.png` and `lane-1-duration-head.png`. Pass when durations appear at head and the list still selects and opens meetings identically.
- [ ] Lane 2. Operator compares the shown duration against `ffprobe -show_entries format=duration` for the same file. Save `lane-2-accurate.png`. Pass when the two agree within one second.
- [ ] Lane 3. Load a note with `audioDuration` null. Save `lane-3-unknown.png`. Pass when the row reads `length unavailable` and no crash report appears.
- [ ] Lane 4. Operator records and watches the live counter. Save `lane-4-live-tick.png`. Pass when it advances once per second and freezes at Stop and Save with the saved value.
- [ ] Lane 5. Run a timing script that opens the workspace twice over 45 notes. Save `lane-5-repaint.png`. Pass when the second open is not more than 150 ms slower than the first.
- [ ] Lane 6. Operator scrolls a 45 row list. Save `lane-6-scroll.png`. Pass when scrolling shows no hitch.
- [ ] Lane 7. Operator opens a handwritten meeting with no audio. Save `lane-7-no-audio.png`. Pass when the header shows the created date and no duration.
- [ ] Lane 8. Operator runs the app with a Thai system locale. Save `lane-8-locale.png`. Pass when the duration digits stay intact and surrounding Thai text is undamaged.
- [ ] Lane 9. Run `--format-self-test` and `--notes-self-test`. Save `lane-9-cli.png`. Pass when both exit 0.
- [ ] Lane 10. Run `grep -n "ffprobe\|AVAsset" Notes.swift` and read the surrounding method. Save `lane-10-no-probe.png`. Pass when no probe call sits in the row drawing path.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Milliseconds to build 45 list rows, at trunk and head.
- [ ] Probe. A timing harness around the row build for all 45 notes, five runs per side, interleaved.
- [ ] Baseline. Record the trunk row-build time first.
- [ ] Rule. Head within 20 percent of trunk and under 150 ms absolute for 45 rows. The absolute budget exists because the failure mode is probing audio per row, measured at 50 ms per file, which would land 45 rows at 2.23 s.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 1 and lane 4 screenshot pair into `/tmp/mr-03-review/`.
- [ ] Record a 30 to 60 second video of the list plus the live counter. Save `/tmp/mr-03-review/duration.mp4`.
- [ ] Post the screenshots and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Search across transcripts and minutes (MR-04)

**Depends on.** `MR-02`, which decides where transcript text lives.

A scan is already cheap here. On the live corpus of 45 notes and 1,065,887 characters, a case-insensitive substring scan measured 5.5 ms. The search box matches titles only today, so this PR widens it and buys no database.

**Files.**

- [ ] Edit `Notes.swift`.
- [ ] Create `tests/test_search_scope.py`.

**Build.**

- [ ] One `searchableText(note)` accessor in the store, covering the title, the handwritten body, the minutes JSON fields, and the transcript through the file reference `MR-02` established. One owner for the read path keeps search and the ask panel from diverging.
- [ ] The filter matches that text, ranks title hits above body hits above transcript hits, and labels which field matched on the row.

**You see.**

- [ ] Typing `SLA` finds the meeting where the SLA was agreed, from the transcript, with the match labelled.
- [ ] Clearing the box restores the full list with the previous selection intact.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] `tests/test_search_scope.py` over a fixture directory, covering transcript-only hit, decision-only hit, title outranking transcript, a Thai query matching Thai text, and an empty query returning everything. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Operator types the same three queries at trunk and head. trunk matches titles only, so record that fact and gate that title matching still works at head alongside the new transcript hits. Save `lane-1-search-trunk.png` and `lane-1-search-head.png`. Pass when every trunk hit is still a head hit and transcript hits appear additionally.
- [ ] Lane 2. Operator queries a phrase that exists only in a transcript. Save `lane-2-transcript-hit.png`. Pass when that meeting is listed and labelled as a transcript match.
- [ ] Lane 3. Operator queries a term present only in a minute's `open_questions` array. Save `lane-3-open-question.png`. Pass when it is listed and labelled.
- [ ] Lane 4. Operator queries a Thai term. Save `lane-4-thai.png`. Pass when it matches with no case folding damage.
- [ ] Lane 5. Operator types and deletes one character per 100 ms for three seconds. Save `lane-5-typing.png`. Pass when the list never shows a stale result and typing latency stays imperceptible.
- [ ] Lane 6. Assert search follows the externalised transcript. Save `lane-6-file-backed.png`. Pass when a meeting whose text lives only in `transcriptFile` still matches.
- [ ] Lane 7. Operator searches while a Generate MoM runs on that meeting. Save `lane-7-fresh-index.png`. Pass when the new minutes become searchable without a relaunch.
- [ ] Lane 8. Operator searches for text held by a meeting whose recording was moved. Save `lane-8-missing-media.png`. Pass when it is listed and marked missing.
- [ ] Lane 9. Operator clears the field. Save `lane-9-clear.png`. Pass when the list and the selection return to the pre-search state.
- [ ] Lane 10. Run `MeetRecorder --notes-self-test`. Save `lane-10-cli.png`. Pass when it exits 0.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Milliseconds per filter pass over the real 45 note corpus, at trunk and head.
- [ ] Probe. A script that loads the store and runs one filter per query across ten queries, three rounds, interleaved trunk and head.
- [ ] Baseline. Record the trunk number first. The equivalent scan measured 5.5 ms over 1,065,887 characters.
- [ ] Rule. Head under 120 ms per keystroke-triggered pass, failing above 250 ms. trunk has no transcript search, so that is an absolute budget for the added work, and the ratio applies only to the title path both sides share.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 1, 2 and 5 screenshots into `/tmp/mr-04-review/`.
- [ ] Record a 30 to 60 second video typing a query and opening a transcript hit. Save `/tmp/mr-04-review/search.mp4`.
- [ ] Post the screenshots and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Ask this meeting (MR-05)

**Depends on.** `MR-02`.

An inspector tab with a question box for the open meeting. The model receives the transcript and the minutes JSON, answers in the language of the question, and cites the timestamp range each claim came from. Prototype evidence, from a throwaway script in this session against a synthetic meeting, is three correct answers, three citations that all exist in the source, a deliberately unanswerable budget question returned as not mentioned rather than invented, and latencies of 1.8, 3.5 and 2.5 seconds. Appendix A records what that prototype does not prove.

**Files.**

- [ ] Edit `Notes.swift` for the new inspector tab.
- [ ] Edit `remote_api.py` for a chat helper that takes a transcript and a question.
- [ ] Create `tests/test_ask_meeting.py`.

**Build.**

- [ ] A context builder that assembles the transcript plus the compact minutes JSON, and never sends more than one request's worth of text, trimming to the chunks whose timestamp ranges bracket the question. The 49 minute meeting measured 79,016 transcript characters, which will not fit naive.
- [ ] The system prompt is the one the prototype validated, unchanged in its two hard rules, which are cite a range and say not mentioned.
- [ ] Each citation in an answer renders as a clickable range that seeks the audio player to that offset.
- [ ] The call reuses the provider and fallback rules of minutes, so a gateway outage reaches OpenAI only where minutes already would, and the local Whisper preference still means no text leaves the Mac.

**You see.**

- [ ] Asking who owes the dashboard returns the owner and the deadline with a `00:00:00` link that jumps the player there.
- [ ] Asking about something never discussed returns a not-mentioned answer rather than a plausible number.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] `tests/test_ask_meeting.py` against recorded fixture responses, covering the context builder trimming to the bracketing ranges and never exceeding the byte budget, every citation existing in the source, an uncited reply rendering without a link, and the ask path honouring the provider and fallback rules already tested for minutes. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe, against synthetic meetings only.

- [ ] Lane 1. Regression lane against trunk. Operator opens the inspector at trunk and head. trunk has no ask tab, so record that fact and gate that the existing inspector tabs still render at head with the new one beside them. Save `lane-1-tabs-trunk.png` and `lane-1-tabs-head.png`. Pass when every pre-existing tab behaves as it did and the ask tab is present.
- [ ] Lane 2. Operator asks the owner question on the synthetic fixture meeting. Save `lane-2-owner.png`. Pass when the answer names the owner and the deadline and cites a range present in the transcript.
- [ ] Lane 3. Operator asks about a topic the transcript never mentions. Save `lane-3-absent.png`. Pass when the answer says it was not mentioned and invents no figure.
- [ ] Lane 4. Run the fixture question set five times and assert every citation resolves. Save `lane-4-citation-validity.png`. Pass when citation validity is 100 percent across all five runs.
- [ ] Lane 5. Operator clicks a citation on the 49 minute meeting. Save `lane-5-seek.png`. Pass when the player seeks to within two seconds of the cited offset.
- [ ] Lane 6. Operator asks on a meeting with minutes not yet generated. Save `lane-6-transcript-only.png`. Pass when the answer still works from the transcript and the panel offers to generate minutes.
- [ ] Lane 7. Operator asks on a meeting with neither transcript nor minutes. Save `lane-7-empty.png`. Pass when the panel explains what is missing instead of answering.
- [ ] Lane 8. Operator asks with the network cut. Save `lane-8-offline.png`. Pass when the error names the unreachable provider and offers retry, and the panel never hangs.
- [ ] Lane 9. Operator asks with `endpoints.json` absent. Save `lane-9-unconfigured.png`. Pass when the ask panel is hidden or explains the configuration path, and nothing is sent to a provider the user never configured.
- [ ] Lane 10. Read the logged request for the fixture question. Save `lane-10-budget.png`. Pass when the request fits the byte budget and the kept ranges still contain the sentence that answers it.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Seconds from question to answer on the 49 minute fixture. trunk has no ask path, so this names the added work and the end state the operator waits for rather than a ratio.
- [ ] Probe. Five questions against the fixture, interleaved with the `MR-04` probe so both measure the same machine load.
- [ ] Baseline. No trunk number exists. The prototype measured 1.8, 3.5 and 2.5 seconds on a 1,200 character transcript, which is context, not a baseline for a 79,016 character transcript.
- [ ] Rule. Fail when p50 total answer time exceeds 8 seconds on the full fixture, or any single answer exceeds 20 seconds. Also fail when citation validity on the fixture set drops below 100 percent, because a slow correct answer beats a fast invented one.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 2, 3 and 5 screenshots into `/tmp/mr-05-review/`.
- [ ] Record a 30 to 60 second video asking one question and clicking one citation. Save `/tmp/mr-05-review/ask.mp4`.
- [ ] Post the screenshots and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Action items across every meeting (MR-06)

**Depends on.** `MR-02` for one meeting per source recording, and `MR-03` for the list surface.

`mom.schema.json` already carries `actions[]` with `owner`, `deliverable`, `target`, `status` and `evidence`, and the 3.2 run on a real recording produced six of them. Nothing in the app reads them across meetings today.

**Files.**

- [ ] Edit `Notes.swift`.
- [ ] Create `tests/test_action_board.py`.

**Build.**

- [ ] An actions view that flattens `actions[]` across the store, one entry per meeting, each row reading owner, deliverable, target date and a status chip for `agreed`, `proposed` or `confirm`, with the meeting title as a link. The 3.2 run on a real recording produced six of these.
- [ ] Group by owner, and add a filter for items whose target date has already passed.

**You see.**

- [ ] A list of everything you owe, each with the meeting the promise came from.
- [ ] A `confirm` chip on the escalation deadline the minutes flagged as undecided.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] `tests/test_action_board.py` over fixtures, covering a missing `owner` rendering as unassigned, a meeting with no minutes contributing nothing, two generations of one meeting contributing once, a past `target` sorting first, and a malformed `actions` entry being skipped rather than dropping the board. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Operator opens the workspace at trunk and head. trunk has no board, so record that fact and gate that the note list and inspector are unchanged at head. Save `lane-1-board-trunk.png` and `lane-1-board-head.png`. Pass when the pre-existing surfaces are pixel-familiar and the board is additive.
- [ ] Lane 2. Operator opens the board. Save `lane-2-actions.png`. Pass when the meeting that has six actions in its minutes shows all six with the owners the minutes named.
- [ ] Lane 3. Compare board rows against the store. Save `lane-3-count.png`. Pass when the row count equals the `actions[]` count across the store minus the duplicates `MR-02` collapsed.
- [ ] Lane 4. Operator filters to overdue. Save `lane-4-overdue.png`. Pass when an action whose target date passed is listed and one dated next week is not.
- [ ] Lane 5. Operator clicks a row. Save `lane-5-jump.png`. Pass when the meeting opens on the minutes tab.
- [ ] Lane 6. Operator regenerates minutes on a meeting already on the board. Save `lane-6-regenerated.png`. Pass when the board shows the new generation only.
- [ ] Lane 7. Load a meeting whose minutes hold an empty `actions` array. Save `lane-7-empty-actions.png`. Pass when it contributes nothing and the board still renders.
- [ ] Lane 8. Load a note whose minutes JSON is truncated. Save `lane-8-invalid-json.png`. Pass when the board skips it and shows a count of skipped meetings rather than failing silently.
- [ ] Lane 9. Load Thai deliverable text with an English owner name. Save `lane-9-thai-owner.png`. Pass when both render and the sort order stays stable across reloads.
- [ ] Lane 10. Run `MeetRecorder --self-test`. Save `lane-10-cli.png`. Pass when it exits 0.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Milliseconds to build the board over all 45 notes, at trunk and head.
- [ ] Probe. Time the flatten-and-render pass five times per side, interleaved.
- [ ] Baseline. Record the trunk time for loading all notes, which is the only work the two sides share.
- [ ] Rule. Head builds the board under 100 ms for the current corpus, an absolute budget because trunk has no board. Fail above 300 ms, where a synchronous build on the main thread becomes visible.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 2, 4 and 5 screenshots into `/tmp/mr-06-review/`.
- [ ] Record a 30 to 60 second video filtering to overdue and jumping to a meeting. Save `/tmp/mr-06-review/board.mp4`.
- [ ] Post the screenshots and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Continuous build and release hygiene (MR-07)

**Depends on.** None.

The repository is public with one commit, no CI and no tag, so a visitor cannot tell 3.2.0 from an unreleased tree and nothing checks that a pull request compiles. The signing identity is a login keychain item on this Mac, so CI may compile and test but must never sign or distribute.

**Files.**

- [ ] Create `.github/workflows/ci.yml`.
- [ ] Create `tests/README.md`.
- [ ] Edit `README.md`.

**Build.**

- [ ] A macOS runner job that runs `swiftc -typecheck` across the Swift sources with the SDK path from `xcrun`, then `python3 -m unittest discover -s tests`, on every pull request and on `main`.
- [ ] The job never runs `build.sh` end to end and never calls `security`, so no keychain or signing material enters CI.
- [ ] Tag `v3.2.0` on the current `main`, and document that releases are tags plus a locally signed build.

**You see.**

- [ ] A green check on every pull request.
- [ ] `git tag --list` shows `v3.2.0`, and the README release section says where the signed app lives and why CI does not produce it.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] The workflow is the artefact, so assert it stays off the keychain. Run `grep -c "security\|codesign" .github/workflows/ci.yml` and require `0`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run from this Mac against the real Actions runs.

- [ ] Lane 1. Regression lane against trunk. trunk has no workflow, so record that fact and gate that the local `zsh build.sh` path is unchanged at head. Save `lane-1-local-build.png`. Pass when the locally built app still satisfies its Designated Requirement.
- [ ] Lane 2. Run `gh run list`. Save `lane-2-run-green.png`. Pass when the head run is complete and green.
- [ ] Lane 3. Push an intentionally failing test on a throwaway commit. Save `lane-3-run-red.png`. Pass when the run turns red and the log names the failing test.
- [ ] Lane 4. Grep the downloaded log for keychain access. Save `lane-4-no-keychain.png`. Pass when no keychain call appears in a green run.
- [ ] Lane 5. Read the log for the Swift step. Save `lane-5-typecheck-ran.png`. Pass when the typecheck step actually ran rather than skipping on a missing SDK.
- [ ] Lane 6. Run `gh run view --log` and count tests. Save `lane-6-test-parity.png`. Pass when the CI test count matches the local count.
- [ ] Lane 7. Run `git tag --list` and `git show v3.2.0 --stat`. Save `lane-7-tag.png`. Pass when the tag points at the 3.2.0 commit.
- [ ] Lane 8. Operator follows the README quick start from a fresh clone with no `endpoints.json`. Save `lane-8-readme-follow.png`. Pass when every step is true as written.
- [ ] Lane 9. Read the workflow file. Save `lane-9-trigger-safety.png`. Pass when it declares a macOS runner and avoids `pull_request_target`, the risky trigger on a public repository.
- [ ] Lane 10. Open a scratch pull request. Save `lane-10-checks-appear.png`. Pass when checks appear with no manual approval.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. CI wall time in seconds. trunk has no CI, so there is no ratio to claim and the budget is absolute.
- [ ] Probe. Three consecutive runs at the head.
- [ ] Baseline. None exists on trunk, so record the three head numbers as the baseline for later drift.
- [ ] Rule. Fail above a 6 minute median, which is long enough that an agent starts ignoring the check and short enough to catch a runner that installed a full Python environment by mistake.

**Review gate.** None. `MR-07` is not review-gated.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges, then pushes the tag.

## Tell a fresh install how to configure the gateway (MR-08)

**Depends on.** None.

Since 3.2 the gateway URL and model ids live in `endpoints.json`, which is deliberately not committed, so a fresh clone starts with no gateway and no hint inside the app while the instructions sit only in `README.md`. Measured behaviour with the file absent is that the gateway provider hides from both menus and the minutes path returns a configuration message naming the path.

**Files.**

- [ ] Edit `Settings.swift`, `App.swift` and `README.md`.

**Build.**

- [ ] When the gateway is unconfigured, the API key row explains it in one line and offers a **Create from example** action that copies `endpoints.example.json` to the application support path and reopens the menus. It writes placeholders only, never real values.
- [ ] The same state shows on the transcription row, so the user is never offered a model list that came from nowhere.

**You see.**

- [ ] A fresh clone with no `endpoints.json` shows in Settings what to do next, plus a button that writes the file.
- [ ] A machine that already has the file sees exactly what it sees today, with no new prompt.

**Verify, unit.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Extend `tests/test_asr_chunk_formats.py` with the case that `endpoints.example.json` parses and that an unconfigured gateway raises the configuration error naming the application support path. Run `python3 -m unittest discover -s tests`.

**Verify, live.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked. Ten lanes on `grok-4.7-xhigh-fast` at the PR head, run serially on this Mac per the boot recipe.

- [ ] Lane 1. Regression lane against trunk. Operator opens Settings with `endpoints.json` present, at trunk and head. Save `lane-1-settings-configured-trunk.png` and `lane-1-settings-configured-head.png`. Pass when the configured machine sees no new prompt and every menu is unchanged.
- [ ] Lane 2. Operator opens Settings with `endpoints.json` moved aside. Save `lane-2-settings-unconfigured.png`. Pass when the row shows the one line explanation and the button.
- [ ] Lane 3. Operator clicks the button, then inspect the file. Save `lane-3-file-written.png`. Pass when it exists at the application support path, parses, and holds the placeholder host rather than a real one.
- [ ] Lane 4. Operator opens the model menus with the placeholders in place. Save `lane-4-placeholder-state.png`. Pass when the gateway menus stay unavailable and explain that the URL is still a placeholder, rather than failing silently.
- [ ] Lane 5. Operator clicks the button twice against a real config. Save `lane-5-no-overwrite.png`. Pass when nothing is overwritten.
- [ ] Lane 6. Operator restores the real `endpoints.json`. Save `lane-6-live-probe.png`. Pass when `--api-probe` lists live models without a relaunch.
- [ ] Lane 7. Operator saves an API key while the gateway is unconfigured. Save `lane-7-key-stored.png`. Pass when the credential stores against the gateway account with no error.
- [ ] Lane 8. Operator follows the README quick start sentence by sentence from the fresh state. Save `lane-8-readme-true.png`. Pass when it is still true as written.
- [ ] Lane 9. Run `git status --porcelain` after the button click. Save `lane-9-repo-clean.png`. Pass when the repository shows no new file, which proves the config never lands in git.
- [ ] Lane 10. Run `MeetRecorder --api-probe` with the file absent. Save `lane-10-probe-error.png`. Pass when it exits 1 with a message naming the application support path.

**Verify, perf.** Tests alone are not sufficient verification. A PR is verified only when its unit, live, and perf boxes are all checked.

- [ ] Metric. Milliseconds to open the Settings window, at trunk and head.
- [ ] Probe. Time the open five times per side, interleaved.
- [ ] Baseline. Record the trunk open time first.
- [ ] Rule. Head within 30 percent of trunk, since the added work is one conditional row and one file copy that runs only on click.

**Review gate.** The operator reviews before merge.

- [ ] Copy the lane 1, 2 and 4 screenshots into `/tmp/mr-08-review/`.
- [ ] Record a 30 second video of the unconfigured state and the button. Save `/tmp/mr-08-review/onboarding.mp4`.
- [ ] Post the screenshots and the video in chat. Stop at merge-ready and wait for the operator's click.

**Merge.**

- [ ] A clean verdict at the exact head SHA.
- [ ] Rebased onto current trunk after the verdict, patch-id unchanged.
- [ ] The operator squash-merges.

## Close the program

- [ ] Every box above is checked with its evidence.
- [ ] `tests/verification-3.3.0.json` records the operator-run lanes with their artefacts.
- [ ] The reply to the operator names each merged SHA and each box still open.

## Appendix A. Prototype evidence

- **Ask quality and honesty.** No branch. A throwaway script in this session sent a ten line synthetic meeting transcript to the configured gateway model with a cite-your-range system prompt. Three of three answers were correct, three of three citations exist in the source, a deliberately unanswerable budget question came back as not mentioned, and latencies were 1.8 s, 3.5 s and 2.5 s. Unproven is the same behaviour on a 79,016 character real transcript, which is `MR-05` lane 10 and its perf rule.
- **Search cost.** No branch. A scan of the live store, 45 notes and 1,065,887 transcript characters, matched in 5.5 ms. This settled whether `MR-04` needs an index, and it does not.
- **Duration cost.** No branch. `ffprobe` measured 50 ms per file, so 45 rows would cost 2.23 s per repaint. This settled the `MR-02` decision to store duration once at attach time.
- **Store duplication.** No branch. The largest note file is 177 KB and holds 79,016 transcript characters inline plus a `transcriptFile` pointing at the same text, and three note ids resolve to one recording. This settled `MR-02`.

## Appendix B. Alternatives rejected

- **SQLite or Spotlight index for search.** Lost to a measured 5.5 ms linear scan. Revisit past roughly ten times the present corpus, or when search must answer before the store loads.
- **Ask across all meetings at once.** It needs `MR-05` answer quality to survive retrieval plus a retrieval eval, otherwise it answers confidently from whatever it happened to fetch. Parked for 3.4.
- **Speaker labels and talk-time share.** Needs diarisation the gateway may not offer, and it moves more voice data through a provider. Both costs are unmeasured here.
- **Calendar.app aware reminders.** EventKit is a permission this app does not ask for, and detection today reads window titles. That is a bigger trust question than the feature is worth.
- **Weekly digest generation.** Speculative. `MR-06` gives the same value from data that already exists, with no model call.
- **Automatic redaction of numbers and ids in outgoing requests.** A missed redaction is worse than never claiming redaction. It needs a policy and an eval of its own.
- **Shortcuts and App Intents.** Thin value while the workspace still carries open verification debt.
- **Import an existing audio file as a meeting.** Small and worthwhile, but `mom_pipeline.py` already takes `--audio`, so this is a good first issue rather than a program PR.

## Appendix C. Risks

- **No control skill and no Accessibility for a native AppKit surface.** Lands in every PR. Measured as `osascript is not allowed assistive access. (-1728)`. Each owner keeps pointer lanes to one named sequence and prefers CLI and file-assertion lanes. Granting Accessibility to the driving process would collapse most lanes into automation, and that grant is the operator's to make.
- **`MR-02` rewrites a live note store holding real meeting data.** Owner ships `--dry-run`, runs it against a copy first, and the operator runs it for real only after the copy is clean. Audio on disk stays out of bounds.
- **A CI runner on a public repository.** Lands in `MR-07`. The owner avoids `pull_request_target`, keeps secrets out of the job, and lane 4 asserts no keychain access in the log.
- **`MR-05` sends meeting text to a remote model.** Lands with the provider and fallback rules of minutes, including the no-silent-upload rule for the local Whisper preference, tested in `MR-05` lane 9.
- **Endpoint behaviour drifts again.** The request firewall blocked AAC chunk uploads and the mitigation is content-format dependent. Owners watch `asrBlockedChunks` in the verification file at every run.

## Appendix D. Links and reading list

- `README.md` and `endpoints.example.json` before any PR that changes provider behaviour, which is `MR-02`, `MR-05` and `MR-08`.
- `mom.schema.json` before `MR-06`.
- `tests/test_asr_chunk_formats.py` before `MR-05` and `MR-08`, since it already owns the provider and fallback contract.
- `playbooks/feature.md` for each PR, and `playbooks/opening-a-pr.md` at the end of each.
- `pstack/skills/how/SKILL.md` for `MR-02` and `MR-05`, the two PRs where the shape of the data is the decision. skip - `pstack/skills/interrogate/SKILL.md` needs a multi-model panel this harness cannot spawn.
- The decision trail lives in this file's commit history and in `CHANGELOG.md`.

## Appendix E. Work that is not a PR

- [ ] Rotate the gateway API key that was pasted into this chat session. It was never committed and the app reads it from the Keychain, so this is hygiene, and only the operator can do it.
- [ ] Ask the endpoint owner which request firewall rule matches multipart audio uploads, if the block on AAC chunks recurs. `tests/verification-3.2.0.json` keeps this open, and the MP3-first chunk order is the working mitigation.
- [ ] Fold one real GatewayLiveTranslation run into the `MR-01` lane set. That path changed defaults in 3.2 and has not run live since 3.1.
- [ ] `endpoints.json` is machine-local. A second Mac needs that file and the Keychain item moved, and neither is backed up today.
