# Continuous voice

The app declares the audio background mode and runs live voice natively through
`WebRTC` (`stasel/WebRTC`, `RTCPeerConnection` + `RTCAudioSession`) with no
`WKWebView` transport. A Live Activity identifies the bot or chat and whether
voice is connecting, listening, working or muted. Closing voice, signing out or
a transport failure ends that activity and releases the audio session.

`StartJazVoiceIntent` (App Shortcut / Action Button / Siri) and `TalkToJazIntent`
(Control Center / saved shortcuts) request immediate foreground execution. They
queue the same primary-bot voice route, which Jaz consumes when its scene is
active. `VoiceModeView` resolves the primary bot on the current connection and
starts the same session used by the in-app voice button. A connected call can
continue after Jaz leaves the foreground.

`LiveVoiceSession` orchestrates the native Swift voice engine:
- `NativeWebRTCTransport`: activates audio through `RTCAudioSession` in the
  foreground (`.playAndRecord`, `.voiceChat`, hardware AEC), lets WebRTC handle
  interruption recovery, and controls user mute through the local track. It manages
  `RTCPeerConnection`, bounded fast ICE gathering (≤ 120 ms cap), remote track
  speaker muting, and audio-level polling from WebRTC statistics.
- `LiveVoiceSignaling`: `OpenAIVoiceSignaling` (`POST /v1/voice/connect` +
  `oai-events` data channel) and `ClaudeVoiceSignaling` (direct WebSocket relay
  to `/v1/sessions/{session}/voice/claude`, skipping redundant `/v1/voice/connect`
  and `/health` preflight).
- `LiveVoiceProtocol` / `LiveVoiceContext` / `LiveVoiceTaskStream`: native Swift
  transcript accumulation, unanswered-question admission, 480-byte UTF-8 context
  chunking, SSE event following, and diagnostics batching.
- `LiveVoiceTranscriptOutbox`: owns the protected journal, 250 ms delta debounce,
  immediate final/close flush, HTTP batch limits and retry. A permanent HTTP
  rejection retains the journal and waits for explicit voice reconnection.

Connect waterfall optimizations:
- `GET /v1/settings/voice`, `GET /v1/sessions/{session}/messages?turns=14`, and
  microphone permission run in parallel; SDP offer creation overlaps snapshot
  loading and sends after a bounded fast-ICE window (≤ 120 ms) rather than
  waiting up to 10 seconds for full multi-interface ICE completion.

Run `LiveVoiceNativeTests`, `LiveVoiceRelayTransportTests`, `SystemIntegrationTests`,
and `AppShortcutsMetadataTests` on an iOS simulator. For the live connected-media
probe against `aiortc`, start the local fixture in another terminal:

```sh
uv run jazTests/LiveVoice/peer_fixture.py
```

Set `JAZ_VOICE_TEST_PEER_URL=http://127.0.0.1:18761/offer` in the test runner's
environment and grant simulator microphone access to `jazresearch.jaz`.
