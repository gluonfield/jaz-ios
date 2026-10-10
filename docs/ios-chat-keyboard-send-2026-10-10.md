# iOS chat keyboard and send — 2026-10-10

Augustinas reported that the keyboard covered messages and that sending felt abrupt, "nothing like other apps". The transcript now keeps the content above the composer in place as the keyboard and composer move. A sent message appears in the same frame as the tap and rises out of the composer as the keyboard closes.

## Requests

| Request | Status |
| --- | --- |
| Focusing the composer lifts the transcript with the keyboard, at the bottom and in history | Done; gap above the composer unchanged in every 60 Hz refresh |
| Composer growth and interactive drag-to-dismiss behave the same; closing reverses cleanly | Done |
| A browsing reader is never yanked by streaming content | Kept; existing regression still passes |
| Send is instant: composer clears, message appears at once with a short native animation, transcript scrolls to it, working indicator follows calmly | Done |
| No flash, jump, duplicate or reflow when the persisted message replaces the optimistic one | Done; one identity from tap to persistence |
| Respect Reduce Motion; subtle haptic | Done; haptic unverifiable in the simulator |
| Keep closing the keyboard on send | Kept: Claude and ChatGPT do the same, and replies are read, not chatted back |
| Monochrome only | No colour introduced |

## Root causes

| Problem | Cause |
| --- | --- |
| Keyboard covers messages after any scroll | SwiftUI's bottom `.sizeChanges` anchor only holds a viewport pinned to the bottom edge; off the edge, every resize keeps the top offset whatever the anchor. Following also never resumed, so a reader who scrolled slightly and returned lost the anchor too |
| Message appears late | The optimistic message reached the screen only through the background timeline rebuild (160 ms debounce plus build): about 330 ms after the tap |
| Send flashes the previous turn | During that window the active turn was the previous one, so its whole work log unfolded and folded again: a 538 pt swing in the baseline video |
| Streaming rows snap | The bottom anchor moves pinned content in one frame |
| Sending from history shows nothing | Sending did not bring the reader to the new message |

SwiftUI also skips the bottom anchor for content that grows inside `withAnimation`, so animating the insertion leaves the bubble below the viewport until the keyboard settles.

## Changes

- `TranscriptScroll.swift`: when the viewport resizes while the reader browses, the transcript keeps the content at its bottom edge in place. The correction runs inside the keyboard's own transaction on opening. On closing it follows on the measured keyboard curve (critically damped, 0.28 s), because a tap on the scroll view cuts short an animation started in the same pass. Following resumes when a scroll settles at the bottom edge. Content added or removed at the pinned bottom edge is drawn at its old place for one frame, then glides into position; changes at the top of the history window are left to the anchor.
- `LiveTurnReconciler`, `ChatTimelineCache`, `ChatView`: the reconciler exposes the optimistic user message under the sequence the backend gives its persisted copy (the next per-thread `seq`). ChatView appends it as a turn before the rebuild includes it, with the identity the rebuild uses, and makes it the active turn. Sending from history scrolls to it; the working line fades in just after the message lands.
- `ChatComposer`: light impact haptic on send.

## Verification

- Unit suite: 148 tests, 145 passed, 0 failed, 3 skipped (real audio hardware). Two tests are new and one is rewritten: a hosted `UIScrollView` keeps the bottom-edge row in place through a 600 → 390 → 600 pt resize while reading; scrolling back to the bottom edge resumes following; a sent message keeps one timeline identity from tap through rebuild, persistence and turn end. The viewport and identity tests fail when their behaviour is reverted.
- The real app ran against a fixture server under `runs/chat-ux/fixture`. It uses the backend's own sqlite store, transcript service, event types and annotator over a copy of the Release thread, and answers `messages:stream` in production order: session running, persisted user message, ACP running, `accepted`, then thought, tool and message events, idle. No message was sent to the live backend.
- XCUITest on a headless iPhone 17 Pro, recorded with `simctl io recordVideo`, analysed per 60 Hz refresh:

| Scenario | Before | After |
| --- | --- | --- |
| Keyboard opens at bottom | gap 13 pt, lockstep | gap 13 pt, lag ≤ 1 pt |
| Keyboard opens in history | text above the composer moves 0 pt; 289 pt hidden behind the keyboard | gap 12 → 12 pt; lag ≤ 2 pt per refresh |
| Composer grows by two lines in history | — | gap 11 pt |
| Keyboard closes in history | content stays, newer text revealed below | gap restored (11 pt); content trails the keyboard by at most one refresh (≤ 26 pt), steps ≤ 44 pt |
| Drag-to-dismiss | — | content tracks the finger, max step 5 pt |
| Send at bottom | bubble after ~330 ms; previous turn unfolds and folds (538 pt swing) | composer clears, bubble rises out of it and settles in ~120 ms; content moves monotonically; bubble present at constant height to turn end; activity rows and the final fold glide |
| Send from history | message off screen | transcript scrolls to the new message as the keyboard closes |
| Reduce Motion | — | message fades into place, no glide |

- Live backend, read-only Release thread: keyboard gap 13 pt at the bottom and 11 pt in history; the test draft was removed afterwards.

## Evidence and limits

Frame strips, measurements and per-refresh motion tables are in `runs/chat-ux/evidence/` (`keyboard-history-before.png`, `keyboard-history-after.png`, `send-before-refreshes.png`, `send-after-refreshes.png`, `send-after-bubble-zoom.png`, `send-from-history-after.png`, `motion.txt`). The fixture, UI runner and analysis scripts are alongside them.

Not verified: a physical iPhone (120 Hz ProMotion, the haptic), iPad, landscape and hardware keyboards. A turn arriving from another device while following shifts the transcript in one frame as before. With the fixture's five-turn page, the tap-to-layout pass took 68 ms on the main thread; longer transcripts were not profiled.
