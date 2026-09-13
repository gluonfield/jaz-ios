# Voice startup and input polish — 13 September 2026

Follow-up: the [independent thermo-nuclear review](ios-voice-input-thermo-review-2026-09-13.md) found and fixed a Mote transition jump and a false-positive shutdown assertion. Its final results supersede the corresponding animation/cleanup acceptance claims below.

The native audio interruption handler could end a voice conversation while WebKit was starting its own media session. Native code now requests microphone permission and leaves capture, playback, routing and interruptions to WebKit. A negative regression reproduces the old hang-up, and a separate local WebRTC peer now establishes a successful call through the production native/JavaScript bridge.

Desktop Jaz's blue Mote replaces the silver orb. Chat and New Chat have a 6 pt keyboard gap, and all three search surfaces share composer styling. Three parallel implementation/review scopes covered transport, character and inputs; the parent reviewed the integrated source and ran the final application suite.

## Voice ownership and evidence

| Before | After |
| --- | --- |
| Native code activated a second `AVAudioSession`, observed its interruptions and called `end()`. | Deleted that competing ownership and its cleanup state. WebKit owns media; native lifecycle still closes the call on explicit End or app backgrounding. |
| Startup published its pending-start flag before microphone permission completed. | Startup is admitted after permission succeeds, retaining cancellation and disposal guards. |
| Signaling-failure and mocked-peer tests established cleanup but never a connected media call. | An independent localhost peer exercises the actual bundled document, native authenticated signaling, microphone, remote audio and data channel. Its SDP response uses the backend's real HTTP 201 semantics. |
| Native interruption could change a listening call to off. | A deterministic notification regression fails on the old code and passes after removing the native hang-up observer. |
| Successful connection had no executable acceptance check. | The connected test requires nonzero inbound/outbound audio packets, microphone-track disable/enable, speaker-element mute/unmute, continued connection and explicit End releasing capture. |

[WebKit's iOS audio-session implementation](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/platform/audio/ios/AudioSessionIOS.mm) establishes its ownership and differing simulator/device categories. This supports the ownership diagnosis; the user's physical OS interruption sequence was not captured. Simulator capture-state requests preserve connection, but do not establish physical audio interruption or sample-level muting behavior.

The reusable peer is `jazTests/LiveVoice/peer_fixture.py`; usage is documented in `jaz/Features/Voice/VOICE.md`. It binds to localhost, receives frames in memory, writes no audio and contacts no provider. Its Python dependencies are pinned. The connected test explicitly skips without the configured peer or microphone grant; **the final run configured both and skipped zero tests**.

## Character

| Before | After |
| --- | --- |
| Silver sphere unrelated to Jaz desktop identity. | Native blue `#2f8de3` Mote with warm white `#f4f2eb` eyes, using the desktop's actual body/eye contours. Deleted the old orb. |
| Layered grain/gradient animation. | Three cached native paths, 30 Hz gentle motion and compatible contours for interruptible body/eye morphs. Existing input level supplies slight scale. |
| Orb activity visuals. | Five existing native states select listening, working, connecting, muted and error poses; off/ending rest. No new transport state or guessed speaking activity. |
| Reduce Motion passed through the screen. | Character reads native accessibility/scene state and pauses for Reduce Motion, inactive scenes, mute and error. One accessible image consumes no touches. |
| Orb in portrait and landscape. | Both screen branches use the Mote with existing controls and status. Included upstream MIT license. |

Actual compiled native paths match all 15 desktop body/eye contours within 0.00501 canonical points, accounting for desktop SVG rounding. All 45 normal-motion frames differ; all 45 Reduce Motion frames are pixel-identical despite level changes. Listening-to-working motion was visually inspected and measured: maximum body centroid step 0.82 px, eye step 1.76 px.

Source: desktop checkout `f03975f7`, `VoiceVisualizer.tsx`, `lib/voice/avatar.ts`, vendored Mote Studio `c299424bb192e5eb8720ad6dd8b1b75eaf19c5c7`. Full visual review and screenshots: [native Mote report](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260913-native-voice-character/RESULTS.md).

## Keyboard, search and controls

| Before | After |
| --- | --- |
| Chat's card touched the keyboard; New Chat had 4 pt vertical padding. | Chat adds 6 pt bottom padding; New Chat preserves 4 pt top padding and uses 6 pt below. Existing native keyboard avoidance remains. |
| Composer card chrome duplicated in two screens. | `jazInputSurface()` shares the existing 8 pt padding, 28 pt continuous radius, theme surface and 0.5 pt dim border across both composers and three search surfaces. |
| Chats used a separate system toolbar search field. | Custom composer-style dock with 12 pt outside horizontal margin, 4 pt top and 6 pt bottom spacing. A stable host preserves the field while results change. |
| In-thread Find had a flat background and separator; Quick Switcher used asymmetric flat padding. | Shared rounded surface, 12 pt horizontal and 6 pt vertical outer spacing; removed Find's separator wrapper. |
| Search fields used 14/15 pt type and inconsistent inner spacing. | All three use 18 pt system text, theme ink and 2 pt inner spacing. |
| Magnifiers differed in weight, color and size; Quick Switcher changed color on focus. | 21 pt regular ink magnifiers in 44 pt frames, hidden from accessibility as decoration. |
| Clear/navigation/close glyphs were smaller with 40 pt targets. | 15 pt semibold ink glyphs, 44 pt rectangular hit areas and explicit action labels. |
| Find count used 11 pt mono text and 42 pt minimum width. | 12 pt medium system text with tabular digits and 32 pt minimum width. |
| Chats New Chat used toolbar tint. | 36 pt ink circle and inverse plus glyph inside a 44 pt target, retaining press feedback and Cmd-N. |
| System search supplied clear/cancel behavior. | Explicit clear retains focus; Cancel clears/dismisses, uses 18 pt ink text and a 44 pt target, and retains Escape. Plain search fields retain Search return key and disabled autocorrection/capitalization. |
| Initial custom search host used `safeAreaBar`, whose focus observation failed during native typing. | The dock owns its sole `@FocusState`; `safeAreaInset` preserves focus observation, Clear, Cancel and continued typing. No mirrored focus flags, keyboard observers or delayed-refocus workaround in production. |

Native measurements include the predictive strip: portrait Chat, multiline New Chat and Chats search all measure 539 pt keyboard top minus 533 pt card bottom = **6 pt**. Landscape Chat measures 198 minus 192 = **6 pt**. The measurement observer lives only in the disposable test fixture. Natural typing, delayed results, clear/continued typing, Cancel, New Chat navigation, in-thread match navigation/draft preservation and Quick Switcher focus all pass.

Full before/after review and captures: [input report](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260913-input-polish/RESULTS.md).

## Final verification and strict review

- **87 application tests passed, 0 failures, 0 skips**, including 15 native voice cases and the real connected-media test. Result: `/tmp/jaz-ios-voice-fix-2026-09-13/full-final-tests.xcresult`.
- **35 JavaScript tests passed**, with 152 assertions; bundled-document freshness check passed.
- **9 native UI tests passed**: four character tests and five input tests. Fixtures compile real production views and live outside the repository.
- Final simulator build-for-testing and unsigned device build passed. Logs: `/tmp/jaz-ios-voice-fix-2026-09-13/final-build-for-testing.log` and `final-device-build.log`.
- `git diff --check` passed. Existing Swift actor-isolation warnings remain outside this scope.
- Strict review found no remaining high-conviction structural regression in these changes. Deleting native audio ownership removes approximately 44 source lines; one shared input surface removes duplicated chrome; focus stays local; character rendering consumes existing authoritative state. No changed file crosses from below 1,000 lines to above it.

The final test fixture was stopped and task-owned simulator state restored. No backend code, provider configuration or authentication boundary was changed.

## Delivery state

Focused local commits: `17c538b` voice ownership, `9483210` Mote, `f4a0579` connected controls, `4f8f039` reusable peer/documentation and `5ca8da8` search/Chat spacing. New Chat's shared-surface and spacing integration remains in the existing uncommitted refactor, preserved in `/tmp/jaz-ios-keyboard-search-review/ui.patch`. The complete working tree is the source that passed the builds and tests; unrelated prior edits were preserved.

**Local implementation only.** No release, push or physical-device installation was performed. Live-provider availability, physical microphone/speaker behavior and activation on the user's iPhone still require a device smoke test with the new build.
