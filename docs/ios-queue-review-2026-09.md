# Native queue review — 12 September 2026

The queue now uses the system iOS list and reorder handles. Native drag previews, insertion feedback and autoscrolling operate on backend message IDs; a completed move updates the visible order immediately and persists the complete ordered ID list.

## Presentation and interaction

| Before | After |
| --- | --- |
| Dense bordered card with small message text | A softer 22-point surface, larger scalable text, flat rows and subtle native separators. |
| Plan and attachment pills | Plain secondary metadata for Plan, Goal, attachments, references and quotes. |
| Empty action/context-only rows | Meaningful backend text or action/metadata fallback labels; custom action labels remain intact. |
| Fixed “Queued” heading | Counted, collapsible header with a 44-point touch target. |
| Every queued row expanded into the composer dock | Bounded, scrollable list with native self-sizing rows; smaller landscape viewport. |
| A fixed height estimate clipped a tall single row at Accessibility Medium | Measured row heights size the viewport while retaining the overall cap and native scrolling. |
| Small circular menu buttons | Plain 44-point action menus scoped to their row. |
| Index and text-signature identities | Backend IDs distinguish identical messages and survive edits/reordering. Syncing rows cannot be mutated. |
| Custom text drag payload, highlighted drop target and manually dimmed row | Built-in List reorder handles, native drag behavior and Array.move insertion semantics, including the final position. |
| Order changed only after network response | Local order moves immediately; failed requests restore the latest authoritative queue. |
| Handles could disappear during pending requests in the first draft | Interaction is disabled while pending while native handle geometry remains present. Header uses the shared shimmer. |
| Inline single-line editor with small action icons | Native editing sheet with multiline text, Save/Cancel, keyboard focus and accessible labels. |
| Save closed the editor even on failure | Failed saves retain the draft and explain the error. Cancel does not submit. |
| Typing during a pending save could be discarded in the first draft | Save snapshots the text and locks the editor until the request finishes. |
| Queue editing/error state could survive a thread switch | Queue view is scoped to session ID; stale error completions are rejected by the view's context token. |

## Persistence and reconciliation

| Before | After |
| --- | --- |
| Async actions captured row positions | Delete, edit and send-now target stable backend IDs. |
| Native insertion offsets were incompatible with the old final-index move method | The view sends the complete ID permutation after applying native Array.move semantics. |
| Concurrent mutations could overwrite each other | Requests serialize per session and compute optimistic state when execution begins. |
| A failed request restored an old snapshot unconditionally | Rollback occurs only while that operation's optimistic queue is still current. |
| Late success/recovery could replace newer live state | Responses and recovery reads check current session state and store/connection generation. |
| Reset could be followed by an old response repopulating state | Reset invalidates and cancels pending work; late completions are ignored. |
| Blank text discarded valid attachment/context/action messages | Normalization preserves public queue payloads and their metadata, so complete reorder IDs reach the backend. |
| Empty loaded queue fell back to stale thread-list data | A loaded detail remains authoritative, including its empty queue. |

## Verification

Three parallel agents handled persistence implementation, independent code review, and native UI verification. The application suite passed **65 tests**, including **11 new queue contract/state tests**, with zero failures or skips. These exercise real SessionStore → authenticated HTTP requests, duplicate message identity, serial mutations, failed rollback, newer live updates, resets, invalid permutations, complete public queue rows and empty loaded queues.

Six native UI checks passed for immediate/delayed reorder, failure rollback, no-op drag without a request, stable-ID delete/send-now/edit, retained failed-save drafts and keyboard reachability. Three targeted checks additionally passed native first-to-end and end-to-first autoscrolling, a long queue with a four-line composer, and a single row with extended metadata. Initial rerun failures were fixture draft-reset and accessibility-query timing errors, corrected before the passing checks.

Dark/light queue, keyboard, editing and delayed-response screenshots were visually reviewed. The final measured-height fix passed a native Accessibility Medium bounds check: both metadata lines and the complete 44-point action button remain visible. Native drag/reorder was repeated successfully against that final source. Simulator and unsigned device builds pass. Evidence is outside the repository at `/tmp/jaz-ios-queue-review`, including `native-v2.xcresult`, `native-edge.xcresult`, application logs and named screenshots. Source diffs preserve earlier unrelated refactors. Editor component commit `93a357e` is isolated; queue/store/ChatView changes remain local beside existing refactors. No release or physical-device install was performed. Disposable fixtures were stopped and simulator accessibility settings restored.
