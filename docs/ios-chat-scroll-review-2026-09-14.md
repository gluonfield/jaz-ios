# iOS complex-chat scrolling repair — 2026-09-14

The chat viewport now ends above the composer and resizes with the keyboard. Opening uses the intended recent-history window and measured content dimensions. Reading intent survives transcript updates and reappearance, with stable turn/work identities as history changes.

## Changes

| Problem | Correction |
| --- | --- |
| Transcript paints beneath the composer and keyboard | Transcript and composer are vertical siblings; the transcript clips to its assigned viewport. The existing six-point keyboard gap remains. |
| Cached ACP chats initially render up to 90 turns | Initial count starts unset so the existing grouped baseline selects 14 turns. |
| Variable-height lazy turns produce unstable layout | The outer stack measures the visible history eagerly. Native target registration and stable turn IDs support scroll navigation. |
| Updates can discard old visible turns while browsing near the bottom | History retention follows explicit browsing intent instead of the 80-point proximity threshold. |
| Returning to the transcript silently resumes following | Appearance preserves the existing policy; explicit latest/send actions retain their existing behavior. |
| Prepending history changes disclosure identity | Work sections use their stable turn ID instead of the turn index and first work item. |
| Latest text fades out near the composer | Removed the bottom fade. |

The production correction touches three files and adds two net lines. It introduces no keyboard observers, corrective offset timers, or parallel scroll controller. `ChatView.swift` was already 1,269 lines and is now 1,270; the existing scroll policy remains the owner of following intent.

## Verification

- Actual app build and nine focused XCTest regressions pass with zero failures: measured mixed-height entry, following through content growth/collapse, reading through appended/streamed changes, viewport resizing, follow policy, and canonical timeline identity after prepending history.
- Two native UI scenarios pass using production `ChatView`, `SessionStore` and rows with the actual RL Robotic Arm history: 27 messages and 686 normalized events. A repeat with an empty initial composer also passes.
- Clean entry reaches the exact bottom: offset and maximum both 21,108 points. Keyboard opening gives transcript bottom y=425, composer input top y=446 and keyboard top y=539. Screenshots confirm the visible gap.
- A real response update preserves the same paragraph at y=164. Completing active work reduces content height by about 718 points while the same older paragraph stays at y=169. Jump to latest reaches the actual bottom and reveals the newly delivered response.
- Independent thermo-nuclear review found no scoped blockers. The test corrections preserve meaningful assertions: usable viewport excludes native insets, and generic container tests cover tail changes while ChatView owns explicit history-prepend anchoring.
- Final tested product hashes match current source. `git diff --check` passes. Tests used normal simulator signing; the Xcode MCP build tool was unavailable, so verification used `xcodebuild`.

## Evidence and limits

The corrected baseline confirms keyboard/composer overlap. It did **not** deterministically reproduce the user's intermittent blank opening. An early apparent reproduction used raw stored task/session payloads without the server's wire normalization and was retracted. Final tests use the normalized payload and require visible real transcript text.

An intermediate lazy-layout candidate stalled during a real drag with main-thread SwiftUI layout churn and a sampled 3.8 GB footprint. The final eager candidate completed the interactions and sampled 212.2 MB. These are diagnostic samples of the same fixture, not general performance benchmarks. Fourteen turns is the initial window; revealing history or using find can eagerly render more. Arbitrarily expanded histories and a physical iPhone were not performance-tested.

The native fixture exercises the real route and store with frozen backend-shaped history; live fetching and physical-device activation remain unverified. The simulator and its hardware-keyboard preference were restored after verification.

This is a local, unreleased implementation. It sits beside the preexisting uncommitted transcript/model extractions documented in the previous review. A standalone source commit would require including those earlier changes, so the exact five-file correction is preserved as a scoped patch; unrelated source is preserved.

- [Native review and measurements](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-chat-scroll/native-review.md)
- [Clean keyboard screenshot](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-chat-scroll/after-keyboard.png)
- [Scoped patch](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-chat-scroll/chat-scroll.patch)
- [Evidence, test logs, source hashes and independent review](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-chat-scroll/)

Detailed Xcode results and disposable harness builds remain outside the repository at `/tmp/jaz-ios-chat-scroll-20260914/`.

## Activity label follow-up

Augustinas requested desktop activity wording, larger text, and removal of “Working live.” The live-age suffix is omitted as requested; current desktop source still includes it. Activity labels otherwise follow the desktop's semantics.

| Before | After |
| --- | --- |
| Always `Working` beside `live, 1s ago` | `Thinking` or `Working` follows the latest own current-turn activity, with no live-age suffix. Quiet detail uses the desktop separator; stale warnings remain. |
| 12-point UI label, 11-point mono detail, 12-point warning icon | 16-point UI label and detail, 14-point warning icon; existing shimmer retained. Jaz's existing global type scale still applies. |
| Separate streaming fallback says `Working` in mono 12 | Desktop's `Thinking…` in UI 16. |
| Current operation snapshot discarded | Optional `acp_active_operation` reaches the label; reported compaction shows `Compacting`, and refreshed empty/omitted snapshots clear it. Older history cannot overwrite the current operation. |
| Coalesced thought text can retain an earlier array slot | Latest activity uses canonical timestamp/sequence ordering, so thought → tool → more thought restores `Thinking`. |

Latest validation: actual app build, native preview build and **25 focused tests pass with zero failures**. The production chat route was visually inspected in Thinking, Working and reported Compacting states using normalized RL Robotic Arm history. Independent review caught the interleaved projection-ordering bug; its exact regression now passes, with no remaining scoped code findings.

Compaction uses the existing snapshot-refresh boundary shared with desktop. This change does not add an operation lifecycle: starting compaction in an already-open chat can wait for a fresh snapshot before showing its label. Physical-device activation remains unverified. The standalone suffix formatter is committed; UI/model integration remains local beside the prior refactors.

This follow-up's [patch, final source hashes, screenshots and passing logs](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-chat-status/) record the latest source for the files it changes. [Thinking screenshot](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-chat-status/thinking.png).
