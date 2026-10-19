# iOS Bot Chat Fast Open

Request ledger, 2026-10-19. Base: local main 8a996dc. Branch: jaz/ios-bot-chat-fast-open.

- [x] Measure Events and Opportunities and Jaz AGI with main backend and desktop branch backend: network, decode, store, render.
- [x] Recent-page loading, on-demand rendering, older-on-scroll with stable position; preserve live updates, keyboard behaviour and reopened bottom positioning.
- [x] Check compatibility with current backend.
- [x] Full tests, negative controls, hidden simulator/window and focus checks.
- [x] Thermo-nuclear review, resolve findings, rebuild; this focused change is ready to commit.
- [x] Stop owned processes, delete copied data, check disk and orphans.
- [ ] Await approval before merging. Never push or publish.

## Measured Result

Median milliseconds to open, three measured repetitions after one warm-up for each configuration:

| Chat | Before | Backend Change Only | iOS Change Only | Both Changes |
| --- | ---: | ---: | ---: | ---: |
| Events and Opportunities | 3,063 | 1,610 | 135 | 47 |
| Jaz AGI | 237 | 74 | 92 | 49 |

Rendering dominated Events: the original iOS view created 899 UITextViews on the original backend, and 363 on the filtered backend. The new opening window creates four in either case. The backend alone reduces the payload from 558,045 to 41,445 bytes for Events, and from 307,804 to 6,004 for AGI, and removes unnecessary earlier-page fetches.

Independent first-page stages, milliseconds (original backend → filtered backend):

| Chat | Network | JSON Decode | ThreadDetail Construction |
| --- | ---: | ---: | ---: |
| Events and Opportunities | 14.29 → 2.98 | 31.71 → 0.24 | 5.99 → 0.60 |
| Jaz AGI | 10.43 → 2.41 | 4.55 → 0.14 | 4.80 → 0.49 |

Inside the actual opening path, the original iOS store loads took medians 54/28 ms (Events/AGI) on the original backend, and 32/22 ms on the filtered backend. Remaining layout/render/scheduling time was approximately 3,014/212 ms and 1,578/53 ms respectively. With the iOS change these became 51/27 ms of store loading plus 83/65 ms of UI work on the original backend, and 17/16 ms plus 31/33 ms on the filtered backend. These are separately calculated medians, so columns need not add exactly. UI time is elapsed residual, not an instrumented CPU attribution.

## Implementation and Compatibility

- Render three recent entries initially, reveal eight older entries when the reader scrolls up, and fetch an earlier page only after the loaded entries have been revealed. A stable first-entry ID keeps live arrivals from displacing the visible window.
- Keep measured rows. Experiments with native LazyVStack and lazy markdown lost prepend/keyboard anchoring; the implemented lazy behaviour is incremental creation of rows on demand, without recycling rows already revealed.
- Preserve the visible row's measured lower edge across reveal/prepend. A small bot-local UIKit marker owns this adjustment; the shared scroll container and the reopen fix in 8a996dc remain unchanged.
- Pass the window's first ID to the existing scroll container, so revealing history is not animated as newly arrived content. Keep short recent windows above the composer when more history exists.
- Preserve overlapping event-only bot pages during refresh, including updated records and the older cursor. Disjoint history or a revision change replaces the old page.
- Use the existing messages endpoint and sequence cursors. The new backend automatically serves chat-only bot pages (14 events); no new query flag or minimum backend version is required. Older servers retain their larger payloads, with bounded fallback paging only when a page contains no visible conversation.
- Existing monochrome controls and native navigation are retained.

## Method and Evidence

Local main iOS base: 8a996dc. Backend snapshots: main 79b994ba3ba4714aae9c52a5f27c2e765c575984; desktop branch 30bb2143ccd8f8612f943f253374771dd4b0278e plus its saved working diff. Both used separate copies of the same database snapshot and the production SQLite/messages handler. Scratch probes exposed only history, minimal bot metadata/auth and an idle event stream; they could not start agents, routines or integrations.

Debug iPhone 17 Pro simulator, hosted real BotChatView/NavigationStack/stores at 402 × 874 points. No XCUITest/accessibility queries in timing windows. Final timing checks the actual last message is visible above the composer; the screenshot was inspected. Results describe warm local simulator opens, not app cold launch, a physical iPhone or remote-network latency.

Ignored evidence in `runs/fast-open/`: `baseline.log`, `final-visible.log`, `summarise.py`, measurement source, `full.log`, result bundles, `final-screens/`, window sampler logs and strict review. BuildProject MCP was unavailable; the build used xcodebuild with normal simulator signing and entitlements.

## Verification

- Full build-for-testing succeeded. Full suite: 186 tests, three existing microphone skips, zero failures (183 passed).
- Real view/store regressions cover initial paging, row-count reduction, reopen at bottom, short-window composer alignment, reveal/fetch anchoring, live refresh while reading and keyboard-size changes.
- Five negative controls compiled and failed with the intended diagnostics: eager opening (31 text views exceeds the limit), removed anchor restoration (visible message jumps 4,089 points), lost event-only history (oldest sequence 53 becomes 68), unnecessary earlier fetches, and top-aligned short history. Controls used a separate source copy; production files were never mutated.
- Full-suite, final-measurement and controls samplers recorded no Simulator windows and no focus changes. Simulator.app was never opened.
- Both database copies, the dedicated simulator, both DerivedData directories and temporary source copies/binaries were removed. A fresh process scan found no owned probes, test runners or xcodebuild processes. Free disk was approximately 14 GiB afterward. The main checkout still has only its original unrelated project edits.

## Review

Full thermo-nuclear self-review simplified the implementation to one stable window boundary and one reveal/fetch path, kept scroll correction local, required continuity in both populated history channels, retained retry errors, and fixed short-window alignment. No new dependency or shared scroll rewrite. All findings were fixed before the final full build/suite; no remaining blocking findings.

After approval: merge local main into this branch, rerun the suite, then merge into local main with `--no-ff`, preserving the unrelated project-file edits. No push, tag or publication is authorized.
