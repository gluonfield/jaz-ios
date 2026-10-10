# iOS sidebar MCP apps — 2026-10-10

Request: show connected sidebar MCP apps, such as CRM and Tasks, in the iOS app, as desktop does.

- [x] List each connected server's sidebar app (`type: "global"` from `GET /v1/mcp/apps`) in the Chats burger menu (moved there from rows above Pinned at Augustinas's request).
- [x] Open an app full screen with native navigation; on iPad it fills the detail column.
- [x] Host apps the way desktop's `MCPAppFrame` does, and keep each app alive after it opens.
- [x] Verify against the live backend, build, run the unit suite and commit.

## Placement

The apps sit in the Chats burger menu, above Archived Threads, one item per app (server icon + title). The first version put them as rows above Pinned, following Jaz's phone web drawer; Augustinas rejected that placement on 2026-10-10. The store refreshes them on launch and with pull-to-refresh. `jaz://apps/{serverID}/{tool}` opens an app, mirroring desktop's `/apps/$serverId/$tool` route.

## Hosting

`MCPAppHost` loads `mcp-app-host.html` into a `WKWebView`. That page runs the official `AppBridge` from `@modelcontextprotocol/ext-apps`: the same 2.0.3 copy desktop ships, bundled from the desktop frontend's `node_modules`, so iOS adds no package. The app runs in a sandboxed `srcdoc` iframe (`allow-scripts allow-forms allow-popups`), as on desktop. Its tool calls go to Swift through a reply-capable script handler and then to `POST /v1/mcp/apps/{server}/tools/call`. Jaz holds the MCP session, so the page never sees a token. The host clears `_meta["openai/resource"]` on every call. Only the main frame's host document may message native code. The app's frame may load only its `srcdoc`.

Host context: `platform: "mobile"`, touch without hover, full-screen display mode, the iOS Jaz tokens as the spec's style variables, the system font, and the bottom safe-area inset. The app runs under the home indicator. Same-server `codex://`/`chatgpt://` plugin links open the target app at a path through `openai/deepLink`. Web and mail links open outside the app.

Server icons are SVG data URLs, which UIKit cannot decode. One off-screen web view renders each icon to PDF, which is drawn into a template image and tinted like SF Symbols. Menus cannot draw an icon while it loads, so the store renders the icons after each refresh. Until an icon is ready, or if rendering fails, the title's initial stands in, as on desktop.

Regenerate the host after desktop updates `@modelcontextprotocol/ext-apps`: `bun jaz/Features/Apps/Web/build.mjs` (`--check` verifies freshness; set `JAZ_FRONTEND_DIR` if the desktop checkout is elsewhere).

## Verification

- Live backend `127.0.0.1:5299`, paired through the app's own root-key registration on a throwaway iPhone 17 Pro simulator (iOS 26.5, headless). A UI test drove the installed app: tapped Customers, back, Tasks, back, Customers. After the move to the menu, a second UI test opened the burger menu, confirmed both items, and opened each app from it (`../.jaz-attachments/20261010-mcp-sidebar-apps/menu-*.png`). Customers showed CRM People (1,500 records); Tasks showed the CAS issue list; returning to Customers was instant, with its state intact. Screenshots: `../.jaz-attachments/20261010-mcp-sidebar-apps/`.
- Unit suite: 146 tests, 143 passed, 0 failed, 3 skipped (existing real-audio voice tests). New `MCPAppsTests` cover backend entrypoint decoding, the sidebar filter, plugin deep links and the `jaz://apps` route. Negative control: renaming the `server_id` key and the `apps` host made the decoding and route tests fail.
- Not verified: iPad split view, keyboard entry inside an app, a physical device.

## Follow-up

CRM and Tasks render their desktop two-column shell on a phone: their own sidebar always shows (`jaz-tasks` `AppShell` has no breakpoint) and squeezes the content. The host already reports `platform: "mobile"` and the phone width, so the apps can collapse their sidebar into a drawer on mobile without iOS changes.
