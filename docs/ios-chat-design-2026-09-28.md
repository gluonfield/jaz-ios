# iOS chat transcript design pass — 2026-09-28

Augustinas reported many simultaneous "Thinking" labels, too much shimmer and image attachments that never loaded. The desktop thread view (`frontend/.../components/session`) is the reference.

## Changes

| Problem | Correction |
| --- | --- |
| Every thought of a running turn shimmered "Thinking" (an event's ACP state is the job state when recorded, so all read `running`), plus the liveness tail | Timeline thoughts never pend. The liveness tail is the single live line; the non-ACP live turn shows one pending thought or one status label |
| Tool rows, child-run links and active plan steps shimmered, including from stale recorded state | No shimmer; the tail says Working, icons carry plan state |
| Thought rows read "Thinking"/"Thought process" at 12pt, indented 4pt | Desktop "Thought", or Codex's own bold step title; title-only thoughts are static rows; same scaled 13pt row type as tools and "Worked for" |
| Image attachments showed as file-name chips | 180pt (single) or 104pt square thumbnails above the bubble, fetched from `/v1/sessions/{id}/attachments/{id}` with the device token, ImageIO-downsampled and cached; tap opens a zoomable, pageable viewer with share. Uploads are seeded so live turns render instantly |
| Markdown `![](path)` images were "Open image reference" rows | Loaded through `/v1/sessions/{id}/file?raw=1` (desktop parity), refreshed on thread open/pull-to-refresh |
| Uniform 18pt gaps made 40 activity rows sprawl | Desktop rhythm: consecutive thought/tool rows stack, 6pt to prose, 16pt between blocks, 28pt between turns; 16pt side margins |
| Liveness tail indented 12pt past the text edge | Aligned with the transcript |

## Verification

- 138 app tests pass (125 existing + 13 new in `TranscriptPresentationTests`).
- Seven native UI scenarios pass in a fixture app that hosts production `ChatView` against a local server running the backend's real `transcript.Service`/`MessagesHandler` over copied rows of three real threads (Codex NexArm with 8 photos and a PDF, Claude RL Robotic Arm, Claude quotation thread with markdown screenshots). Covered: running and completed turns, history scroll, expanded work, XL Dynamic Type, light/dark, viewer paging, zoom-pan without dismissal, drag-to-dismiss, inline markdown images.
- Before/after screenshots of the same states, the fixture sources and logs: `../.jaz-attachments/20260928-chat-design/`.
- An independent review found layout, find-highlight, retry, SVG, `+` encoding, cache staleness and viewer-state issues; all but two were fixed. Remaining: an artifact card's own "Rendering" shimmer can coexist with the tail, and an open viewer closes if its live bubble is replaced by the persisted message.

Not verified on a physical iPhone or against the live backend.
