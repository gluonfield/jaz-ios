# Bot Chat Send Motion — 2026-10-21

## Request Ledger

- [x] Give messages sent in iOS bot chats a visible, smooth entry from the composer.
- [x] Keep the entrance continuous when the server saves the message quickly.
- [x] Preserve history opening, group posts and Reduce Motion.
- [x] Verify rendered motion, run the full suite and complete the thermo-nuclear review.

## Verification

Native frame measurements and ignored visual evidence are under runs/bot-send-motion/.

## Before / After

| Before | After |
| --- | --- |
| Bot/group sends rely on a conditional insertion transition that changes when the saved copy arrives | The row owns an explicit rise, scale and fade through its first appearance and saved-copy handoff |
| Sent-message timing and geometry exist only inside the transition | Both the transition and the bot-row entrance use SentMessageMotion's shared rise, scale and spring |
| Reduce Motion uses transition-based fading | Bot rows fade without translation or scale; loaded history appears immediately |
| A very fast saved copy drops its entrance flag and local send timestamp before first paint | Saved copies retain the pending send's presentation metadata; opening a chat with an older pending send does not replay its entrance |

## Review

Keep the existing send/store ownership, row IDs, keyboard and scroll anchoring. The change belongs to row presentation, with no new delivery state, network calls, dependencies or delays. Verify actual display frames through the real bot-chat route and production stores before delivery.

## Result

The full signed native suite passes: 210 tests, zero failures. All nine bot-chat scroll/motion cases pass, including individual bot sends, group posts, first opening, older history and sending as the real keyboard closes. The three new send cases also pass with the simulator's actual Reduce Motion setting enabled; native frames confirm that it is enabled and the bubble does not scale. Unit coverage checks that saved copies keep the local send time and entrance metadata.

With the exact previous production files supplied through a compiler overlay, both bot and group rise checks fail: upward travel is 4.34 pt. The fixed comparable bot case records about 52.5 pt with intermediate scale frames. The control compiles and reaches the intended assertions; production files are never mutated. The final build and full run use ordinary compiler flags.

Rendered frame sequences were inspected for regular and keyboard sends. Full-run monitoring records 219 samples with zero visible Simulator windows or focus takeover; the Reduce Motion run records 24 such samples. No model calls, live backend mutations or physical-phone installation are used. Physical-phone feel remains for the user's next build.

Thermo-nuclear review: reuse the existing row modifier and shared motion parameters; keep one row-owned entrance state; preserve canonical copy matching and reuse its local presentation metadata. No new scheduling, send delays, dependencies or scroll/keyboard policies. All changed files remain below 1,000 lines. No unresolved structural findings.
