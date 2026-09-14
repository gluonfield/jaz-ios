# iOS tool-row correction — 14 September 2026

Single tools now show their actual action directly, with one disclosure for available details and no leading category icon. The redundant “Used a tool” wrapper is removed. The backend also preserves the full tool payload for mobile history and live updates.

The earlier parity review missed the transport boundary: its component fixtures supplied fields that the mobile API discarded. The replacement verification uses captured events and separate real HTTP history/SSE regressions.

## Cause and reference

iOS correctly identifies itself with `X-Jaz-Client-Platform: mobile`. Two backend projections reduced ACP tool calls to `id`, `title` and `status`, removing `kind`, tool name, arguments, output and other provider fields. Actual Codex events commonly have no `tool_name` and rely on `kind`; a title such as `Bash` cannot recover the missing command or result. Both projections and their callers are deleted. Mobile and desktop now share the canonical serializer.

The current desktop `ActivityBlock`, `ToolCallContent`, `ToolDisclosure` and `toolPresentation` implementations were inspected alongside actual served frontend source. Desktop still has a generic summary for genuinely unknown calls. This correction promotes its useful per-call detail row to the primary iOS line, following the user's rejection of the redundant wrapper; it does not claim identical desktop singleton markup.

Hydration snapshots retain their existing event-owned history contract. The mobile header, pagination, authentication, prompts and native agent behavior remain intact.

## Before and after

| Before | After |
| --- | --- |
| Mobile responses discarded the fields needed for useful labels and results. | Saved history and SSE replay/live preserve complete canonical calls. |
| A singleton required opening a generic summary and then its actual row. | The actual tool title is the row; one tap opens its available details. |
| Summary rows carried redundant category icons. | Primary rows have no leading icon. Expanded multi-call details keep the desktop category rail; unknown calls get no generic icon. |
| Title-only calls offered an empty disclosure. | They show their actual title without a chevron when no detail exists. |
| Unknown groups said “Used tools.” | Multiple unknown calls show their count; known groups retain natural summaries. |
| Appending a second call could replace the singleton view and lose its open result. | The stable group owns group and call expansion through the transition. Collapse/reopen retains individual choices. |
| Singleton search indexed a wrapper and title; saved/live grouped search could count different text from the UI. | Rendering and indexing consume the same tool/artifact groups and order. Singleton labels appear once; group summaries and error offsets match their displayed rows. |
| The original visual fixture bypassed the mobile data loss. | A before build reproduces the rejected UI; the after build decodes captured canonical events into production native views. |

Running labels retain shimmer, with no spinner. Failure metadata remains static. Dynamic Type, Reduced Motion, raw Input/Output and existing callbacks remain supported.

## Review and validation

- Independent strict reviews found and resolved singleton expansion loss and grouped search-offset drift; no scoped source blockers remain.
- The backend removes 98 net production lines. The iOS correction removes 59 net production lines by sharing the actual display groups and row renderer. No touched production file crosses 1,000 lines; the largest is ToolRendering at 719.
- The actual app builds for testing with normal simulator signing and entitlements. The backend binary also builds with Go 1.26.0.
- Backend targeted history/event tests pass. Two new tests cover six cases: mobile and desktop history, replay and live SSE. Their race run passes. Running the new tests against the original implementation fails all three mobile cases while desktop passes.
- The SSE test waits for real HTTP subscription headers before publishing and verifies complete serialized-call equality. History and live tests also verify the source call remains unchanged.
- All 21 focused app tests pass: ToolRenderingTests 17 and ToolDisplayFindTests 4, with zero failures.
- Three native UI tests pass: direct single-event titles and one-step expansion in light/dark; grouped timeline details and singleton-to-group continuity; pending/failed rows with accessibility-sized text. The closed-singleton control stays closed, and collapse/reopen retains the previously open result.
- The before build reproduces the rejected generic wrapper. Final screenshots were visually inspected for primary-row icons, title wrapping, details, group hierarchy and large text. No activity indicators are present. The simulator was restored to its original Shutdown state.

## Delivery

Backend fix: `b9cb4c22` (`fix: preserve full tool payloads for mobile clients`). The new backend binary has been built locally; the running backend has not been restarted or released. Complete mobile details require activation of this backend fix as well as the updated iOS build.

The iOS integration remains alongside existing uncommitted transcript/model extractions. A standalone correction commit would require those earlier changes: HEAD lacks the full ACP tool model and shared transcript renderer, and adding the extracted files alone would duplicate existing declarations. Unrelated source is preserved. The exact corrective patch and source hashes are saved separately for review.

Evidence: [screenshots, patches and independent reviews](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tool-rows-correction/). Disposable native fixtures and Xcode results remain outside the repository at `/tmp/jaz-ios-tool-rows-fix-20260914/`.

Representative views: [before](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tool-rows-correction/before-single.png), [direct tool rows](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tool-rows-correction/after-single-light.png), [expanded group](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tool-rows-correction/after-grouped-expanded.png), and [retained result after another tool arrives](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tool-rows-correction/after-growing-group-expanded.png).

Restoring full results increases mobile transfer size. One bounded sample of 101 tools was 431,817 bytes as full compact JSON versus 103,465 bytes under the discarded projection. This is a payload observation, not a live latency measurement. Existing paging remains in place. Physical-device and activated live-backend checks have not been performed.
