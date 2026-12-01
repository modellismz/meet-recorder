# Changes

## 3.2.0 · 2 December 2026

- Endpoint and model IDs moved out of the source into `~/Library/Application Support/Meet Recorder/endpoints.json` (template: `endpoints.example.json`). Neither the Swift app nor the pipeline hard-codes a provider host or a model ID any more, so nothing deployment-specific has to be published to run the app.
- The gateway provider no longer points at the retired self-hosted endpoint, which stopped answering from this Mac; it is labelled **Gateway** and provider values saved by earlier builds migrate to it. **Generate MoM** defaults to the gateway ASR and text models from `endpoints.json`. Local Whisper stays available under Settings → After-meeting ASR → **On this Mac · Whisper**, with the same model and transcript cache.
- Replaced the SHA-256 leaf pin (which applied only to the retired endpoint's self-signed certificate) with system TLS validation, since both API hosts present publicly trusted certificates. Same-host HTTPS-only redirects are still enforced, and a missing ASR model stops with a clear message before any audio is uploaded.
- A one-time migration on first launch selects the gateway provider and its configured models and drops any model list cached from the previous endpoint; later launches keep whatever is chosen in Settings. `--api-probe` now flushes preferences before exiting, so the model list it reads is actually cached.
- Server ASR chunks are encoded as mono 24 kHz MP3 (64 kbps) with the original AAC as an automatic per-chunk fallback. The gateway's CDN returned an HTML 403 block page for one 3-minute AAC chunk of a real 49-minute recording: the block reproduced with both configured ASR models and three User-Agent strings, did not follow payload size (a 563 KB synthetic AAC and a 62 KB real slice passed, a 188 KB real slice was blocked), and the same speech re-encoded as MP3 was accepted.
- Optional **OpenAI fallback** for after-meeting work, on by default and switchable in Settings. When the gateway is unavailable (outage, unreachable host, timeout, WAF block, 401/403/408/425/429 or 5xx), that audio chunk or minutes request is retried on OpenAI; ASR and text model IDs are stored per provider so a gateway model ID is never sent to OpenAI. Rejected payloads (400/404) stay fatal instead of switching provider, local Whisper never gains a remote fallback, the Processing privacy line and progress stages name the option in use, and the `MoM.json` engine field records every step that ran on the fallback.
- Provider errors now carry the endpoint's own message instead of only the HTTP status, and an HTML response is reported as a security-service block rather than a model problem.
- `python3 tests/test_asr_chunk_formats.py` checks endpoint loading, the chunk order, the multipart name and media type, the missing-model guard, provider-error classification and the fallback rules with no network and no audio.
- Verified against the configured gateway with the existing Keychain credential (no credential is stored in this project): `/v1/models` listed the catalog, `chat_schema` returned schema-valid minutes on two text models, and `/audio/transcriptions` accepted two ASR models. Full production run on a real 49.5-minute recording (17 chunks, 34,034 transcript characters) produced schema-valid minutes with 4 summary / 4 decisions / 6 actions / 3 recommendations / 5 open questions, and the workspace imported the new version as a record for that source. Rebuilt with the persistent identity (satisfies its designated requirement) and all installed-app self-tests passed. See tests/verification-3.2.0.json.
- Added the MIT licence.

## 3.1.1 · 13 November 2026

- Fixed immediate partial recordings with Bluetooth call microphones at 8/16 kHz: AAC source bitrate now scales down with the input sample rate instead of forcing the 48 kHz microphone target.
- Preserves native microphone/system formats and the existing final voice mix. Regression checks decode synthetic low-rate/standard sources and mix a 16 kHz mono microphone with 48 kHz stereo system audio.
- Verified native Record → Stop & Save with the existing MINOR IV Bluetooth microphone (16 kHz mono) and 48 kHz system audio, without renewing recording permissions. Both sources and the final M4A decode successfully; see tests/verification-3.1.1.json. Login registration and the persistent designated signing requirement remain unchanged.

## 3.1.0 · 12 November 2026

- Enabled macOS main-app login registration and quiet menu-bar startup; showing and closing the editor switches Dock visibility appropriately.
- Modern minimal Graphite workspace with named palette/type tokens, a compact toolbar, underlined tabs, and a collapsed Processing menu. Existing recording, translation and MoM controls stay available.
- Reading typography for Thai/English, subtle time gutter, display-only transcript paragraph grouping, MoM heading/owner/target hierarchy, and Gregorian meeting dates from the recording timestamp.
- Source-content hashes and formatting round-trip checks verify that visual formatting preserves notes and source files.

## 3.0.0 · 12 November 2026

- Replaced the separate recorder/notes windows with one native meeting workspace: searchable meetings, title, attendees, recording, Notes / Transcript / MoM tabs and local autosave.
- Optional OpenAI Realtime source transcription and Thai/English translation; optional local-server ASR and translation in 8-second batches. Local Whisper after recording remains the default.
- Separate model/provider controls for MoM and ASR; current model discovery from the supplied private endpoint; OpenAI and gateway credentials stored in Keychain. Private endpoint TLS is certificate-pinned.
- Meeting-window reminders with Record/Open Notes actions, cooldown, menu-bar background operation and an optional macOS login item setting. Detection suggests recording and never starts it automatically.
- Backed up 2.1 note JSON before splitting notes/MoM fields; source originals and signing identity retained.
- Verified actual provider endpoints with synthetic speech, GUI local-ASR/server-MoM generation, notes reopening, native capture, and a macOS notification banner. See tests/verification-3.0.0.json.

## 2.1.0 · 12 November 2026

- Meeting Notes window with search, editable titles and body, local autosave, standalone notes, copy, original MoM and source recording links.
- Automatically imports existing generated MoM versions and registers new generations without overwriting edits or source files.
- Persistent local certificate in the login Keychain, certificate-bound designated requirement, and no ad-hoc signing fallback.
- Build stages and verifies the entire signed app before replacement. Notes and recordings live outside the bundle.
- Notes storage verification covers deduplication, edits surviving reload, standalone notes, and preservation of the generated original.

Verified: an actual executable update retained the identical certificate-bound requirement. Record → Stop & Save succeeded before (7.360s) and after (15.829333s) the update without another permission refresh. Both existing MoM versions were imported; GUI editing persisted across quit/reopen, search worked, and original note titles were restored after the check.
