# iOS structural review — 12 September 2026

The strict review found and repaired concrete voice and New Chat failures, removed duplicate state ownership, and strengthened the queue request contract. Four parallel review scopes covered voice, login/New Chat, chat/composer/queue/message actions/shimmer, and backend/store compatibility. Independent cross-review found no remaining blocker in these changes.

## Findings and repairs

| Finding | Before | After |
| --- | --- | --- |
| Duplicate voice persistence ownership | JavaScript and Swift each batched and retried transcripts. An integrated negative test observed two POSTs after a permanent 401 rejection. | The native outbox owns the protected journal, debounce, batch limits and retry. JavaScript emits transcript updates and their final flag. Permanent rejection retains the journal until explicit reconnect. |
| Voice settings errors shared transport state | An ordinary voice state event erased a failed settings load, leaving a false loading state. Reproduced through the bundled document and native client. | Settings load/save state and errors have their own owner. Transport updates cannot erase settings or persistence failures. |
| Composer reset protocol duplicated view ownership | Ten fields, two UUIDs and repeated late-result guards manually moved state between conversations. | Both actual callers key the stateful composer by its draft identity. Existing preferences restore text; transient attachment/Plan/error state belongs to one view. Net 21 fewer lines. |
| Queue operations allowed invalid shapes | A string operation plus optional ID, ID list and message required fallback branches in the store. | An enum carries exactly the associated values for append/delete/edit/reorder/steer; an exhaustive encoder preserves the backend wire contract. Existing optimistic updates, serialization and rollback remain. |
| Obsolete voice path remained after replacement | Unused recorded-clip orchestration, transcription/speech repository methods and DTOs remained beside continuous voice. An unused refresh callback/counter path also survived. | These paths are deleted. Chat still refreshes when voice closes and receives backend events. |
| New Chat consumed missing metadata as an empty snapshot | An initial failed metadata request cleared the requested project and marked initialization complete. | Reconciliation waits for a successfully loaded settings/projects snapshot. A successful empty project list remains authoritative. |
| Reasoning picker mixed an override with its resolved label | Selecting Default wrote an empty override but the picker read back the inherited effort. | Direct bindings expose the raw selection; the separately resolved effort still supplies display and provider behavior. Four identity-only binding wrappers were removed. |
| First-message completion owned mutable screen state | A failed first queue write lost the created thread ID. Older completion could clear later typing or navigate after leaving. | A captured submission owns its created ID and route lifetime. An unchanged retry reuses that ID; changed input starts a new submission. Later drafts survive, and abandoned creation cannot advance to queue or navigation. |

The metadata, reasoning-picker and first-message ownership issues were inherited from the earlier New Chat implementation. The duplicate writer and shared voice-settings error were in the new continuous-voice implementation. The typed queue change removes invalid representable states; the review did not find the current UI sending an invalid operation.

Login/authentication, native queue design/reordering, message preview/selection and shimmer received source review without another concrete blocker. Their earlier interaction verification is recorded in [backend compatibility](backend-compatibility-2026-09.md), [shimmer](ios-shimmer-review-2026-09.md), [queue](ios-queue-review-2026-09.md) and [message menus](ios-message-menu-review-2026-09.md).

## Structural result

Voice production source is 75 lines smaller, excluding tests, documentation and generated HTML; the generated document is another 81 lines smaller. New Chat adds one 75-line submission owner while deleting view wrappers, for a net 74-line increase across that scope. This gives the create/queue lifecycle one explicit owner instead of spreading additional guards through the view.

No handwritten file newly crossed 1,000 lines. Comparing the session baseline `e8c5891` with the complete current worktree, `NewChatView` shrank from 1,720 to 665 lines, `ChatView` from 2,178 to 1,264, `Models` from 1,110 to 635, and `MarkdownText` from 1,878 to 1,007. These totals include the preexisting uncommitted decomposition and are not attributed solely to this review. `ThreadContextView` remains large at 2,119 lines, down from 2,213. The bundled voice HTML is generated from small source modules and is checked for consistency.

Existing default-MainActor isolation warnings in the transcript/domain code remain; the preceding message-menu build contains the same warning family. The project currently compiles in Swift 5 language mode. A Swift 6 migration still needs to resolve those boundaries.

## Verification

- Final complete application suite: **85 passed, zero failures, zero skips**. Result: `/tmp/jaz-ios-september-review/DerivedData/Logs/Test/Test-jaz-2026.09.12_17-19-44-+0200.xcresult`; extracted summary: `/tmp/jaz-ios-thermo-review/final-test-summary.json`.
- Continuous voice: **35 JavaScript tests**, generated-bundle consistency, and **13 native tests** pass. Native coverage includes real microphone capture through authenticated signaling and intentional rejection cleanup; actual bundled transcript events, 204 responses, permanent rejection, batching, final/close flush, late updates, durable retry after dismissal, credential replacement and settings-error isolation.
- Composer: **six native UI scenarios** pass, including same-conversation attachment sending, A/B/A draft restoration, Plan reset, delayed attachment/error isolation and an unkeyed negative control that reproduces leakage. Evidence: `/tmp/jaz-ios-composer-identity-review/native-identity-v6.xcresult` and `RESULTS.md`.
- New Chat: **six native UI scenarios** pass against the real view and stores, covering delayed-send typing, navigation away/back, unchanged retry, changed-model creation, voice-launch abandonment and the actual Default reasoning picker. Evidence: `/tmp/jaz-ios-thermo-login/native-final.xcresult` and `native-final.log`. Six repository tests additionally cover the metadata and HTTP lifecycle contracts.
- Final simulator build/test and unsigned physical-device-target build pass. `git diff --check` passes.

An initial full test invocation incorrectly disabled simulator signing; seven Keychain-dependent authentication tests failed while 78 passed. Restoring normal simulator signing produced the final 85/85 result. No product change was made to bypass those checks. A redundant simulator clone logged a launch error during the successful final run; the completed result bundle records all 85 tests passing.

Voice negative controls and final logs are in `/tmp/jaz-ios-thermo-voice/`. Native fixture corrections stayed outside the repository. Tests use controlled backend responses; they establish client behavior rather than live-provider availability or physical-device audio quality. The photo-library picker was not separately exercised in this review.

## Local delivery

Focused commits: `f605a9c` (single voice persistence owner and independent settings errors), `bfed01f` (composer view identity), and `68d7da0` (typed queue contract and encoding tests). New Chat and remaining store/dead-code integrations stay with the existing uncommitted refactor. Scoped review patches and baselines are preserved under `/tmp/jaz-ios-thermo-review/` and `/tmp/jaz-ios-thermo-login/`.

No backend change, release, push or physical-device installation was performed. Temporary UI apps are stopped; temporary simulator permission/settings changes were restored.
