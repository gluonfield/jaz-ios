# Continuous voice

The app declares the audio background mode and keeps the mounted WebKit transport
alive when the scene backgrounds or the phone locks. A Live Activity identifies
the bot or chat and whether voice is connecting, listening, working or muted.
Closing voice, signing out or a transport failure ends that activity and capture.
Background microphone support follows WebKit's UIBackgroundModes handling:
https://bugs.webkit.org/show_bug.cgi?id=233419.

`LiveVoiceSession` exposes native observable state. `LiveVoiceTransportView` mounts
the bundled WebRTC document; keep it in the view hierarchy at 1 × 1 points.
Native URLSession owns authentication, signaling, task requests, settings and SSE.
The document receives no backend credentials and cannot navigate to other pages.
Native code requests microphone permission; WebKit owns audio capture, playback,
routing and interruptions. Do not activate a second native `AVAudioSession` or
translate its interruption notifications into a voice hang-up. WebKit already
[manages its own audio session](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/platform/audio/ios/AudioSessionIOS.mm),
including a different capture category on physical devices and simulators.

Desktop and iOS consume the same TypeScript engine: WebRTC, provider protocols,
transcript assembly, typed input, admission and task-following. `Web/main.js` and
`Web/bridge.js` supply iOS I/O, level/state updates and the native transcript sink.
The backend chooses provider, model, voice and instructions; platform hosts own
credentials and transport. iOS does not keep a separate engine implementation.

Claude signaling uses the connected Jaz desktop app's existing Claude sign-in.
Native authenticated requests check `/v1/voice/claude/status` and open
`/v1/sessions/{session}/voice/claude`; the backend forwards only that call's
commands and events through the desktop voice host. iOS owns microphone capture,
WebRTC audio and playback. Desktop cookies stay on desktop, and closing or
disconnecting a mobile call releases only its own desktop signaling session.
The backend, desktop app and iOS app must include this relay support.
The first approved desktop to connect retains relay ownership until disconnect;
additional desktops receive a policy rejection and cannot take over active calls.
Shared source and local transport tests do not establish live cross-device
Claude media acceptance.

The document emits each transcript update once, with a `final` flag. The native
outbox owns the protected journal, 250 ms delta debounce, immediate final/close
flush, HTTP batch limits and retry. A permanent HTTP rejection
retains the journal and waits for explicit voice reconnection; transport state
cannot erase persistence or voice-settings failures.

`Web/source.lock.json` pins the canonical Git commit, Bun version, shell hash and
generated document hash. The builder extracts that exact commit from a Jaz Git
repository into temporary project-local scratch; checkout HEAD and dirty files
are never build inputs. Imports resolve only inside that archive.

Set `JAZ_VOICE_SOURCE` to a local Jaz repository containing the pinned commit.
Rebuild after editing the shell, or explicitly adopt a reviewed canonical commit:

```sh
bun jaz/Features/Voice/Web/build.mjs
bun jaz/Features/Voice/Web/build.mjs --check
bun jaz/Features/Voice/Web/build.mjs --pin <full-canonical-commit>
```

Every app build checks pin metadata, the shell hash and the document hash without
needing the other checkout. The `jazTests` build phase additionally runs the full
source rebuild check and bridge/drift tests. Test builds require the pinned Bun
version on PATH or `JAZ_BUN` set to its executable; `test-without-building` reuses
that verified build. No separate iOS CI service is required for this enforcement.

Run `LiveVoiceNativeTests` and `LiveVoiceRelayTransportTests` on an iOS simulator.
The relay test uses a loopback WebSocket peer to check native authentication,
commands, events, cancellation and close without microphone or provider access.
The microphone test requires an
explicit simulator permission grant to `jazresearch.jaz`; it exercises the actual
bundled document, microphone, authenticated signaling and failure cleanup.
Simulator tests cover secure file origin, real audio/data SDP, lifecycle, 204
writes and transcript recovery. Scripted-peer tests run the bundled document
through the native authenticated client to verify permanent rejection, debounce,
final/close flush and persistence after screen dismissal. A native interruption
regression checks that an unrelated audio owner cannot hang up the WebKit call.

For the connected-media test, start the local fixture in another terminal:

```sh
uv run jazTests/LiveVoice/peer_fixture.py
```

Set `JAZ_VOICE_TEST_PEER_URL=http://127.0.0.1:18761/offer` in the test runner's
environment (Xcode scheme Test action or the generated `.xctestrun` file). Grant
the test app microphone access before running `LiveVoiceNativeTests`. The fixture
binds only to localhost, receives microphone frames in memory, emits a quiet
test tone and exchanges the provider's ready/close events. It neither contacts a
provider nor writes captured audio. Stop it with Control-C after testing.

The connected test requires a real data channel and nonzero incoming/outgoing
audio packets, verifies microphone-track enablement and speaker-element muting,
and checks that explicit End releases capture. WebKit capture-state requests also
preserve the connection; simulator coverage does not establish physical audio
interruption behavior. It skips with an explicit reason when the fixture URL or
microphone grant is absent. A second peer inside the same simulator WebKit
process failed local ICE; the separate fixture successfully completes the call.
This validates connected client media handling; live-provider availability and
physical-device audio quality require their own device smoke test.
