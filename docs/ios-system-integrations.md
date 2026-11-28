# iOS System Integrations

## Request Ledger

- [x] Implement notifications for bot messages, chat replies and questions, including inline replies and opening the correct conversation.
- [x] Implement the Action Button: primary bot voice when configured, otherwise its chat; selectable bot/chat voice in Shortcuts.
- [x] Implement Live Activities for bots and chats; apply the 2026-10-21 correction below to limit their visibility.
- [x] Implement background voice for bots and chats using WebKit's audio background mode.
- [x] Build, run the full verification suites and complete the thermo-nuclear self-review.
- [x] Complete the explicitly requested follow-up thermo-nuclear review and verify its fixes.
- [ ] Configure the operator's APNs signing key and exercise live Apple delivery.
- [ ] Complete physical iPhone Action Button, locked-screen microphone and AirPods acceptance.

## Scope

Approved by Augustinas on 2026-10-20. The iOS client and paired Jaz server participate in background delivery. The host and extension retain the existing local app version, 0.0.3. The main checkout's untracked shared scheme is preserved.

## Behaviour

| Before | After |
| --- | --- |
| Open a chat to read or respond | Native notifications open the right bot/chat, support inline replies and retain unsent replies for their original server |
| Open Jaz and select voice | Talk to Jaz is an Action Button/Control Center/Lock Screen control; Talk to Conversation selects a bot or chat in Shortcuts |
| Persistent work indicators occupy Dynamic Island | Active voice stays visible; newly completed bot/chat work briefly appears while Jaz is open |
| Voice ends on app background | The existing WebKit connection stays mounted with background audio and a voice Live Activity |

Use Notifications & Controls in the home menu. Assign Talk to Jaz in iPhone Settings. Apple push configuration is documented in the paired server's docs/ios-push-delivery.md.

## Verification

The current full signed simulator suite passes: 206 tests, zero failures and zero skips, including real microphone capture, a local WebRTC peer, API/store completion delivery and native ActivityKit expiry/legacy cleanup. Simulator monitoring recorded no visible Simulator windows or focus takeover. The native settings switches were exercised and the rendered screen inspected. App Intents metadata is exported for the app and extension. A separate unsigned iPhone build passes compilation; this establishes compilation only.

The 2026-10-20 server verification passed the full backend suite, vet and 339 frontend tests; this correction changes only the iOS client. See its push-delivery document for backend verification and local transport controls.

The thermo-nuclear self-review kept WebKit as the audio owner, used Apple's OpenIntent/foreground contract for the control, separated activity, notification, intent and reply-journal responsibilities, and protected late replies and activity links against server switching. It removed an unused background capability and duplicate notification policy checks.

Live APNs credentials and physical-device acceptance remain open. Simulator media tests establish connected media and lifecycle cleanup; they do not establish locked physical-iPhone capture, AirPods routing or a physical Action Button press. No release or shared backend restart is included.

Local verification artifacts are ignored under runs/system-integrations/.

## Follow-Up Review — 2026-10-20

Augustinas explicitly requested the thermo-nuclear review on 2026-10-20. Fixed findings:

- Serialise notification activation and sign-out cleanup so a late request cannot undo a newer setting or registration. Repeated callbacks for an unchanged Apple token do not enqueue another activation.
- Include installation identity in saved Shortcut entity IDs and links. Resolving the same conversation ID from another server is refused.
- Reconcile Live Activities synchronously, keep each registration's client and observer together, reuse stale activities, and retain pending close tasks until cleanup finishes. Cancel token observers independently of ActivityKit ending; cleanup must not join a token stream that can remain pending.
- Set an initial stale date so missing server updates become visible, and allow a failed initial token registration to retry on the next reconciliation.

The native regression fixture completes its real connection handshake before testing and drains system cleanup before invalidating its transport. Final evidence is native-full-thermo.xcresult; 126 screen samples recorded zero Simulator windows or focus takeover. APNs signing and physical-phone acceptance retain their open status above.

## Quiet Dynamic Island — 2026-10-21

- [x] Remove persistent work, waiting and stale-network indicators.
- [x] Preserve active voice activities and their conversation links.
- [x] Show a fresh bot/chat completion for at most ten seconds, with immediate dismissal on app exit, locking or user dismissal through ActivityKit's transient style.
- [x] End legacy work activities on startup, including while disconnected.
- [x] Run the full native suite and review the final change.

Completion uses the server's saved `completed_at` value. Opening Jaz, unchanged idle state and repeated refreshes do not announce old completions. When several conversations finish together, the latest completion takes the island; active voice has priority. This client no longer registers activity push tokens or runs background work progress. Normal background notifications retain the existing APNs setup requirement; completion islands are foreground notices. Push-to-start completion islands are outside this change.

Thermo-nuclear review: remove the token-observer/retry/ongoing-progress layer entirely, retain one ten-second completion timer, and use native transient dismissal so suspension cannot leave a completion pinned. Voice remains with its existing owner. No backend change or additional dependency is needed.

Final correction verification: `native-full-final.xcresult` passes all 206 tests with zero failures/skips. Native completion expiry passes for bots and chats, old/stale work is removed, active voice survives cleanup, and saved API timestamps reach ActivityKit through the production stores. An isolated compiler-overlay control extending the completion timer to sixty seconds fails the automatic-dismissal assertions for both conversation kinds. The production source was never mutated by the control and the final build uses normal compiler flags. The full-run screen monitor recorded 214 samples with no Simulator windows or focus takeover. The updated monochrome settings screen was rendered and inspected. Evidence is ignored under `runs/activity-visibility/`.

Review findings resolved: remove unused progress detail state with the ongoing-token layer; clear legacy work before connecting; send legacy deregistration only through its matching installation; preserve voice ownership and wait for native ended/dismissed state in lifecycle tests. Final review found no remaining structural blockers.

## Background Dictation — 2026-11-28

- [x] Start Dictation records to a bot without opening Jaz (`AudioRecordingIntent`, background mode).
- [x] A Live Activity shows the bot's face on the left of the Dynamic Island and the running time on the right; the system adds its microphone indicator.
- [x] Tapping the activity opens the bot's chat on the same recording, where a three-pill bar stops it into the draft or sends it.
- [ ] Physical iPhone acceptance: Action Button start while locked or in another app, microphone capture and transcription in the background, the island tap, and the expanded and Lock Screen controls.

| Before | After |
| --- | --- |
| Start Dictation opened Jaz on a sheet and recorded there | It records in the background; Jaz opens only on the first run, to ask for the microphone, or when iOS refuses the background start |
| Recording ended when Jaz left the screen | `BotDictationStore` owns the recording, so it continues across the Dynamic Island and the bot's chat |
| Cancel, meter and finish in a sheet | Stop keeps the words as the bot's draft; Send sends them; the expanded island and Lock Screen offer the same two actions |

A bot in another saved workspace cannot open its chat here, so it records in the sheet with the same bar. Live voice and the composer's own dictation hold the microphone: Start Dictation refuses while either listens, and the composer's microphone and voice buttons wait while a recording runs.

The Simulator has no on-device speech model (`SpeechTranscriber.isAvailable` is false), so capture and transcription run only on a device. Simulator checks use the real intent, store, views and Live Activity with a stand-in speech engine. `simctl io screenshot` needs `--mask=black` to include the Dynamic Island. Evidence is ignored under `runs/dictation-island/`.

## Action Button Shortcuts and Background Microphone — 2026-11-28

- [x] Jaz offers Start Dictation, Talk to Jaz and Open Primary Bot as App Shortcuts, so they appear under Jaz in Settings → Action Button → Shortcut and in Shortcuts search.
- [x] Start Dictation may start its Live Activity outside Jaz, which iOS requires before it opens the microphone there.
- [x] A microphone refused outside Jaz opens the app and records there instead of failing.
- [ ] Physical iPhone acceptance: Jaz listed in the Action Button picker, "dictation" found in Shortcuts, and a background start from the Action Button and from a saved shortcut.

| Fault | Cause | Fix |
| --- | --- | --- |
| Jaz missing from the Action Button picker | `JazShortcuts` sat in a file shared with the widget extension, so both bundles declared a provider and iOS registered every shortcut twice | The provider and its app-only intents live in `JazShortcuts.swift`, in the app target alone |
| "dictation" found Grok but not Jaz | Start Dictation was an action, not an App Shortcut | It is the first App Shortcut, with phrases naming the app |
| "Session Activation Failed" | `AudioRecordingIntent` alone may not start a Live Activity in the background, and without one iOS refuses the microphone | The intent is also a `LiveActivityIntent`; a refusal outside Jaz retries in the foreground |

`AppShortcutsMetadataTests` reads the built app's `Metadata.appintents` and fails if the widget extension declares shortcuts again or Start Dictation loses either system protocol. The Simulator keeps what it registered in `linkd.metadatastore.sqlite3` under the device's system data containers; its `appShortcuts` table shows one row per shortcut and the bundle each came from.

## Live Sessions Only in the Dynamic Island — 2026-11-28

- [x] Only a dictation and a voice call have a Live Activity. Finished, failed and waiting work is announced by notifications alone; the completion activity, its Settings switch and `ConversationActivities` are removed.
- [x] Dictation and voice share one row on the Dynamic Island and the Lock Screen: the bot's face, a muted timer or state over the bold name, and round controls.
- [x] Start Dictation claims the microphone before it prepares speech, and does not ask whether Live Activities are on before requesting one.
- [x] A background start that fails names the step and the system's error and code, in Jaz after it opens or in Shortcuts when it cannot.
- [ ] Physical iPhone acceptance: Start Dictation stays in the island; if it opens Jaz, the alert's step and code say why.
- [ ] Physical iPhone acceptance: a state as long as "Connecting" clears the camera housing in the expanded island.
- [ ] Decision: Talk to Jaz in the background needs a native voice transport (below).
- [ ] Decision: a Cloud workspace or a server without Apple push now announces no completion at all.

| Before | After |
| --- | --- |
| Finished work took the island for ten seconds while Jaz was open | Nothing; the server's push notification is the only completion alert |
| Voice showed a waveform and a text state | The bot's face, the call's running time, and Mute and End; the compact island shows the time, or a struck microphone when muted |
| A background dictation failure opened Jaz without a reason | The reason is shown: "The microphone could not open: … (NSOSStatusErrorDomain 561015905 '!pla')" |
| The Live Activity's failure was dropped, so the microphone was refused later | It is the reported failure |

`sessionActivity` in `ActivityViews.swift` lays out both activities; each widget states only its subject, status and controls. iOS offers an expanded island's leading region only the width beside the camera housing, so the face and lines take a set width (`ActivityMetrics.islandLines`) and the row drops `islandDrop` points so a state runs under the housing. The Simulator draws no housing, so that clearance needs a device.

Each face is drawn by the app into the group container's caches (`ActivityAvatar`) and named by its content, so one face is one file. Chats have no face and show a glyph.

Talk to Jaz still opens the app. Live voice captures through WebRTC in a `WKWebView`, and WebKit holds `getUserMedia` until its page is visible, so the microphone cannot open while Jaz is in the background. A call started in Jaz continues in the background with the same activity. Starting one in the background needs a native WebRTC or audio transport in place of the web view.

The Simulator cannot be locked without its window, so the Lock Screen card is checked as the banner an iPhone without a Dynamic Island shows for the same view. Evidence is ignored under `runs/island-background/`.
