# Work-streams, kanban, issues, ask-in-agent and a leaner window

Approved in chat on 2026-12-25, with three additions: ask in an agent, a Hallmark redesign, and a
visible model choice before Generate MoM. The rule over all of it: every feature below, in as little
code and as little window as possible.

## What was wrong (audit of the 3.3 window)

- Five stacked rows (title, meta, tabs, caption, tools) come before the first line of a meeting.
- The model that writes the minutes is hidden behind a button called Processing, so Generate MoM
  sends text to a model the person never saw.
- An action is one 105-character sentence (median of 145), 36 have no owner and 78 no date.
- Actions are re-read from MoM.json, so they have no identity and nothing can be marked done.

## Window

One native toolbar: Meetings | Board, recording options, Record, settings. Meetings is a list and a
document. Board uses the full width. The brand row, the caption row and the Processing popover's model
section go away.

**Model choice.** One pop-up sits directly left of Generate MoM and names the endpoint and model, for
example `llm-gateway · text-large`. It lists every usable model of every configured
provider, grouped by provider. The gateway from endpoints.json is the default when one is configured.
The Ask tab shows the same pop-up, because a question uses the same model.

## Work-streams

- A work-stream has a name, tracked meetings, repositories, cards and proposals. One JSON file each in
  `~/Library/Application Support/Meet Recorder/Workstreams/`. A meeting is in at most one work-stream.
- A card has a short title, detail, owner, due text, a column (To do, Doing, Done), its source
  meetings with their timestamps, a short history and at most one linked issue.
- **Track** in a meeting's header adds it to a work-stream or creates one.

**Sync.** After minutes are generated for a tracked meeting, or an existing meeting is tracked, one
text request (`match` in mom_pipeline.py) receives the meeting's actions, summary, decisions and the
stream's cards. It returns a short title per action, whether the action is new or updates a card, and
which cards the meeting reported finished. This one step serves new and old meetings alike, instead
of a second set of matching rules inside the minutes prompt. Card IDs the model invents are treated
as new. Nothing reaches the board until the person accepts it: a banner reads
`From Pilot, 16 Dec: 3 new, 2 updates, 1 done` with Accept all and Review. When the match request
fails, the actions become new-card proposals with a trimmed title, and the banner says they were not
matched.

**Board.** Three columns, drag between them. Drop a card on a card of the same column to
merge, or use Merge into… for any card; the merge can be undone. A drop in another column only moves.
Filters: Mine (the name in Settings) and search. A card without an owner says so. Done shows the last
seven days, older ones fold. A click opens an inspector: detail, owner, due, sources (play the audio
at the timestamp, open the meeting), issue, history. Untracked meetings' actions stay readable under
"Not tracked", each with a Track button.

## GitHub and GitLab

Through `gh api` and `glab api`, not stored tokens: both tools already hold the person's sign-in in the
Keychain and both support self-hosted servers. The app never sees a token. This replaces the
Keychain-token design from the first draft.

- A stream lists repository URLs. A card can create an issue there or link an existing one.
- Opening the board refreshes linked issues. Closed upstream moves the card to Done; reopened moves it
  back to Doing.
- Moving a card to Done asks before closing its issue; moving it back asks before reopening. Creating
  an issue shows the exact title, body and repository first.
- Issue text and recent comments join the stream context used by Generate MoM, Ask and the agent.

## Ask in agent

A button on a meeting and on a board writes the material to
`~/Library/Application Support/Meet Recorder/Agent/` and opens the chosen agent there. The default is
Claude Code in the Claude app (`claude --desktop`, run through `script` because it needs a terminal); Claude Code in Terminal and Codex are choices in
Settings. The folder's CLAUDE.md (and AGENTS.md) names the current material, so the person only types
a question. Files are rewritten on each open.

## Dictionary and keys (added 2026-12-25)

`Agent/dictionary.txt` holds one `right spelling = heard, heard` per line. The person edits it, the app
adds to it from **Correct “…”**, and the agent adds to it when corrected. It goes with every minutes,
Ask and match request. The right spellings also go to
OpenAI transcription as keywords. The gateway's Whisper model got no better with them.

API keys live in `.env` beside endpoints.json (mode 600). A Keychain item trusts one exact build of a
locally signed app, so each rebuild asked for the login password.

## Readable actions

mom.schema.json gains `title` (3 to 7 words) per action, and the prompt asks for a deliverable of one
plain sentence. The minutes table shows the title above the detail. Older MoM.json files still load.

## Tests

- `--workstream-self-test`: persistence, proposals, accept, merge and undo, regenerate without
  duplicates, retitled match, unknown card ID, issue open and close transitions, URL parsing.
- `--ui-self-test`: also both windows modes, the model pop-up, the board with cards, banner and inspector.
- Python: the match prompt and its validation, the new schema field, stream context in the prompts.
- By hand on real data: track real meetings and count duplicate cards.
