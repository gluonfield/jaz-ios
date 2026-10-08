# New Chat Effort — 2026-10-08

Request: show the actual selected reasoning effort when starting a thread on iOS.

- [x] Resolve the displayed effort from the selection, saved agent configuration or model metadata.
- [x] Use the same resolved value in the composer and picker, with concrete effort choices.
- [x] Verify configured defaults, model changes and explicit selections; build and commit.

| Before | After |
| --- | --- |
| Picker reads the empty override as Default | Picker shows and selects the active effort |
| Composer omits the model's advertised default effort | Composer resolves the default from backend model metadata |
| Menu includes an empty Default option | Menu lists the supported concrete effort values |
| Composer's accessibility value includes only the model | Accessibility announces the model and active effort |

Thread creation continues to use the existing override/inheritance contract.

Verification: the final Xcode simulator build and full suite pass (139 tests passed, three microphone tests skipped, no failures). The production picker was rendered and inspected with saved High and selected Extra high. The regression exercises configured effort, model aliases and advertised defaults, model changes, explicit choices, metadata becoming unknown, automatic reasoning and unchanged launch overrides. Missing metadata remains unknown rather than choosing an effort by its position in the options. `git diff --check` passes. Disposable captures and result bundles are under `build/new-chat-effort/`; the Xcode MCP tool was unavailable, so builds used `xcodebuild` with normal simulator signing.
