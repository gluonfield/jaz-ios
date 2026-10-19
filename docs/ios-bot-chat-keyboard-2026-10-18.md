# iOS bot chat keyboard — 2026-10-18

Augustinas: "Keyboard lifts bad on bot chats still." Threads were fixed on 10-10; bot chats, added a day later, drew their log in a lazy stack and never got the same behaviour.

## What was wrong

Recorded on a headless iPhone 17 Pro against a local copy of four real bot chats (Jaz AGI, Monitoring Bot, April Bot, Business Dev Team), with no requests to the live backend:

| Case | Before |
| --- | --- |
| Group chat at the latest message | Every message disappears as the keyboard rises, and the chat stays blank with the keyboard up |
| Long chat scrolled into history | The app freezes at 100% CPU after the composer is tapped; the keyboard never opens (3 of 3 runs, also on the build before `SelectableText`) |
| Long chat at the latest message, short chats | Lift was already correct |

The transcript keeps the text above the composer in place by scrolling as the viewport resizes, which needs the real content height. The bot log was a `LazyVStack`, which estimates the height of rows it has not drawn. Bot messages run from one line to over 1,000 pt, so the estimate swung by tens of thousands of points (23,235 → 54,208 pt at one offset) and SwiftUI's lazy placement then spun or drew nothing.

## Changes

- `BotChatLog.swift`: the log is a measured `VStack`, as in a thread. It opens with the latest 30 entries; new messages extend what is shown, so nothing above the reader moves; "Load earlier messages" first shows 30 more of what is loaded, then fetches older pages.
- `BotChatView.swift`: the log restarts with the chat it shows.
- `SelectableText.swift`: a measured size is kept per offered width until the text changes. Stacks asked each text for its size about 30 times while a chat opened, two TextKit layouts each; this was 60% of the cost of opening a measured chat, and threads benefit too.

## Verification

- The keyboard opens and closes with the gap between the last message and the composer constant in every recorded frame: 41–42 pt at the latest message, 13–14 pt while reading history; 5 of 5 history runs, where the old build froze 3 of 3.
- Group chat: the last message rides up with the composer instead of vanishing (`.jaz-attachments/20261018-bot-keyboard/`).
- Main-thread work to open a chat (sampled, no test runner attached): long chat 0.38 s (lazy log 0.25 s), group 1.0 s (lazy log 1.25 s). A measured log of every entry took over 3 s, which is why the log shows the latest entries.
- The log keeps every entry it showed while a chat stays open. Main-thread CPU in the hosted log (debug build) with 30 and 130 entries shown: opening or closing the keyboard 7–18 ms either way; a new message 69–86 ms at 30 entries and 105–118 ms at 130.
- `BotChatKeyboardTests` (now `BotChatScrollTests`) draws the real log in the real scroll container from real stores over a stubbed backend: 50 messages arrive, the reader scrolls up, the viewport shrinks and grows like the keyboard, and a new message arrives. It fails with the lazy stack (the reading text jumps by ~59,000 pt) and when new messages do not extend the log (it jumps 117 pt).
- Unit suite: 165 tests, 162 passed, 0 failed, 3 skipped (real-audio voice tests).

Not verified: a physical iPhone (120 Hz). Revealing earlier messages keeps the scroll offset rather than the message being read, as fetching older pages already did.

## Review

A strict review after the fix kept the production change and found duplicated test plumbing: `BotsTests` and the new test each carried a stubbed backend. Both now use `StubBackendURLProtocol`, which answers the device handshake and hands other requests to the test. A first measurement through XCUITest showed the expanded chat saturating the main thread; the samples were the test runner's accessibility snapshots, so the table above comes from the hosted log instead.

## Reopening at the end (2026-10-19)

Report: opening a bot chat left it short of the bottom, with a gap to scroll.

A chat opened for the first time was fine; one reopened with its history already loaded sat 150 pt short, its last message under the composer. Logging the scroll geometry showed why: the pushed chat takes its initial offset at the end of an 802 pt first layout, before the navigation bar and home indicator inset it (116 + 34 pt). The bottom size-change anchor moves to the new end, then SwiftUI reports the stale offset again and it stays. The scroll position binding stayed automatic throughout, so it was not the source.

`TranscriptScrollContainer`, shared by thread and bot chats, now brings the end back when it loses an end it held while following, nobody is scrolling, and the offset did not move. The stale report repeats the offset, while a scroll without a finger (VoiceOver bringing an earlier message into view) moves it and stays. A reader returned to following from history is left where it is in a bot chat and glides down in a thread chat, as before. Thread chats share the correction but were not measured separately.

Verification: `BotChatScrollTests.testPushingAChatWithItsHistoryLoadedShowsItsLastMessage` pushes the real bot chat, history loaded, in a `NavigationStack` over real stores and a stubbed backend. It failed before the fix (offset 12288.7 against an end of 12438.7), fails with no correction, and fails with a guard based on SwiftUI's reported old geometry, which already holds the stale offset. A headless simulator walkthrough reopening a real exported bot chat three times now lands at the end each time (before: 150 pt short on every reopen). `TranscriptScrollContainerTests.testAScrollWithoutAFingerMovesAFollowingTranscript` moves a following transcript the way VoiceOver does; it failed with a correction that ignored whether the offset moved.
