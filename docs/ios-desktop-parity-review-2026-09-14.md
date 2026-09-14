# iOS tool activity, links and New Chat — 14 September 2026

Correction after user review: the tool previews below bypassed the mobile API, which stripped tool calls to ID, title and status. These component checks did not establish the claimed end-to-end tool parity. The subsequent [tool-row correction](ios-tool-rows-correction-2026-09-14.md) repairs history/live transport and verifies captured events through the native renderer. The link and New Chat results below remain independently scoped.

The scoped changes pass independent strict review, the app build, 37 focused app tests and six native UI scenarios. Desktop's actual ActivityBlock, ToolCallContent, MessageMarkdown and Favicon implementations were the reference; temporary native fixtures exercised the production SwiftUI views.

## Tool presentation

| Before | After |
| --- | --- |
| Tool summaries and agent actions differed from desktop. | Consecutive ordinary tools share a natural-language summary; each native agent action gets its own row in original order. |
| Disclosure hierarchy lacked desktop's category markers and connected detail rows. | Category icons, trailing chevrons and a thin vertical connector follow desktop's hierarchy. Native targets are at least 44 points; labels support Dynamic Type. |
| Active calls lacked the matching presentation. | Running summary and call labels use the existing shimmer; failure metadata stays static and Reduced Motion remains supported. |
| Shell details repeated the command preview beside raw payloads. | The duplicate shell preview is removed; complete Input/Output and existing diff content remain accessible. |
| Web-result previews used generic identity markers. | Shared favicons, result titles and domains appear in the first three previews while the total count remains truthful. |
| Find indexing could diverge from newly grouped summaries. | Search indexing and highlight offsets follow the same group, header and raw-detail order. |

## Links and typography

| Before | After |
| --- | --- |
| Markdown web links had text only. | Website favicons precede linked labels, with desktop's globe fallback. |
| Links used a stronger color and resting underline. | They use desktop's primary color without the resting underline. |
| Local file links lacked a distinct marker. | A subdued file glyph identifies them; existing file and web callbacks remain connected. |
| Plain HTTP(S)/www mentions were ordinary text. | They become links. Code, email and bare domain-like identifiers retain their existing treatment. |
| Inline flow handled text and math. | It also handles complete linked labels, preserving surrounding text, math, find highlights and one favicon per anchor, including adjacent anchors with the same destination. |
| Foundation stripped formatting inside linked labels. | Its source-position metadata drives a bounded label reparse, retaining bold, italic, code, strike and surrounding emphasis. Edge code delimiters are included; an exact-character guard preserves the original label if recovery cannot match it. |
| Oversized flow children exceeded the row, and following punctuation could appear beside their first line. | Oversized children are remeasured within available width and reserve their wrapped row, matching the measured desktop link-box behavior. |
| Hidden Markdown destinations could advance visible find offsets. | Offsets advance over rendered characters. |
| Repeated favicon requests had no shared owner. | A bounded, per-host cache coalesces requests and remembers fallback results. Lookup sends the hostname only. |

## New Chat and project selection

| Before | After |
| --- | --- |
| Opening New Chat began with empty local choices and waited for refresh before reading cached metadata. | Cached settings and projects hydrate the view on appearance; refresh continues in the background. |
| Settings and projects were published only after both requests completed; one failure discarded the other result. | Each request publishes independently and retains prior data on failure. |
| Startup metadata waited behind thread history. | Metadata and thread history start independently. |
| Overlapping refresh callers duplicated requests. | One store-owned in-flight task serves concurrent callers; reset cancels it and rejects late updates. |
| An unloaded project list looked identical to a successful empty list. | Explicit readiness preserves the requested project until an authoritative response; initial submission cannot silently lose that project. |
| A late response could overwrite an explicit empty-project selection. | The canonical selection setter records intentional No Project and preserves it through refresh/failure. |
| The picker said “Default directory” and displayed MA/TN-style badges. | It says “No Project”; the entire badge column and its private implementation are removed. Nil-project submission is preserved. |

The delay diagnosis is established from actual call ordering. A native test opens the real NewChatView with both refresh responses deliberately held and verifies that cached Codex and Manufacturing are already visible. This does not claim a measured live-server latency improvement in milliseconds.

## Verification and review

- App build-for-testing succeeds with normal simulator signing and entitlements.
- 37/37 app tests pass: NewChatLaunchTests 11, ToolRenderingTests 13, MarkdownLinkTests 10, MarkdownMathParserTests 3.
- Six native scenarios cover tool expansion/raw details/web callbacks, link wrapping and routing, large link text, exact Markdown Copy and Select Text, project selection and warm New Chat, and accessibility-sized project selection. Five affected scenarios were rebuilt and rerun after the final link fixes; all passed.
- Light/dark screenshots were compared with rendered desktop components. The project sheet was also checked with large accessibility text applied inside the actual presentation.
- Three parallel implementers cross-reviewed the other areas under the thermo-nuclear review standard. Review caught and resolved the explicit No Project race, hidden-URL find offsets, Foundation label-format loss and ending-code source ranges. The final independent parser probe passes nine formatting/URL cases and six character-preservation controls.
- Tool fixture inputs were checked against desktop's actual Codex agent-call fixture. No provider metadata, prompts, authentication, tools or native agent behavior is changed.

The implementation keeps tool policy in ToolRendering, presentation in ToolActivityView, metadata ownership in SessionStore, and link parsing/style in the existing Markdown layer. No new file exceeds 1,000 lines. MarkdownText was already 1,007 lines at the task baseline and is now 1,010; this change adds only the inline-link dispatch. ToolRendering is 718 lines, ToolActivityView 295, SessionStore 768, NewChatConfiguration 258, and ProjectBrowserSheet shrinks from 415 to 355.

## Delivery state and evidence

Local implementation, not released. Favicon support is committed as `4995066`, after separately building an isolated HEAD plus exactly that patch. Independent startup prefetch is committed as `dc57033`. Tool and New Chat integrations remain alongside preexisting uncommitted source extractions; unrelated changes were preserved.

Screenshots and scoped patches are in [the evidence directory](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tools-links-new-chat). Representative views: [project picker](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tools-links-new-chat/projects-light.png), [expanded tools](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tools-links-new-chat/tools-light-expanded.png), and [links](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-tools-links-new-chat/links-light.png).

Disposable fixtures and Xcode results are under `/tmp/jaz-ios-tool-links-20260914/`. Physical-device and live-backend latency checks were outside this scoped verification.
