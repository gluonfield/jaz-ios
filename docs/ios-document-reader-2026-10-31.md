# iOS document navigation

File links now open a full-height reader directly. Markdown renders headings, tables, math and images; embedded `jaz-artifact` fences reuse the existing sandboxed artifact renderer. Related documents push onto the native navigation stack. Files, Web preview and Overview are separate entries in the thread’s three-dot menu. Terminal, Changes and the five-tab context surface are removed.

The document menu offers source, reload and copy-path actions. Line references open source at the requested line. Relative links and images resolve from the document folder; heading links scroll within the reader. Failed initial loads offer retry, and failed reloads keep the document visible with an error.

## Implementing-agent self-review

Applied the thermo-nuclear review to the complete change, including callers and authenticated file loading. Replaced boolean/optional context state with a destination enum, split the 2,119-line view into focused modules, and deleted obsolete terminal/diff UI and fetch/cache paths. No new packages or permission changes.

Review fixes restrict heading IDs to document readers and expose reload failures when a cached document is already visible. Source rendering also keeps short files at the top and preserves long lines. No unresolved scoped findings.

## Verification

- Simulator build succeeded. The Xcode MCP build tool was unavailable, so verification used `xcodebuild`.
- Final native iPhone run: 24 tests passed, zero failures, including 10 document tests and existing Markdown, link, math and selectable-text coverage. Evidence: `runs/document-reader/review-tests.log` and `ReviewTests.xcresult`.
- Native iPad dark/large-text check: one test passed, zero failures. Evidence: `runs/document-reader/ipad.log` and `iPadTests.xcresult`. The subsequent review changes do not alter that layout.
- Native captures cover reading, nested documents, source, errors and embedded artifacts. The parent coordinator inspected the phone and tablet captures. Tests stayed headless; the final visibility check found no Simulator windows.
- Focused tests exercise rendered native views, activated links, anchor scrolling, authenticated image paths, source fallback, recoverable errors and artifact content security policy. Source/error assertions use on-device text recognition of native captures.

Physical-device and TestFlight verification remain outside this local change. Publishing is separate from the authorized local merge.
