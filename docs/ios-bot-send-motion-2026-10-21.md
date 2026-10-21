# Bot Chat Send Motion — 2026-10-21

## Request Ledger

- [x] Give messages sent in iOS bot chats a visible, smooth entry from the composer.
- [x] Keep the entrance continuous when the server saves the message quickly.
- [x] Preserve history opening, group posts and Reduce Motion.
- [x] Verify rendered motion, run the full suite and complete the thermo-nuclear review.
- [x] Complete the user's follow-up thermal review, fix its findings and re-verify.

## Verification

Native frame measurements and ignored visual evidence are under runs/bot-send-motion/.

## Before / After

| Before | After |
| --- | --- |
| Bot/group sends rely on a conditional insertion transition that changes when the saved copy arrives | The row owns an explicit rise, scale and fade through its first appearance and saved-copy handoff |
| Sent-message timing and geometry exist only inside the transition | Both the transition and the bot-row entrance use SentMessageMotion's shared rise, scale and spring |
| Reduce Motion uses transition-based fading | Bot rows fade without translation or scale; loaded history appears immediately |
| A very fast saved copy drops its entrance flag and local send timestamp before first paint | Saved copies retain the pending send's local entrance time separately from conversation timestamps; opening a chat with an older pending send does not replay its entrance |

## Review

Keep the existing send/store ownership, row IDs, keyboard and scroll anchoring. The change belongs to row presentation, with no new delivery state, network calls, dependencies or delays. Verify actual display frames through the real bot-chat route and production stores before delivery.

## Result

The full signed native suite passes: 210 tests, zero failures. All nine bot-chat scroll/motion cases pass, including individual bot sends, group posts, first opening, older history and sending as the real keyboard closes. The three new send cases also pass with the simulator's actual Reduce Motion setting enabled; native frames confirm that it is enabled and the bubble does not scale. Unit coverage checks that saved copies keep the local send time and entrance metadata.

With the exact previous production files supplied through a compiler overlay, both bot and group rise checks fail: upward travel is 4.34 pt. The fixed comparable bot case records about 52.5 pt with intermediate scale frames. The control compiles and reaches the intended assertions; production files are never mutated. The final build and full run use ordinary compiler flags.

Rendered frame sequences were inspected for regular and keyboard sends. Full-run monitoring records 219 samples with zero visible Simulator windows or focus takeover; the Reduce Motion run records 24 such samples. No model calls, live backend mutations or physical-phone installation are used. Physical-phone feel remains for the user's next build.

Thermo-nuclear review: reuse the existing row modifier and shared motion parameters; keep one row-owned entrance state; preserve canonical copy matching and reuse its local presentation metadata. No new scheduling, send delays, dependencies or scroll/keyboard policies. All changed files remain below 1,000 lines. No unresolved structural findings.

## Follow-Up Thermal Review

Scope: 0ed2afd against f78b5a7, including production callers, copy matching, row identity, timestamp grouping, native frame tests and their HTTP fixture. The original self-review missed the timestamp coupling below.

| Before | After |
| --- | --- |
| **P2 — presentation state overwrites saved dates.** A saved group post uses the newest loaded event's date while its request remains pending. A saved 09:05 post followed by a 10:00 bot reply is dated 10:00, losing the reply's time mark. Individual bot copies also replace server time with local time. | Replace the sending Boolean with `localSentAt`. Saved messages keep server dates; row animation uses the original local time. Uploading posts retain their existing placement policy. |
| Row callers combine an entrance kind with a separate eligibility expression | The existing private `arriving` helper selects sent, received or immediate presentation directly from the entry and chat opening time. |
| **P3 — group HTTP fixture has a stale cursor.** Its saved user event exceeds `latest_event_seq`. | Advance the cursor with the event, preserving the production subscription contract. |
| Unit coverage expects overwritten dates and uses whole-second local send times | Assert saved timestamps independently from entrance metadata, cover subsecond local sends against rounded server timestamps, and check time marks with a later group reply. |

The new time/date regression compiles against unchanged 0ed2afd production code and fails at the intended assertions: 09:05 becomes 10:00. The corrected build passes all 21 bot-domain/scroll tests and three native Reduce Motion sends. Normal bot, group and keyboard frame captures each retain a 52.5 pt rise; reduced-motion captures confirm the OS setting and zero scale change. Rendered standard-send frames were inspected.

Final signed native suite: 211 tests passed, zero failures or skips. Full-run monitoring recorded 217 samples with no visible Simulator windows or focus takeover; the targeted and Reduce Motion runs also remained hidden. No unresolved review findings. Evidence is ignored under runs/send-motion-review/ in the review worktree. No new dependencies, extra send state, timers or network operations; the row remains the single animation owner. All changed source files remain below 1,000 lines. Physical-phone feel remains for the user's next build.
