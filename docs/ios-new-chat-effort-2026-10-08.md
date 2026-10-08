# New Chat Effort — 2026-10-08

Request: show the actual selected reasoning effort when starting a thread on iOS.

- [x] Resolve the displayed effort from the selection, saved agent configuration or model metadata.
- [x] Use the same resolved value in the composer and picker, with concrete effort choices.
- [x] Verify configured defaults, model changes and explicit selections; build and commit.
- [x] Complete the requested thermo-nuclear review, fix findings and verify the final revision.

| Before | After |
| --- | --- |
| Picker reads the empty override as Default | Picker shows and selects the active effort |
| Composer omits the model's advertised default effort | Composer resolves the default from backend model metadata |
| Menu includes an empty Default option | Menu lists the supported concrete effort values |
| Composer's accessibility value includes only the model | Accessibility announces the model and active effort |

Thread creation follows the backend's override/inheritance contract. Saved agent effort continues across model changes when supported; an incompatible saved effort is replaced with the model's advertised default, or cleared when that default is unknown.

Verification: the final Xcode simulator build and full suite pass (139 tests passed, three microphone tests skipped, no failures). The production picker was rendered and inspected with saved High and selected Extra high. The regression exercises configured effort, model aliases and advertised defaults, model changes, explicit choices, metadata becoming unknown, automatic reasoning and unchanged launch overrides. Missing metadata remains unknown rather than choosing an effort by its position in the options. `git diff --check` passes. Disposable captures and result bundles are under `build/new-chat-effort/`; the Xcode MCP tool was unavailable, so builds used `xcodebuild` with normal simulator signing.

## Thermo-Nuclear Review

| Finding | Fix |
| --- | --- |
| P2: model changes could display a native default while the backend inherited a different saved effort; incompatible saved effort could fail launch | Preserve supported inheritance and send an explicit advertised fallback when needed; test the label against the actual creation request |
| P2: picker label, bindings and options were independent inputs; configuration repeated catalogue fallback rules | Give the picker its existing configuration and carry the advertised default alongside catalogue options; share the effort resolver between display and launch |

Production code is 21 lines smaller than the initial fix. No changed file crosses 1,000 lines. The icon remains an opaque 1024px RGB asset with the original desktop mark; no icon blocker was found.

The server contract was checked directly in desktop `backend/internal/acp/spawn_config.go`: omitted effort inherits the configured agent effort, including after a model override. Reintroducing the incorrect model-dependent inheritance through a compiler overlay builds successfully and makes the request-level regression fail (`Low` versus `High`). The overlay changes no production source. Review evidence is under `build/thermo-review/`.

Final review verification: 140 app tests passed, three microphone tests skipped, no failures. The app built with normal simulator signing; final production-picker captures show High and Extra high. Both requested changes and the review are complete, with no remaining scoped blocker. No dependencies or persistence changes were introduced; physical-device installation remains untested.
