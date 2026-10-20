# iOS System Integrations

## Request Ledger

- [x] Implement notifications for bot messages, chat replies and questions, including inline replies and opening the correct conversation.
- [x] Implement the Action Button: primary bot voice when configured, otherwise its chat; selectable bot/chat voice in Shortcuts.
- [x] Implement Dynamic Island and Lock Screen progress for bots and chats, with server push updates.
- [x] Implement background voice for bots and chats using WebKit's audio background mode.
- [x] Build, run the full verification suites and complete the thermo-nuclear self-review.
- [ ] Configure the operator's APNs signing key and exercise live Apple delivery.
- [ ] Complete physical iPhone Action Button, locked-screen microphone and AirPods acceptance.

## Scope

Approved by Augustinas on 2026-10-20. The iOS client and paired Jaz server participate in background delivery. The host and extension retain the existing local app version, 0.0.3. The main checkout's untracked shared scheme is preserved.

## Behaviour

| Before | After |
| --- | --- |
| Open a chat to read or respond | Native notifications open the right bot/chat, support inline replies and retain unsent replies for their original server |
| Open Jaz and select voice | Talk to Jaz is an Action Button/Control Center/Lock Screen control; Talk to Conversation selects a bot or chat in Shortcuts |
| Open Jaz to follow work | Live Activities show working, waiting, completion, errors and stale updates; tapping returns to the conversation |
| Voice ends on app background | The existing WebKit connection stays mounted with background audio and a voice Live Activity |

Use Notifications & Controls in the home menu. Assign Talk to Jaz in iPhone Settings. Apple push configuration is documented in the paired server's docs/ios-push-delivery.md.

## Verification

The full signed simulator suite passes: 201 tests, zero failures and zero skips, including real microphone capture and a local WebRTC peer. Simulator monitoring recorded no visible Simulator windows or focus takeover. The native settings switches were exercised and the rendered screen inspected. App Intents metadata is exported for the app and extension. A separate unsigned iPhone build passes compilation; this establishes compilation only.

The server's full backend suite, vet and 339 frontend tests pass. See its push-delivery document for backend verification and local transport controls.

The thermo-nuclear self-review kept WebKit as the audio owner, used Apple's OpenIntent/foreground contract for the control, separated activity, notification, intent and reply-journal responsibilities, and protected late replies and activity links against server switching. It removed an unused background capability and duplicate notification policy checks.

Live APNs credentials and physical-device acceptance remain open. Simulator media tests establish connected media and lifecycle cleanup; they do not establish locked physical-iPhone capture, AirPods routing or a physical Action Button press. No release or shared backend restart is included.

Local verification artifacts are ignored under runs/system-integrations/.
