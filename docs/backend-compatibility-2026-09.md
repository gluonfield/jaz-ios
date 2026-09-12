# Backend compatibility review — 12 September 2026

Compared iOS commit `e8c5891` (25 July), its existing uncommitted changes, and backend `5d5e1964` plus the local voice follow-up work. Existing iOS changes were preserved; audit baselines are under `/tmp/jaz-ios-september-review/baseline/backend-audit`. This is a source and local-client review, not a production deployment.

## Corrected in this change

| Contract | Evidence | iOS correction |
| --- | --- | --- |
| Paged conversation history | `c792ab91`, 19 July; `backend/internal/httpapi/sessions/messages.go`: `/messages` defaults to 14 turns and returns `has_earlier`, `before_message_seq`, `before_event_seq`, `history_revision`, `latest_event_seq`. Cursor requests require the revision; compaction can return HTTP 409. | Decode and send cursors, load older messages, preserve loaded pages on overlapping refreshes, discard old revisions, resume SSE from the backend's latest sequence. This mismatch already existed at the last iOS tag. |
| Event projection | `c792ab91`; `backend/internal/sessionevents/projection.go` and `server/session_events.go`: a logical event has `projection_key` and `projection_op: append/replace`. Reconnection can replay a complete replacement. | Apply replacements by key, append only to the matching text run, retain separate runs, deduplicate replayed sequence IDs. Previously the client could concatenate a replacement onto text it already displayed. |
| Token accounting and context metadata | `1bac1df5` and `44212b53`, 7 August; `cdfc5f1a` and `cfdcedef`, 11 September. `storage.Usage` preserves provider counts; cache is detail within input, `total_tokens` is authoritative, and unknown context limits are omitted. `6c62c1e0`, 22 July explicitly removed guessed windows. | The active usage sheet uses one domain summary, honors a reported total, and otherwise sums input plus output. Cache counts are preserved even when larger than aggregate input. Removed a dormant model-name context-window heuristic. |
| Interrupted sessions after backend restart | `b321a0e1`, 10 September; `storage.StatusInterrupted` and `sessionrecovery/recovery.go`. | Identify interrupted rows and allow a new message to resume an interrupted thread even when an older local ACP snapshot still says running. Interruption stays control state. |
| Session metadata refresh | `server/server.go`: message invalidation is an `assistant` event; metadata invalidation is a `session` event. | Refresh a thread on the actual `session` event so model selection and usage changes reach an open screen. |
| Automatic reasoning metadata | `acp/model_capabilities.go`: `reasoning.automatic` describes provider-managed thinking. | Preserve this field and label the choice Automatic. Its `none` request value is the backend's explicit clear-inherited-effort sentinel; it does not switch off provider-managed thinking. |

## Additional backend features still outside this iOS change

These are additive capabilities rather than removed or renamed core endpoints.

- `2c8d5e40` (10 September) adds `agent_session` events with provider-owned config options, available commands, auth identity and notices. `PUT /v1/sessions/{session}/agent/config` accepts `{ "id": "<advertised option ID>", "value": "<advertised value>" }`. iOS still chooses agent/model/reasoning at creation; it does not expose the new in-session config menu.
- The same commit adds `agent_task` events, task usage and connection-lost state, plus `POST /v1/sessions/{session}/agent/tasks/{task}/stop`. `/overview` now returns `agent_events` beside threads and provider subagents. Native background-task inspection and individual task stopping remain desktop capabilities.
- iOS does not provide an agent-auth management screen or provider switching UI. Existing authenticated agent defaults continue to come from `/v1/settings/agents`. Pairing-device authentication is a separate, still-compatible contract.
- Archive search/pagination landed during this review in `89ad34e8`, merged at `7706c802`. The new list handler accepts optional `q`, `limit` and opaque `cursor`, returning `next_cursor` for requested pages. Omitting `limit` retains the full-list response, so current `/v1/sessions?archived=true&include_children=true` remains compatible. Search/paging UI remains an additive iOS gap.

## Contracts checked and retained

- Session creation, session/feed lists, attachment uploads, artifact events and existing preview registration routes retain the shapes consumed by iOS.
- Queue mutation still uses `{ "op": "append|delete|edit|reorder|steer", ... }` with stable queued-message IDs. `805e4085` (3 August) moved supported follow-ups to native harness steering behind the same queue-steer endpoint. The client retains that endpoint.
- New live voice uses the separately implemented `/v1/settings/voice`, `/v1/voice/connect`, `/v1/sessions/{session}/voice/transcript` and `/v1/sessions/{session}/agent/input` contracts introduced in `4bd3e8b0` (12 September).

## Verification

`jazTests/BackendCompatibilityTests.swift` exercises projection replacement/replay, distinct text runs, history cursor decoding/merging and revision changes, token accounting, automatic reasoning and interrupted-session resume. These fixtures follow the actual DTOs and event semantics above. All 11 compatibility tests pass within the full 54-test non-voice suite on iPad mini / iOS 26.5, with zero failures or skips (`Test-jaz-2026.09.12_15-44-00-+0200.xcresult`).

Simulator and unsigned device builds pass. Voice has 40 JavaScript and 8 native regression tests verified, including actual microphone capture and SDP through authenticated native signaling followed by deliberate rejection and cleanup. Native UI fixtures verify the connection screens, composers and voice controls in portrait/landscape. Live-provider connectivity and physical-device audio remain unverified; see `jaz/Features/Voice/VOICE.md` for the exact voice validation boundary. No release or real-device installation was performed.

The [parallel review](ios-refresh-review-2026-09.md) also found and fixed HTTP snapshot refresh duplication: compacted full text can retain `projection_op=append`. Latest-page refresh now replaces its prior snapshot and preserves separate older page chunks when the raw event boundary is unchanged. Changing that boundary uses the new cursor to reload earlier pages safely.
