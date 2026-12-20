# Agent Working Notes — jaz-ios

This is the iOS client for [Jaz](https://github.com/gluonfield/jaz) and
[Jaz Cloud](https://github.com/gluonfield/jaz-cloud) (sibling checkouts
typically live at `../jaz` and `../jaz-cloud`).

## Backend compatibility mandate

- **Maintain full compatibility with both Desktop (`jaz`) and Cloud (`jaz-cloud`).**
  Every API client, `Codable`/`Decodable` DTO, SSE stream, and feature screen must
  work cleanly against **both** [gluonfield/jaz](https://github.com/gluonfield/jaz)
  (`RemoteSessionRepository`) and
  [gluonfield/jaz-cloud](https://github.com/gluonfield/jaz-cloud)
  (`CloudSessionRepository`).
- **Verify wire shapes against real Go structs and HTTP handlers — never rely on
  mocked JSON alone.** In particular, pay close attention to `json.RawMessage`
  fields (which serialize as JSON objects/arrays/`null`, not quoted strings — e.g.
  `runtime_ref_json`, `avatar`, `trigger`, `message`, `folder_grants`), `omitzero`
  timestamps, `nil` Go slices serializing as `null`, and shared bot file
  names `BOTS.md` and `MEMORY.md`.
- **Add contract-decoding tests grounded in real backend payloads** (see
  `jazTests/RealJazCloudContractTests.swift`) whenever changing DTOs or endpoints.

## Workflow

- **Commit incrementally as you go.** After each focused change set (one feature, one
  fix, one refactor step) that builds green, make a commit. Don't accumulate days of
  uncommitted work. Small commits are easier to revert and review.
- **Push completed work.** Commit and push completed, verified changes to
  `origin/main`; local commits alone do not reach Xcode Cloud or TestFlight.
- **Build before committing.** Use the `BuildProject` MCP tool from `xcode-tools`.
  If the project doesn't build, do not commit.
- **Don't commit Xcode user data.** `.gitignore` excludes `xcuserdata/` and
  `DerivedData/` — keep it that way.

## Verifying changes

- `BuildProject` (xcode-tools MCP) — full build, slowest, most authoritative.
- `XcodeRefreshCodeIssuesInFile` — fast per-file diagnostics, catches type errors
  and unresolved symbols without a full build.
- `ExecuteSnippet` — REPL-style code probing in the context of a file.

## Architecture orientation

- `App/` — root SwiftUI app entry, `AppShellView`, services container.
- `DesignSystem/` — `JazTheme` colors (OKLCh), `JazFont`, `JazSpacing`,
  `PressableButtonStyle`, panel helpers.
- `Domain/` — pure value types: `Models`, `Timeline`, `SessionEvents`,
  `SessionGrouping`.
- `Data/` — `RemoteSessionRepository` (Local `jaz`) and `CloudSessionRepository`
  (`jaz-cloud`): HTTP and SSE surfaces against both backends.
- `Network/` — `APIClient`, `DeviceAuthService`, `KeychainStore`, `DeviceIdentity`.
- `Stores/` — `@Observable` reactive state stores (Session, Connection, Navigation,
  Stream, Toast, etc.).
- `Features/` — view modules grouped by feature (`Chat`, `NewChat`, `Threads`,
  `Connection`, `Shell`, `Apps`, `Bots`). `Apps` hosts sidebar MCP apps through
  `mcp-app-host.html`; regenerate it with `bun jaz/Features/Apps/Web/build.mjs`
  (see `docs/ios-mcp-sidebar-apps-2026-10-10.md`).
  `Apps` also shows a plugin's own page (`PluginPageView`); a plugin's views in
  a thread open through `Chat/PluginViewPanel`. `PluginMarketplace` lists every
  plugin, connected ones first, and `PluginDetailView` holds one plugin's
  accounts, settings and disconnecting. `PluginStore` signs in through the browser
  sheet: the provider returns to `Network/LoopbackServer` on the phone, whose
  port goes to the server as `callback_port`, and the app forwards the answer
  with its own credentials (Google accepts only loopback redirects, and the
  phone's browser has no Cloud session). `Apps/Library` is the Artifacts
  library for published apps on a local server or Jaz Cloud (`AppLibraryView`,
  opened from the home menu, with pages and documents under its Artifacts tab
  and boards under Boards) and their
  viewer (`PublishedAppView`): a page runs in `ArtifactWebView` with
  `AppBridgeHost` answering its `window.jaz`, a document reads natively, and a
  board opens `Boards/BoardDetailView`. `AppLibraryStore` holds all three.
  `Transcript/AppDeliverableCard` is the card `create_artifact` leaves in a
  thread and in a bot's chat (Open, or the approval a held draft waits for in
  `AppApprovalSheet`; `Domain/AppDeliverable` reads the call as desktop's
  `appTool.ts` does), and `Apps/Library/SaveAsApp` adds Save as artifact to
  the widget sheet and the Markdown reader. Open goes through the
  `openPublishedApp` environment action of whatever shows the card.
  `show_widget` draws a widget inline in the transcript (`ArtifactCard`).
  `Shared/ArtifactDocuments` builds every widget and page document from jaz's
  `protocol/artifacthost` styles in `Shared/ArtifactHost`: `tokens.css` in
  every document, `widget.css` only in a widget (an HTML fragment or SVG).
  `scripts/generate_protocol_dtos.py` copies both from the pinned protocol.
  `Chat` draws spreadsheets and
  Word documents with desktop's views through `document-viewer.html`;
  regenerate it with `bun jaz/Features/Chat/Web/build.mjs` after desktop
  changes them (`--check` verifies; set `JAZ_FRONTEND_DIR` if the desktop
  checkout is elsewhere).
- `Shared/` — cross-feature view helpers (Markdown, attachments, mentions, toasts,
  tool rendering, etc.).

## Conventions

- Prefer Swift's `async`/`await` over Combine.
- 4-space indentation, PascalCase types, camelCase members.
- Use `@State private var` and `let` defaults. Avoid force unwraps.
- Use native iOS navigation chrome (`NavigationStack`, `.navigationTitle`,
  `.toolbar`) so swipe-back and iOS 26 Liquid Glass work for free. Don't draw
  custom headers when a real toolbar will do.
- Give a `Form` that holds switches `.toggleStyle(.systemGreen)`. The app tint
  is ink, which paints an on switch white. Menus go without it.
- Match the parent [jaz](https://github.com/gluonfield/jaz) frontend's UI semantics
  and [jaz-cloud](https://github.com/gluonfield/jaz-cloud) wire contracts
  (see `../jaz/frontend/src/renderer/src/...` and `../jaz-cloud/internal/control/...`).
  Agent identifiers, model IDs, reasoning-effort values, and API payloads must stay
  aligned with both backends so neither needs fragile iOS-only drift.

## Known follow-ups

- Per-agent model **provider switching** (e.g. opencode → openrouter | openai)
  isn't wired yet. The frontend uses `settings.acp_options[agent].model_provider_ids`
  and a dynamic OpenRouter `/v1/models` fetch — port both when needed.
- Brand SVGs from `../jaz/frontend/.../components/acp/AgentLogo.tsx` should be
  added as image assets so agents render with their actual marks instead of the
  SF Symbol approximations in `AgentCatalog`.
