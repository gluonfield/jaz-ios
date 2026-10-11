# iOS first send, tool activity and archive — 2026-10-11

Augustinas reported that the first message from New Chat felt buggy and laggy, that tool progress looked ugly next to the desktop app (and asked for a look at type sizes), and that archiving on the main page removed the thread abruptly.

## Requests

| Request | Status |
| --- | --- |
| First send from New Chat is smooth | Done: the message leaves the composer as it is sent; the thread replaces New Chat in place, pixel for pixel |
| Tool progress looks like the desktop app | Done: desktop's activity log (icon, growing run summary, spinner, rail of calls) |
| Consistent type sizes | Done: one activity size a step below prose; composer text at reading size |
| Archiving animates instead of vanishing | Done: fade in place, then the gap closes |
| Strict code-quality review of the branch | Done: structure simplified (below); two further defects found and fixed |

## Causes

| Problem | Cause |
| --- | --- |
| Nothing happened for ~0.8 s after send | New Chat waited for session creation and the queue append before showing anything |
| Empty thread saying "Working" for seconds | The backend records the first message only after the newly started agent accepts it; the thread had no optimistic copy (desktop carries one) |
| Message appeared later with a jump | Same: it arrived seconds later as a new turn |
| First message briefly "queued" | The queue response carries the session as saved before the backend's synchronous claim |
| Tool rows changed shape | A lone call showed its raw command, then turned into a summary when a second call arrived; rows had no icons or running state |
| Three sizes in one log | Rows 14 pt, "Working" 17 pt, composer 19 pt |
| First message jumped 46 pt as activity arrived | The transcript's settle correction assumed bottom-pinned content; a short transcript sits at the top |
| Archive vanished in one frame | The row was removed after the request, with no transition |
| Keyboard dropped in one frame at the handover (found in review) | The focused field left the view in the same update that unfocused it, so the keyboard stayed up until New Chat itself went |
| Transcript frozen while an agent streams (found in review) | Each change restarted a 160 ms wait before the timeline rebuilt; the backend streams text every 100 ms, so nothing showed until the agent paused |

## Changes

- `SessionStore.startThread` shares `queuePrompt`'s append path, keeps the first message as the thread's initial `LiveTurn`, and loads the thread, whose backend state after the claim is running, nothing queued, agent starting. `initialTurn(for:)` gives way once the message is recorded or the thread stops without it. ChatView feeds it to the reconciler under the identity the recorded copy takes (seq 1), shows desktop's "Starting <agent>" from the backend's own state, and builds timelines of up to 24 items synchronously so the thread never opens behind "Opening thread".
- New Chat shows `NewChatLaunchView` from the tap, built from ChatView's own `ThreadScaffold`, `transcriptColumn()`, `ThreadToolbar`, status line and transitions, and resigns the keyboard first so it slides away. After at least 0.45 s, the route changes inside a transaction that disables animation.
- `ActivityRowLabel` draws every activity line and owns its type, glyph, metadata and find highlighting. Run summaries follow desktop's `toolRunLabel`; only a lone uncategorised call names its own action, opening straight onto its details. Rail rows carry circled category icons.
- `TranscriptViewport.pinnedContentShift` follows how far content overflows the viewport, so short transcripts stay still.
- Timeline rebuilds are throttled instead of debounced: a rebuild follows the previous one within 160 ms however steadily changes arrive, and an overtaken rebuild is kept when newer than what is shown.
- Archive is optimistic: the row fades in place once the context menu has closed, then the list, which animates its own membership, closes the gap. Refreshes cannot restore it mid-request, and a failure restores it and shows a toast. Thread rows live in `ThreadRow.swift`, keeping the list under 1,000 lines.

## Strict review

The first version worked but copied ChatView's layout into the launch (paddings, column width, dock spacing, toolbar, a synthesized session), fabricated the backend's post-claim state with a special `ThreadDetail` initializer, duplicated `queuePrompt`, added an `InitialPrompt` type that only became a `LiveTurn`, threaded a one-off animation flag through `NavigationStore` and `AppShellView`, animated list membership inside `SessionStore` (SwiftUI and accessibility in a store), and gave the tool row two rendering modes. All of these are gone: shared layout primitives, server state loaded, one append path, `LiveTurn` directly, a transaction at the call site, view-owned list animation and one row view. The review also found the keyboard and streaming defects above, which the first verification had not measured.

## Verification

- Unit suite on the final branch, rebased on the bots work: 162 tests, 159 passed, 0 failed, 3 skipped (real audio hardware). New tests: launch loads the claimed thread and keeps the first message until the backend records it, with one timeline identity; a thread that stops without it shows the backend queue; a short transcript stays still while content arrives below; run summaries grow in place. They fail when their fixes are reverted (38 pt jump; no initial turn; thread not loaded).
- The real app ran on a headless iPhone 17 Pro simulator against `runs/chat-polish/chatuxfixture`, the backend's storage, transcript service and event types, extended with session creation, the real queue response shape and claim, a 2.5 s agent start, 250 ms request latency and a replay of a real Claude turn (90 events). Recorded and analysed per 60 Hz refresh:

| Scenario | Before | After |
| --- | --- | --- |
| Tap send in New Chat | text stays in the composer ~0.8 s, then an empty thread with "Working" | bubble, "Starting Claude" and thread toolbar within 0.07 s |
| Handover to the thread | push to an empty thread | bubble at 128 pt in every refresh; nothing moves |
| Agent accepts, activity arrives | message pops in; bubble jumps 46 pt and glides back | bubble still for 7 s (421 refreshes) |
| Running tools | grey labels, raw command flips to summary | icons, "Ran a command" → "Ran commands", spinner |
| Archive from the list | row shimmers, vanishes in one frame, rows jump | menu closes, row fades in place, rows slide up, revealed row fades in |
| Keyboard after send | stays up, then vanishes in one refresh at the handover | slides away over the following refreshes |
| Turn replayed at 120 ms per event | "Working" only until the turn ends | rows and text appear as they arrive |

- Every commit on the branch builds on its own.

Evidence: `../.jaz-attachments/20261011-chat-polish/` (before/after strips and screenshots). Not verified: a physical iPhone, iPad split view, the live backend and light mode (the app kept its own appearance in the simulator).

## Inline text selection

Augustinas could not press and hold to select and copy transcript text, and rejected a Select Text sheet: selection must happen in place, as in the Claude and ChatGPT apps.

- Agent prose and user and bot bubbles render through `SelectableText`, a non-editable, selectable TextKit 2 `UITextView` that sizes to its longest line. A long press selects a word with handles; the edit menu offers Copy, Copy Message (the whole message, from the `messageText` environment value) and Look Up.
- Styled runs carry both SwiftUI and UIKit fonts from one weight and design decision in `MarkdownInlineStyle` and `MentionTextStyle`; SwiftUI text keeps its native system fonts.
- Links go to the environment `openURL`. Web links and file references keep their favicon or document icon, segmented by `MarkdownLinkSegment.parse` like the flow layout and drawn with the shared `LinkIconStyle`. Copying drops the icon and its gap. Prose with inline math keeps the flow layout.
- The second strict review removed the `openURL` and `hugsContent` parameters and the second run-boundary heuristic. It also restored the flow layout's exact icon gap and native SwiftUI fonts, after the suite caught a review step that had switched them to platform fonts.

Verification on 2c2f253: 163 tests, 160 passed, 0 failed, 3 skipped (audio hardware). The `testSelectableLinksAndScrolling` and `testInlineSelection` UI tests pass on the fixture app. Their screenshots are pixel-identical to the reviewed build, and the prose matches the pre-review build apart from the clock. Favicon variants come from Google's icon service and can differ between runs. Not verified on a physical iPhone.
