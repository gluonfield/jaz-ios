# Sent-message animation (2026-10-19)

A sent message rises out of the composer into its place: from 56 pt lower, at
86% scale, anchored bottom-trailing, with a 0.32 s spring
(`AnyTransition.sentMessage`). The status line fades in 0.15 s later. With
Reduce Motion, the message fades in. This applies to thread chats, bot chats,
group chats and New Chat.

## The constraint: one identity from send to stored copy

A SwiftUI transition fires when a view with a new identity is inserted. The
provisional message and the stored copy that replaces it must share one
identity. Otherwise the stored copy is inserted again (a double, or a second
rise) or snaps into place.

- **Thread chats** already had this: `LiveTurnReconciler` puts the optimistic
  message under the stored message's predicted id.
- **Bot chats:** the live entry is `live:<at>`. While the turn is live, the
  stored copy (`LiveTurn.storedIndex(in:)`) keeps that id.
  `StreamCoordinator.finishSend` keeps the turn up to 0.45 s after the send
  (`SentMessageMotion.remaining`), so the switch to `message:<seq>` happens
  after the arrival has settled.
- **Group posts:** `BotStore.pendingPosts` shows each post at once as a
  provisional `pending:<uuid>` entry. Its copy from the room takes over that id
  (`BotChatBuilder.roomCopies`, matched newest first: user message after
  `afterSeq`, same trimmed text, same uploaded attachment ids). Local images are
  seeded into `TranscriptImageStore`, so a photo shows before upload.
- **New Chat:** the bubble is inserted on appear, so the rise plays under the
  launch cross-fade. The thread opens after the rise.

## Send ownership

A send owns its thread's live state through one
`ActiveSend { id, sessionID, task }`, and `LiveTurn.sendID` names its turn.

- A finishing send releases `activeSend` only if that is still its own send.
- It clears the live turn only if the turn is still its own.
- A Stop clears only the turn it stopped.

Steering, a send during another send's reload, a send in another thread, and a
send during a Stop all keep the newer send's message and streaming state. See
`StreamCoordinatorTests`.

## Review rounds (Opus 5.5 reviewers, thermo-nuclear bar)

1. **Group hold doubled posts on the real backend:** the room copy streamed
   back while the hold kept the pending post. Fixed with provisional entries
   that hand their identity to the copy.
2. **Attachment-only posts matched any empty-text copy:** now matched by
   uploaded ids. Photo tiles requested a local UUID from the server: images are
   now seeded locally.
3. **Bot messages snapped at takeover:** fixed with live adoption plus the hold
   in `finishSend`.
4. **Ownership by `Task.isCancelled`, then by sent time, missed races:** a send
   during a Stop left `isStreaming` stuck. Fixed with the `ActiveSend`/`sendID`
   ownership.
5. **A Stop cleared a newer send's turn (pre-existing bug):** the stop now
   captures the turn it stopped.

## Verification

- **Unit tests:** `BotsTests` cover adoption and group copies;
  `StreamCoordinatorTests` (4) cover ownership. Each new test fails under a
  negative control.
- **Headless simulator recordings** (fixture backend that streams room copies
  back): bot, thread and group sends rise and land. Group copies arrive within
  about 150 ms with no doubling, and nothing shifts at takeover.

## Known gaps

- A hand-typed `[@Name]` mention can be rewritten by the server, so its copy is
  not matched (it shows twice until reload).
- A steer with the same text as an earlier message may attach to the earlier
  copy.
- The live bot entry is dated by the phone clock.
- `afterSeq` comes from the last loaded thread and ignores streamed events.
- A group photo tile can flash once when its id switches from local to server.
- The rising bubble passes over existing tail rows.
- A message queued to an agent that cannot steer disappears until its turn runs.
- Follow-up suggested in review: have `BotChatBuilder` reuse
  `LiveTurnReconciler`, so bot entries keep `message:<seq>` throughout. That
  would remove the hold from `StreamCoordinator`.
