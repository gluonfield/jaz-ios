# Continuous voice

`LiveVoiceSession` exposes native observable state. `LiveVoiceTransportView` mounts
the bundled WebRTC document; keep it in the view hierarchy at 1 × 1 points.
Native URLSession owns authentication, signaling, task requests, settings and SSE.
The document receives no backend credentials and cannot navigate to other pages.

The Web sources mirror desktop voice at backend commit
`228175589160317a769c87504a25a64b097d5df3` (12 September 2026): connection,
provider protocols, transcript assembly, ordered delegation and task-following.
iOS additions are the native bridge, audio permission handling, typed input,
observable transcript/level updates and a protected native transcript outbox.
The backend chooses the provider, model and voice; iOS sends SDP and chat context.

The document emits each transcript update once, with a `final` flag. The native
outbox owns the protected journal, 250 ms delta debounce, immediate final/close
flush, HTTP batch limits and retry. A permanent HTTP rejection
retains the journal and waits for explicit voice reconnection; transport state
cannot erase persistence or voice-settings failures.

Rebuild the checked-in document after editing Web sources:

```sh
bun jaz/Features/Voice/Web/build.mjs
bun jaz/Features/Voice/Web/build.mjs --check
bun test jazTests/LiveVoice
```

Run `LiveVoiceNativeTests` on an iOS simulator. Its microphone test requires an
explicit simulator permission grant to `jazresearch.jaz`; it exercises the actual
bundled document, microphone, authenticated signaling and failure cleanup.
Simulator tests cover secure file origin, real audio/data SDP, lifecycle, 204
writes and transcript recovery. Scripted-peer tests run the bundled document
through the native authenticated client to verify permanent rejection, debounce,
final/close flush and persistence after screen dismissal. They do not establish physical audio quality or
connectivity to a live provider. An attempted second local simulator peer reached
signaling but failed local ICE; it is not counted as a successful connected call.
