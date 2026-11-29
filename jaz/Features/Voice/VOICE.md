# Continuous voice

The app declares the audio background mode and runs live voice natively through
`WebRTC` (`stasel/WebRTC`, `RTCPeerConnection` + `RTCAudioSession`) with no
`WKWebView` transport. A Live Activity identifies the bot or chat and whether
voice is connecting, listening, working or muted. A capture failure stops audio,
shows the reason in the Dynamic Island and ends the activity.

`StartJazVoiceIntent` (App Shortcut / Action Button / Siri) and `TalkToJazIntent`
(Control Center / saved shortcuts) use `AudioRecordingIntent` and
`LiveActivityIntent` to run in the Jaz app process in the background. They
request the Live Activity before opening the microphone and keep `perform()`
running through provider readiness and the first outbound microphone media.
Microphone access must already be granted. Tapping the activity opens the
running call in `VoiceModeView`.

`LiveVoiceSession` orchestrates the native Swift voice engine:
- Both entry points supply `VoiceAudioDevice` to WebRTC and start full-duplex
  audio using the active Core Audio route and sample rate. If VoiceProcessingIO's
  `AudioOutputUnitStart` returns `'what'`, the device keeps the audio session
  active and tries RemoteIO. The shortcut starts the unit inside `perform()`,
  before loading settings or negotiating SDP.
- Listening requires captured sample duration and outbound audio RTP packets.
  Those stats track audio levels and detect stalled capture even during silence.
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
  microphone permission run in parallel in the app. SDP offer creation overlaps
  snapshot loading and gives ICE up to two seconds to gather. The microphone
  watchdog starts when WebRTC connects and pauses if the media path drops.

Run `LiveVoiceNativeTests`, `LiveVoiceRelayTransportTests`, `SystemIntegrationTests`,
and `AppShortcutsMetadataTests` on an iOS simulator. For the live connected-media
probe against `aiortc`, start the local fixture in another terminal:

```sh
uv run jazTests/LiveVoice/peer_fixture.py
```

Set `JAZ_VOICE_TEST_PEER_URL=http://127.0.0.1:18761/offer` in the test runner's
environment and grant simulator microphone access to `jazresearch.jaz`.
