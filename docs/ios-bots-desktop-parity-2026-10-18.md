# iOS bots: desktop parity and voice — 2026-10-18

Requests: bring the desktop's bot changes since 2026-10-11 to iOS, and let people talk to a bot by voice, as the desktop allows in chats and bot chats.

| Desktop change | iOS |
| --- | --- |
| Main bot defaults to Prime, marked with a star, cannot be deleted; existing names are preserved | Star on its face; no Delete in the long-press menu or panel |
| `created_at`, `waiting`, `away` on bots | Decoded; moods and the hello read them |
| Faces with moods: working bobs and glances, waiting leans and looks aside, away sleeps, failure shakes, finishing work cheers; every live face breathes, blinks and looks around, with a soft light | `FaceMotion` ports `faceMotion.ts` pose for pose; reduced motion holds faces still |
| Dots only for what a face cannot show: a waiting question (accent), failure, unread, work while motion is reduced | `Bot.indicator(faceMoves:)` |
| Bigger pinned tiles that fill the row | 56 pt faces, 13 pt names, flexible grid |
| A bot's hello is its first message, dated by its creation; a new bot types it first | `BotChatBuilder.hello`; a new bot's hello is simply there, since the naming sheet covers the chat while the desktop would type it |
| Lettered starters under the hello until the person speaks | `BotStarters`, A–E |
| Changes to a bot's files open no turn and stay out of the chat | `file_changed` and `file_edited` are quiet activity kinds |
| Messages arriving in an open chat rise in | Bot messages arriving after the chat opened fade and rise 8 pt; the person's own messages keep their place |
| A bot at rest still shows the work of its running side chats | "Planner is working on Inbox sweep…" from the thread's children |
| Bot panel redesigned around Activity, Routines, Identity and Agent, with the face editor on the avatar | Segmented tabs in the bot sheet; face editor sheet from the avatar |
| Activity: what runs now, then each day's side chats, routine runs, messages with other bots and file changes | `GET /v1/bots/{id}/activity`, polled with the bot's routines every 3 s while anything runs, else 15 s; side chats open their thread, routines their details, files their editor, messages in full |
| Routines grouped by cadence, with a detail view: prompt, timing, catch-up, where it works, webhook URL, recent runs, Run now, Pause/Resume, Delete | `BotRoutine` wording ports `schedule.ts`; detail is a pushed page |
| Identity: Agents and Memory cards in the bot's colour, edited as documents, saved over the version read with Use theirs / Keep mine on a conflict | Markdown text editor with the same save chain and conflict choices; leaving saves, and an edit that cannot be saved stays for the next visit with its error, Retry and Discard |
| Voice in a bot chat speaks only what the bot sends, never its narration, and shows the bot's face | Voice button in one-to-one bot chats (groups run no turns of their own); voice document's `voiceReplies` and delegation port the desktop's bot rules; the voice screen shows the bot's face, working while connecting or busy |

Not brought over: provider subagents as "Helper" rows in Activity (iOS reads no provider subagent events yet), the desktop's rich-text file editing (iOS edits the markdown itself), and desktop-only chrome (title-bar New chat, composer button layout).

## Verification

- Unit suite: 174 tests, 171 passed, 0 failed, 3 skipped (real-audio voice tests). New tests cover routine wording with the desktop's own cases, moods and dots, the hello with a question's answer still attached, quiet file activity, running side chats, activity rows, and the file editor's conflict flow through the real store over the stub backend. Negative controls: quiet file kinds, the hello's index shift, side-chat events and conflict handling each fail their test when removed.
- Voice document: 36 bun tests; the new bot test fails on the previous document.
- Simulator tour (headless iPhone 17 Pro, local fixture from real bot data: Jaz AGI's routine and runs, its side chats and AGENTS.md) captured the list, a new bot's hello and starters, every panel tab, a routine, the Agents editor, the face editor, the voice screen with a bot's face, and a group without voice. A strict review then moved the typing hello into the in-flight state, cached each shape's outline for live faces, and shared test helpers.

Not verified: a live voice call with a bot (the fixture serves no voice), the typing hello of a bot created on the device, arrival motion from live events, and a physical iPhone.

## Chats and Bots as roots

Request: a button on the right switches the main screen between Chats and Bots; the left menu no longer lists Bots; Bots is a root screen; the choice survives restarts.

`NavigationStore.home` holds the root and saves it in `UserDefaults` (`homeScreen`). The root screen is the thread list or the Bots list, on iPhone and in the iPad sidebar; a bot's chat opens above whichever root is showing, and `jaz://bots` opens Bots as the root. Both roots share their left side (the menu and the feed) and end their right side with the switch, which carries a dot in Chats while a bot has an unread reply. With Bots as the root on iPad, the empty detail pane asks for a bot and the app no longer opens the first thread for you.

Verification: a unit test relaunches the store on the same defaults and fails when the saved root is ignored; a simulator run switched to Bots, relaunched the app onto Bots, opened a bot and came back to the Bots root, and checked the menu for Bots. Unit suite: 175 tests, 172 passed, 0 failed, 3 skipped.

## Strict review

An independent strict review of the four commits (keyboard fix, parity and voice, the review fixes, the Chats/Bots switch) found eight problems; all are fixed.

| Finding | Fix |
| --- | --- |
| Panel data loaded four different ways; after Run now a routine stayed on Queued or Running | One quiet keyed refresh in `BotStore`; the panel polls activity, routines and files together (3 s while anything runs, else 15 s), and a routine's runs poll every 2 s while one is active, as the desktop does |
| The editor's Discard could still save a failed edit; it opened cached text; the custom back button disabled swipe-back; save errors were dropped | `BotStore` owns drafts per bot and file and always reads the file when no edit waits; native back saves on leaving; a failed save shows its error with Retry and Discard |
| "Just created" carried over to the next bot in the split view, from two sources | The chat is identified by its bot; the log reads the flag once from `NavigationStore` |
| Activity kinds and run statuses were strings switched on in many places; side chats had their own running check | `BotActivityKind` and `RunStatus` enums; side chats use `SessionEventLogic.isACPStateRunning` |
| Activity rows were identified by position in a polled list | Rows keyed by kind, thread or routine, title and time |
| Every bot face animated every frame | `BotIcon` is still unless asked: the Bots list and the panel header move, the chat title holds still; face bodies are built once per shape |
| The hello was inserted by shifting indexes | The log starts with the hello |
| Copied duration formatting, voice cover and file lookups | `ElapsedTime`, one `voiceMode` modifier for chats and bot chats, files keyed by name |

Verification: unit suite 177 tests, 174 passed, 0 failed, 3 skipped (real-audio voice tests); voice document 36 bun tests and bundle check. New store tests cover an edit that fails to save surviving the editor's exit and a Discard that drops it; each fails when the store forgets pending drafts or Discard keeps the edit.

## Second strict review

A second independent strict review of the whole range found four should-fix problems and five minor ones; all are fixed except where noted.

| Finding | Fix |
| --- | --- |
| After Run now, a routine's page kept its old runs for up to 15 s: a poll could not cut short a sleep already started, actions did not reload runs or activity, and a poll answer sent before an action could overwrite it | Polls run at a fixed pace and the view restarts them when the bot becomes busy or idle (`.task(id:)` with `repeatUntilCancelled`). Run now, Pause/Resume and Delete reload the panel, that routine's runs and the bot list; answers to loads sent before an action are dropped. Files load when the panel opens and after saves, not on every tick |
| `BotStore` held every bot's panel in per-ID dictionaries behind a key-path helper, and its drafts lived in a view file | `BotPanel`, one per bot, owns activity, routines, runs, files and drafts and their actions; `BotStore` keeps the list and hands out panels (336 → 206 lines). `BotFileDraft` lives beside the panel and talks to the backend itself |
| A new bot's typing hello played under the naming sheet, behind a flag peeked before it was consumed | The typing hello is gone on iOS, with `isNamingPending`, the log's custom init, the 0.9 s task, the typing row and the starters' delayed arrival |
| A failed load left the editor spinning and tabs blank; Use theirs could take stale text | Tabs show loading or the error with Try again; the Identity cards wait for the files; the editor shows why it could not open; a failed read during Use theirs or Keep mine keeps the edit and says why |
| Faces drew at full display rate, built eye paths and a gradient every frame; the group header moved where the desktop's holds still | 30 frames a second, eye strokes and the light built once, a still group header; `FaceMotion.State` is now `Timing` |
| Load earlier could reveal more than a batch | It shows at most one batch more each time |
| A test only checked a setter; the save chain's real risk was untested | The setter check is gone; new tests cover typing while a save is under way and Run now reloading runs |
| Status change decoded a routine nobody used; `timing` re-checked the webhook kind | The status change returns nothing; `timing` uses `isWebhook` |
| `returnHome()` only cleared the route; finished activity rows sat in a daily timeline | Callers clear the route; only running rows tick |

Kept: `jaz://bots` still makes Bots the saved root, since opening that link chooses Bots.

Verification: unit suite 179 tests, 176 passed, 0 failed, 3 skipped (real-audio voice tests). Both new tests fail under negative controls (Run now without reloading runs; saves without chaining). The simulator tour (headless, local fixture) passed all six scenarios: the Bots list, a new bot's hello and starters, every panel tab, a routine page, the Agents editor with native back, the Agent tab, voice with a bot, a group without voice, and the Chats/Bots switch across a relaunch. One run stalled for 164 s; the simulator log and `pmset` show the Mac went into maintenance sleep for 165 s at that moment, and two reruns took 34 and 36 s.
