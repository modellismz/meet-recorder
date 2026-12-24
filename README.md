# Meet Recorder 3.2.0

A small native macOS meeting workspace inspired by Notes: meetings on the left, an editable meeting page on the right, and **Notes / Transcript / MoM** tabs. Recording, optional live translation, and minutes generation all happen in this window. The app uses the same persistent signing certificate as version 2.1.

## Meeting workflow

1. Click the pencil beside the search field, name the meeting, add attendees and type notes. Notes and titles autosave locally.
2. The sliders icon beside **Record** holds the recording options (microphone, live translation). Leave **Live translation** off for the default after-meeting workflow. Audio stays on this Mac while recording. **Generate MoM** transcribes the saved audio with the configured gateway ASR model and then writes minutes with the configured gateway text model, both from `endpoints.json`. Set **After-meeting ASR** to **On this Mac · Whisper** in Settings to keep transcription on this computer.
3. To see live text, enable **Live translation** before Record. Choose **OpenAI Realtime** or **Gateway endpoint · 8s batches**, then Thai or English as the target.
4. Click **Record**, then **Stop & Save**. Recording captures audible system applications and optionally the microphone. No screen video is saved. Tell participants before recording.
5. The pop-up beside **Generate MoM** names the endpoint and model that will write the minutes. Check or change it, then click **Generate MoM**. The result opens in the MoM tab. Your handwritten notes remain in Notes. Transcript and translated text are in Transcript. Review owners and targets before sharing.
6. Open **Ask** to question the meeting that is open. One question sends one request and is answered from that meeting's transcript and minutes. Each claim in the answer is checked against the transcript before it is shown and marked as traced to its window, cited to the wrong slice (with the window where the words were actually said), or unsupported. Citations name a window of time, not a second: the stored transcript has no per-second anchors, and the gateway transcribes in three-minute slices. A meeting too long for one question is refused rather than partly read.
7. Choose a work-stream under **Track** to follow the meeting's actions. The app compares them with the cards already on that work-stream's board and proposes new cards, updates and finished ones. **Board** shows how many wait; nothing changes until you accept them.
   - Drag cards between To do, Doing and Done. Click a card to edit it, play the moment it was said, or merge it with another card.
   - A card can create or link a GitHub or GitLab issue. This uses the `gh` and `glab` sign-ins on this Mac (`gh auth login`, `glab auth login`); the app stores no token. Add the repositories in the board's **…** menu.
   - **Mine** shows the cards of the name in Settings. **Not tracked** lists the actions of meetings in no work-stream.
8. **Ask in Claude Code** writes the meeting or the board into `~/Library/Application Support/Meet Recorder/Agent/` and opens the agent there, so you only type the question. What the agent reads goes to that agent's provider. Choose Claude Code in Terminal or Codex in Settings.
9. When a word is transcribed wrong, select it, right-click and choose **Correct “…”**. That fixes this meeting's notes and minutes and adds the word to the dictionary, which goes with every later minutes, Ask and board request. **Edit dictionary…** in the **…** menu opens the file (`Agent/dictionary.txt`, one `right spelling = heard, heard` per line). The agent reads the same file and adds the corrections you give it. OpenAI transcription also listens for the right spellings. A finished transcript keeps what was heard.
10. The copy icon copies the current tab. The **…** meeting-files menu contains **Choose audio…**, **Show recording in Finder** and **Open original MoM**. Regenerate creates another source version while retaining the manual Notes body.

## Providers and data flow

| Choice | Audio processing | Text processing |
|---|---|---|
| Default: live off, server ASR | The selected gateway ASR model receives 3-minute audio chunks after recording | The selected MoM provider receives transcript text and your meeting notes |
| Optional local ASR | Whisper on this Mac after recording (Settings → **After-meeting ASR** → **On this Mac · Whisper**) | The selected MoM provider receives transcript text and your meeting notes |
| OpenAI Realtime | System and microphone audio stream separately to OpenAI only while enabled and recording | Source transcript and translated captions return over WebSocket |
| the gateway endpoint live | Audio goes to the endpoint in 8-second batches | The selected server text model translates captions; network/inference time adds latency |
| Optional OpenAI after-meeting ASR | The selected OpenAI ASR receives audio chunks when Generate MoM runs | The selected MoM model receives the resulting text |
| OpenAI fallback (on by default) | If the **Gateway** provider is unavailable during after-meeting work, the same audio chunk is sent to OpenAI instead | Minutes are written with the saved OpenAI text model |

### Endpoint configuration

The **Gateway** provider is any OpenAI-compatible server you or your organisation run — not an LLM on this Mac. Its URL and model IDs come from `~/Library/Application Support/Meet Recorder/endpoints.json`, outside the repository and the app bundle:

```json
{
  "gateway": "https://your-gateway.example.com/v1",
  "models": {
    "asr": { "gateway": "your-asr-model-id", "openai": "gpt-transcribe" },
    "llm": { "gateway": "your-text-model-id", "openai": "gpt-6.1-terra" }
  }
}
```

Copy `endpoints.example.json` to that path and edit it; the file is ignored by git, so no endpoint or model list is published with the source. Without it, Gateway is hidden from the provider menu and any gateway call explains how to configure it. The Mac-local component is Whisper. MoM choices are **Gateway**, the existing signed-in **Codex** CLI, and **OpenAI**. Refresh models to load current IDs from `/v1/models`; text and ASR models have separate selectors, embedding/OCR/TTS/audio-only IDs are filtered out of the MoM menu, and a model ID can also be typed in Settings.

Both API hosts are expected to present publicly trusted certificates, so TLS uses normal system validation; the earlier SHA-256 leaf pin applied only to a self-signed certificate on a previous deployment and is no longer used. Cross-host/downgrade redirects are rejected. No global certificate trust or TLS protection is disabled.

After-meeting server transcription sends 3-minute mono 24 kHz MP3 chunks (64 kbps) and retries a chunk as AAC if the endpoint refuses it — some CDNs in front of OpenAI-compatible gateways have blocked particular AAC payloads with an HTML 403 page. Blocked or refused chunks stop the run with the endpoint's message, and completed chunks stay cached so **Generate MoM** retries only what is missing.

**Fallback to OpenAI.** If the gateway is unavailable — outage, unreachable host, timeout, CDN/WAF block, throttling or an expired key — the chunk or minutes request is retried on OpenAI with the OpenAI model saved for that task. This is on by default and can be turned off with **Fall back to OpenAI if the gateway endpoint is unavailable** in Settings; the Processing privacy line says when it is active, progress shows which option is being tried, and the generated `MoM.json` engine field records every step that ran on the fallback. A request the endpoint rejects as invalid (HTTP 400/404, for example an unknown model) is reported as an error instead of switching provider, and **On this Mac · Whisper** never gains a remote fallback.

API keys are saved in `~/Library/Application Support/Meet Recorder/.env` (`GATEWAY_API_KEY=`, `OPENAI_API_KEY=`), readable only by your macOS account and outside the project. It is plain text, so do not copy or sync it. The Keychain is no longer used for them, because macOS asked for the login password again after every rebuild. Settings uses secure fields; leave them blank to keep existing values. The summary subprocess receives only needed keys through a stdin pipe, never argv or saved configuration. The app does not send emails or automatically publish notes.

Live captions are best effort. A network error leaves local recording running; the full saved audio remains available for after-meeting transcription. Live source labels **System** and **You** identify capture channels, not inferred individual speakers. Live times are approximate stream positions. Translation output audio is not played into the meeting.

## Meeting reminders

When a meeting window appears, a banner in the top right corner offers **Record** or **Notes only**. It floats over full-screen calls and does not take the keyboard. It leaves when you answer, when the meeting window is gone, or after 90 seconds. Nothing records automatically. Turn it off with **Offer to record when a meeting starts** in Settings; **Test** shows it.

The app checks the titles of visible windows about every 5 seconds with the recording permission it already has, combined with which call apps use the microphone. Google Meet, Teams, Zoom and Webex are recognised. A Meet tab can be detected before you join. The banner is not shown while recording or generating, and at most once per meeting window and every five minutes. Detection asks for no browser history, Accessibility, notification permission or browser automation.

Closing the workspace keeps Meet Recorder in the menu bar, where it can continue detecting meetings. **Quit Meet Recorder** stops it. The banner needs the app to be running. Open at login is enabled on this Mac. When macOS opens it at login it starts quietly, with no workspace or Dock icon; use the menu-bar icon → **Open meeting notes** to show the editor. Opening it yourself from Finder or Spotlight always shows the workspace. Reopening the running app also shows it. Closing the workspace returns it to the menu bar. Settings provides **Open at login · start quietly in the menu bar** to disable or re-enable this behavior; macOS may require Login Items approval.

## Storage and migration

- Audio and generated source files: `~/Music/Meet Recordings/Meeting-<timestamp>-<id>/`.
- `system.caf` and `microphone.caf`: separate AAC-compressed sources; `recording.json`: source offsets/mix boost; `meeting.m4a`: mono 64 kbps voice mix.
- Low-rate Bluetooth microphone sources use a reduced AAC bitrate (16 kHz mono uses 32 kbps) to avoid unsupported encoder settings. The final mix stays 48 kHz mono at 64 kbps.
- `Minutes/.transcripts/`: resumable, fingerprinted ASR cache. Remote ASR cache keys include provider/model identity. `Minutes/<timestamp>/`: immutable generated HTML/text/JSON versions.
- With no `endpoints.json` the app stays local-first: after-meeting ASR defaults to **On this Mac · Whisper**, the gateway choice is not offered, and Settings shows the path it looked for plus the fact that a restart is needed after editing the file. Example placeholder values (`.test`, `your-…`, `changeme`) count as not configured so a copied template cannot be mistaken for an endpoint.
- Editable meeting records: `~/Library/Application Support/Meet Recorder/Notes/`. Notes, transcript and MoM are separate fields. These files are outside the app bundle and survive updates.
- Work-streams and their cards: `~/Library/Application Support/Meet Recorder/Workstreams/`, one JSON file each. Deleting a work-stream moves its file to the Trash and leaves the meetings alone.
- Version 2.1 JSON notes are backed up under `Notes/Legacy-2.1/` before migration. Existing generated bodies move into the MoM field without losing their content. Multiple old generations for the same audio remain stored; the workspace shows the newest meeting record for that source.
- 3.2 and earlier left one record per generated Minutes version, so a regenerated meeting appeared as a second record. `python3 scripts/backfill-note-shape.py` shows the plan and `--apply` merges it: the record carrying your own typing survives, the newest Minutes text wins, the others move to `Notes/Removed-3.3/` instead of being deleted, and `Notes/` is archived with a sha256 first. It refuses to run while the app is open and restores that archive if any check fails. `python3 scripts/audit-notes.py` counts the same store without writing to it.

Back up both the Notes folder and recordings. No automatic deletion or cloud sync is configured. Old PCM sources remain untouched. New compressed recordings use approximately 100–120 MB/hour including sources and the final mix, depending on microphone format. Recording is refused below 256 MB free and stops/saves below 128 MB free.

## Build and identity

Apple Silicon, macOS 15+, Command Line Tools, and the existing `.venv`, Whisper model, FFmpeg and optional signed-in Codex CLI are required. Quit Meet Recorder and run `zsh build.sh`. The complete bundle is staged, signed and verified before replacing the installed app. Python/model dependencies stay outside the app to keep the bundle small; rebuild if the project moves.

`setup-signing.sh` is one-time setup, already completed on this Mac. The **Meet Recorder Local Signing** private key remains in the login Keychain; `signing/` contains only its public certificate/fingerprint. Builds reuse that certificate and `local.thaisight.meetrecorder`. There is no ad-hoc fallback. Do not regenerate the identity for routine updates. This is local signing, not Developer ID/notarized distribution. macOS policy changes or loss/replacement of the key can still require renewed consent.

## Verification

The CLI includes `--self-test` (compressed recording/mixing), `--ui-self-test` (builds the workspace window, every tab and the board from a throwaway store; `build.sh` refuses to install a binary that fails it), `--notes-self-test` (persistence/imports), `--workstream-self-test` (cards, proposals, merges, issue links), `--detection-self-test` (meeting classification), `--api-probe` (read-only provider discovery), and `--test-providers <synthetic-audio>` (actual ASR/translation endpoints). Test only deliberately selected sample audio with the provider integration command. `--live-only` skips repeated server checks while diagnosing the WebSocket stream.

`python3 tests/test_audio_formats.py` checks production audio-writing/mixing code using synthetic 8–48 kHz mono/stereo sources, including a Bluetooth-style 16 kHz microphone mixed with 48 kHz system audio. It does not capture live audio or call network providers.

`python3 tests/test_asr_chunk_formats.py` checks the server ASR chunk order (MP3 before AAC), the multipart file name and media type, the missing-model guard that runs before any upload, provider-error classification and the fallback rules (consent, saved key, per-provider model IDs, never for local Whisper). It uses no network and no audio.

`python3 -m unittest discover -s tests` runs the whole suite, and CI runs the same command on macOS. `python3 scripts/audit-notes.py` counts the note store without writing to it; `python3 scripts/backfill-note-shape.py` shows what migrating it would do and only writes with `--apply` (see Storage and migration).

`python3 scripts/ask_eval.py` scores asking questions about a meeting over three synthetic meetings — the key comes in on stdin and nothing reads a real recording. A claim counts only if it appears verbatim inside the window the answer cites, and a run that the endpoint did not complete is refused rather than written as a score. `tests/ask-score.json` holds the aggregate result; the grading rules are covered offline by `tests/test_ask_eval.py`.

References: [OpenAI Realtime translation](https://developers.openai.com/api/docs/guides/realtime-translation), [translation session configuration](https://developers.openai.com/api/reference/resources/realtime/translation-client-events), [Apple ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit), [Apple code signing requirements](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/RequirementLang/RequirementLang.html).

## 3.1 reading interface

The Graphite interface uses Avenir Next for titles/controls, Sukhumvit Set for reading Thai/English, and Menlo for times. Transcript timestamps use a quiet left gutter and nearby short fragments are grouped into reading paragraphs (up to roughly 24 seconds / 350 characters). Copying a transcript returns its original text and timestamp ranges. MoM headings, owners and targets have distinct typography; editing reconstructs the original metadata prefix. All formatting is for display; source files are preserved.

`tokens.css` is the shared palette/type source, consumed by the native Theme implementation. The native minimum window is 960×560; no web view or additional UI runtime was introduced. `--format-self-test` verifies bundled tokens, Unicode ranges, transcript grouping and MoM round-trip. `--login-status` reports macOS registration; `--enable-login` registers this signed app and enables quiet startup.

## Licence

MIT — see [LICENSE](LICENSE). Recording another person may require their consent and is illegal in some places; check your local law and your employer policy before recording.
