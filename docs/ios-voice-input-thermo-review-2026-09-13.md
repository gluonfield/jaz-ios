# Independent voice/input thermo-nuclear review — 13 September 2026

**Two confirmed findings fixed. No remaining confirmed blockers in the reviewed changes.**

Scope: the voice, Mote, search and keyboard changes from `2789426` through `db18235`, including their integration with the current working tree. Three reviewers examined another agent's implementation; the parent audited the connected-media fixture and integrated fixes. Earlier uncommitted backend, transcript, queue and New Chat refactors were preserved.

## Findings and repairs

### P2 — Mote state changes skipped outer-transform animation

`LiveVoiceCharacter` applied its activity spring before rotation, drift and input scale. Those outer transforms jumped when activity changed. The earlier fixture's changing input level incidentally animated them, hiding the defect. Constant-input capture exposed both a late listening-to-working jump and a peak-level mute jump.

The fix moves the existing activity animation below the three transforms. It adds no clock, state, branches or geometry changes.

| Actual native capture | Before | After |
| --- | --- | --- |
| Late working transition, maximum body/eye movement per 30 Hz frame | 4.02 / 4.17 px | 0.89 / 1.25 px |
| Peak-level mute, maximum body/eye movement per frame | 7.14 / 8.40 px | 1.00 / 2.32 px |
| Peak-level mute, maximum body-size change per frame | 27 px | 8 px, distributed through the existing spring |
| Reduce Motion with changing input level | 45 identical frames | 45 identical frames |

Each transition uses 45 painted native frames. State/accessibility wiring passes through the actual voice screen across all five states. Evidence and analysis: `/tmp/jaz-ios-character-independent-review/REVIEW.md`.

### P2 — Shutdown acceptance test could pass with a live microphone

The connected test checked `peer.getSenders().every(...)` after closing the peer. WebKit then returned an empty sender list, so the assertion succeeded without inspecting the microphone track.

A native negative control deliberately replaced the captured track's `stop()` with a no-op. The old assertion returned `true`, sender count was zero, and the retained microphone track remained `live`. The revised assertion failed as intended. The test now retains the actual audio-track references while connected and requires their final state to be exactly `["ended"]`.

This repairs the test's acceptance condition. It does not establish a production microphone leak; the negative control deliberately disabled the production cleanup operation. The override exists only in temporary evidence and was removed before the positive run.

Evidence: `/tmp/jaz-ios-thermo-followup-2026-09-13/cleanup-negative.log`, `cleanup-negative.xcresult` and the paired positive/negative test-source snapshots. A separate reviewer approved the final minimal test delta.

## Investigated and retracted: focused-search Cmd-N regression

The conditional New Chat/Cancel presentation raised a concern about shortcut ownership. Initial native testing passed Cmd-N while unfocused and failed while search held focus. Candidate stable command registrations did not change the result. Cmd-A and existing Cmd-K controls passed in isolation, but Cmd-A became inconsistent in the combined run.

A source-copy control restored the pre-change native toolbar and reproduced the same focused Cmd-N and Cmd-A failures. This probe cannot attribute the behavior to the new search design, so the reviewer retracted the regression finding. Both candidate patches were removed; product search source byte-matches the review baseline. No speculative command workaround remains.

The existing five native input scenarios still pass: portrait/landscape keyboard spacing, delayed search results and Clear/Cancel, in-thread match navigation/draft preservation, and Quick Switcher. Hardware shortcut behavior while typing remains an inconclusive verification limit. Evidence: `/tmp/jaz-ios-search-thermo-review/native-toolbar-control.xcresult` and the review's current/candidate/control logs.

## Structural assessment

The native voice-ownership repair has no remaining high-conviction structural finding. Permission gating, document readiness, cancellation, End, disposal and explicit reconnect retain distinct and necessary ownership. WebKit remains the sole media owner; native code retains authentication and transcript persistence. No new transport mode or fallback was introduced.

The shared input surface earns its abstraction by serving five callers; search focus remains local to the dock. The Mote fix reuses its existing animation boundary. No change crosses the 1,000-line threshold: `ChatView` was already above it before this scope and is substantially smaller in the integrated tree. This review introduces no file split or generic framework merely to move complexity around.

## Verification and delivery

- **87 application tests passed, zero failures and zero skips**, including the connected-media case and direct microphone-track shutdown assertion. Final source has no candidate shortcut changes. Result: `/tmp/jaz-ios-thermo-followup-2026-09-13/restored-final-tests.xcresult`.
- Final simulator build-for-testing and unsigned-device build passed. Logs: `restored-final-build.log` and `restored-final-device-build.log` in the same evidence directory.
- The actual Mote screen state/accessibility check passed; both motion regressions were captured before/after, and 45 Reduce Motion frames remain identical. The five existing input checks also passed during the nonvisual command-candidate evaluation; search source was restored byte-for-byte afterward. Shortcut-control failures and their baseline reproduction are explicitly recorded above.
- `git diff --check` passed. The JavaScript bundle is unchanged by this review; its earlier 35-test pass and freshness check remain applicable and were not rerun.
- Local fixture processes were stopped and task-owned simulator state restored. No physical-device use or provider calls occurred.

Focused commits: `7d26a58` moves the Mote animation boundary; `728776b` strengthens the shutdown test. Together they change four lines and remove three across two files. The tested source is the complete working tree; earlier unrelated edits remain untouched. Physical iPhone audio, live-provider availability and activation remain unverified. No release or push was performed.
