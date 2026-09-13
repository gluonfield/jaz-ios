# Agent, model and project picker redesign

All existing selection sheets are presented by NewChatView. Agent/project selection stays above the composer and model selection stays inside it. This change updates those sheets without adding another switching surface.

## Typography and hierarchy

| Before | After |
| --- | --- |
| Small agent names followed by the same raw identifier | Scaled 18 pt names beside the existing brand marks; duplicate identifiers removed |
| Every model repeats its identifier and appears below a full reasoning-options section | Models lead the list; provider descriptions stay visible, identifiers disambiguate duplicate names, and all identifiers/aliases remain searchable |
| Reasoning occupies several list rows | A native menu shows the current effort, including the sole advertised Automatic/None choice for inherited settings |
| Small monospaced project paths and nested avatar plates | Scaled 18 pt names, 14 pt paths and simple folder marks/initials |
| Fixed-size typography throughout the pickers | Reasoning stacks vertically at accessibility sizes; decorative initials retain their icon size while names and paths scale |
| Model counts, usage instructions and redundant project captions compete with choices | Necessary choices, paths, errors and concise empty states remain |

## Surfaces and interaction

| Before | After |
| --- | --- |
| Bordered cards, colored selection fills and badge circles differ between sheets | Shared flat rows, quiet neutral selection, plain checkmarks, 16 pt outer margins and generous touch targets |
| Row styles duplicate geometry and feedback | SelectionPickerStyle owns the common treatment, with 0.96 press feedback that respects Reduce Motion |
| Different Done/back arrangements | Native sheet titles and matching Close controls; project refresh sits beside the parent-folder action |
| Native model search uses a different treatment | A rounded neutral field uses the same larger type scale, with a legible theme-aware placeholder, a 44 pt Clear action and interactive keyboard dismissal |
| Folder confirmation scrolls below folder contents | Use this folder stays above the bottom safe area, with a neutral primary button and existing shimmer during submission |
| Small parent-folder control and duplicate back action | A 44 pt parent-folder control and one toolbar back action |

## Behavior preserved

- Agent changes pass through the existing configuration binding, including model/reasoning reset and explicit-agent preference.
- Choosing the configured default model, including a default alias, clears the override; other choices retain the provider's canonical value.
- Search includes provider labels, values, aliases and descriptions. Reasoning selection keeps the sheet open; model and agent selection dismiss it.
- Project/default selection, metadata refresh, filesystem browsing, add-project errors and the asynchronous useFolder mutation retain their existing owners.

## Verification

The complete current app compiles, links, signs and passes strict signature verification. Xcode's orchestration remains blocked in its Clang capability probe; verification replays the prior actual compiler/linker/signing commands, adding the new source to temporary source/object lists. The ordinary synchronized Xcode project picks up that source automatically.

Independent source review found no remaining structural or selection regression. It caught an inherited Automatic/None caption issue, which was fixed without changing the backend-bound reasoning value. Native verification passes all four unique checks across their final relevant runs:

- Light/dark captures cover agent, model, project and folder browsing.
- Maximum accessibility text keeps selectors, Close and Use this folder reachable; reasoning labels stack and decorative initials retain their icon size.
- Actual agent/model selection, filtering, Clear, empty results, reasoning persistence and aliased-default serialization pass.
- Actual project selection/reset, folder navigation/parent/refresh, failed-add retry and the authoritative returned path in the create request pass.

The final confirmation bundle has three tests, zero failures and an ordinary `xcodebuild test-without-building` exit 0. The independent project behavior case passed in the preceding interaction bundle; subsequent changes affected only decorative initials and the model's accessibility layout. Fourteen native PNGs were inspected. Test metadata is supplied by a local URLProtocol fixture through the real NewChatView and SessionStore; this verification makes no live-provider or physical-device claim.

[Native overview](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260913-picker-redesign/picker-overview.png) · [Native verification](/tmp/jaz-ios-picker-redesign/native-verification.md) · [Independent source review](/tmp/jaz-ios-picker-redesign/REVIEW.md) · [Refinement review](/tmp/jaz-ios-picker-redesign/final-refinement-review.md)

The shared style is committed as `1490ebe`. The three sheet files were already untracked extractions amid a larger uncommitted refactor; their integration is left in that working tree. Scoped baseline, patch, compile logs and review are in `/tmp/jaz-ios-picker-redesign/`.
