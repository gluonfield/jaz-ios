# iOS shimmer loading review — 12 September 2026

The iOS loading treatment follows desktop's `live-shimmer` in `frontend/src/renderer/src/styles/globals.css`: a soft band travels left to right across the complete status line, with a 100-degree gradient, 300% repeat size and eight-second linear cycle. Active status uses text without a busy icon. Thirty `ProgressView` sites and seven native pull-to-refresh indicators were replaced.

## Shared motion and refresh

| Before | After |
| --- | --- |
| Separate system spinner styles | `DesignSystem/LiveShimmer.swift` provides one shared modifier, clipped to the existing text/icon alpha with source-atop compositing. |
| No desktop shimmer or reduced-motion equivalent | Default desktop theme colors and timing; Reduced Motion and inactive scenes show static labels with no animation timeline. |
| An initial highlight disappeared on light button text | Explicit button colors receive a contrasting band derived from their resolved foreground. |
| An initial overlay brightened translucent labels | Compositing preserves the original foreground alpha, layout and accessibility content. |
| An initial gradient angle depended on label aspect ratio | Fixed 100-degree direction follows the desktop gradient. |
| Native refresh spinners | `ShimmerRefresh.swift` shows “Release to refresh” and shimmering “Refreshing…”, starts on release beyond the pull threshold, serializes work, and exposes a VoiceOver Refresh action. |
| Static skeleton rows | Existing skeleton geometry shimmers and exposes a single “Loading” accessibility label. |

## Activity and transcript

| Before | After |
| --- | --- |
| Agent-name working spinner | `ChatSupportingViews` displays one shimmering “Working” plus age line; stale warnings remain static. |
| Live-turn waiting spinner | `LiveTurnView` displays shimmering “Working”. |
| Thinking disclosure spinner | `ThinkingDisclosure` shimmers only its pending “Thinking” label; disclosure interaction remains intact. |
| Child-agent running spinner | `EventRow` shimmers the existing child-agent status text. |
| Artifact rendering spinner | `ArtifactCard` shimmers the backend-provided loading message. |
| Upload and running tool spinners | `TranscriptComponents` shimmers attachment labels and running tool summaries. |
| Active plan-step spinner | `PlanCard` keeps a static step marker and shimmers the active step text. |
| Plan implementation spinner | `PlanCard` shimmers the existing action label. |
| Permission submit and choice spinners | `PermissionCard` keeps action icons and shimmers pending labels. |
| Archive restore and plan-approval spinners | `ChatSupportingViews` keeps action icons and shimmers their pending labels. |
| Clarification send spinner | The existing arrow shimmers within the same control dimensions. |
| Thread-opening spinner | `TimelinePreparingView` displays shimmering “Opening thread”. |
| Earlier-history spinner | `ChatView` shimmers the existing load-earlier action. |

## Connection, navigation and voice

| Before | After |
| --- | --- |
| Connecting pulse dot | `RootView` shows shimmering “Connecting”; delayed server escape remains available. |
| Login and pairing spinners | `LaunchView` and `PairingWaitView` shimmer their status labels. |
| New-chat send spinner | `NewChatView` shimmers its existing send arrow without changing the button frame. |
| Project folder loading/adding spinners | `ProjectBrowserSheet` shimmers loading text and the add action. |
| Feed action spinners | `FeedView` shimmers existing action icons. |
| Thread-row busy spinner | `ThreadListView` shimmers the title while preserving shortcut geometry. |
| Native refresh in chat, project browser, archives, thread lists and changes | All seven sites use the shared shimmer refresh modifier. |
| File-preview spinner | `ThreadContextView` shimmers “Loading preview”. |
| Working context-step spinner | Existing static step marker and shimmering active text preserve actual work state. |
| Context action, operation and prompt spinners | Existing icons remain; pending action labels shimmer. |
| Rotating terminal refresh | `TerminalContextView` shimmers a stationary refresh icon and its connecting placeholder. |
| Voice connection status without loading treatment | `VoiceModeView` shimmers connecting/ending status text. |
| Voice ending spinner | The existing × shimmers within its unchanged end-call button. |
| Voice settings spinner | `LiveVoiceSettingsView` shimmers “Loading voices…”. |

## Validation

Three parallel agents covered transcript implementation/review, connection/context/voice implementation/review, and independent native visual/gesture verification. Source review preserves callbacks, disabled states, liveness decisions and warning semantics. The application test run passed 54 cases with zero failures or skips; simulator and unsigned device builds passed. No `ProgressView`, `UIActivityIndicator`, native `.refreshable`, or continuously rotating loading icon remains in application Swift sources. Disclosure rotations and decorative artwork are retained.

Three native UI tests passed: the real project-browser loading route; light/dark gallery, disclosure interaction and unchanged busy-button geometry; and ordinary-scroll, one completed refresh and duplicate-pull checks. Frame recordings and inspected contact strips show repeated left-to-right sweeps in both themes, including the light-theme send arrow. Two lossless Reduced Motion text crops taken two seconds apart are pixel-identical; the native setting was restored after verification. Evidence and fixture results are stored outside the repository at `/tmp/jaz-ios-shimmer-review` (`native-verified.xcresult`, `motion-analysis.json`, screenshots and recordings).

Shared components and patches isolated from earlier work are committed in `7a3e06d`. Transcript/new-chat integration remains local beside the existing uncommitted refactors. No release or physical-device install was performed.
