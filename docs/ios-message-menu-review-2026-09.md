# Message long-press review — 12 September 2026

Pressing and holding a user message or assistant answer now opens a native iOS context menu with a lifted message preview, Copy, Select Text and Share. The same interaction is wired into stored messages and live turns.

## Native interaction

| Before | After |
| --- | --- |
| Message text had no message-level actions | `MessageBubble` and `LiveTurnView` apply the shared `messageContextMenu` to user bubbles and assistant answer text. |
| Nested text selection claimed the long press | `MentionText`, Markdown prose, inline math prose, footnote markers and code use a scoped selection policy; selection remains enabled by default on other screens. |
| Copying was limited to individual text fragments | Copy uses the complete displayed message source, preserving Markdown, links and mentions. Assistant reasoning and tools remain separate. |
| No message action sheet | The system context menu supplies Copy, Select Text and the native Share panel. Copy confirms through the existing toast. |
| Whole-message actions could remove partial copying | Select Text opens a native selectable, noneditable text view with selection handles, Copy All and Done. A snapshot keeps ongoing streaming updates from replacing selected text. |
| No direct accessible message actions | Copy and Select Text also have named accessibility actions. |
| Automatic assistant previews lacked a solid surface; long answers shrank into miniatures | A rounded native preview preserves the source width, adds padding behind assistant text and crops tall content at 360 points. Copy and Select Text retain the complete message. |
| The separate iOS preview host could lose Markdown rendering dependencies | Preview text is rendered independently and receives the chat's environment, including theme and skill-link metadata. |

Attachment chips keep their own Open/Copy location/Copy name menus. Web links and code-block Copy retain their existing actions. Empty text does not introduce a blank message menu.

## Verification

Independent source review covered all four caller routes, nested selection, preview layout, copy payloads and selection state. The final application test run passed **73 tests** (65 ordinary tests and eight native voice tests), with zero failures. Simulator and unsigned device builds pass.

Eight native UI scenarios pass against the final preview build: two preview checks and six action checks. They exercise real text and bubble-padding holds; complete user/assistant/live Copy payloads; native selection handles and partial Copy; snapshot stability while streaming continues; native Share and dismissal; attachment/link actions; long-message copying; and the actual transcript container with a focused draft and scrolling. Light/dark previews were visually inspected.

Visual review caught and repaired a blank custom-preview proxy and missing Markdown environment in the separate native preview host. Early fixture failures were corrected using actual accessibility frames and native MenuItem/Cell types. Final evidence is `/tmp/jaz-ios-message-menu-review/native-preview-confirm.xcresult` (2/2) and `native-actions-confirm.xcresult` (6/6), with named screenshots and app/build logs in the same directory. No physical-device gesture test was performed.

The shared helper and standalone mention-selection change are committed as `81f6549`, with the independent preview renderer in `341eb25` and native-host environment fix in `826d6b7`. The remaining small caller/Markdown changes stay beside the earlier uncommitted transcript refactor; their scoped diff is saved at `/tmp/jaz-ios-message-menu-review/scoped-integration.patch`. No release or physical-device install was performed.
