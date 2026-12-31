<div align="center">

# Jaz for iOS

**Your agents, bots and apps, in your pocket.**

The native iPhone and iPad client for [Jaz](https://github.com/gluonfield/jaz) and
[Jaz Cloud](https://github.com/gluonfield/jaz-cloud).
It connects to a local Jaz server you run or to a Jaz Cloud workspace.

[![License](https://img.shields.io/badge/License-Apache_2.0-D22128?logo=apache&logoColor=white)](LICENSE)
![iOS](https://img.shields.io/badge/iOS-26.5%2B-000000?logo=apple&logoColor=white)
![Xcode](https://img.shields.io/badge/Xcode-26.5%2B-147EFB?logo=xcode&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-native-F05138?logo=swift&logoColor=white)
![Devices](https://img.shields.io/badge/iPhone%20%C2%B7%20iPad-universal-555555)
![Dependencies](https://img.shields.io/badge/packages-2-2EA44F)

</div>

Jaz splits client from server: the server runs agents, bots and routines and owns
your memory and workspaces, and clients are control surfaces. This app is the
mobile one. It reads the same threads as the desktop app and **must maintain wire
and feature compatibility with both [Jaz Desktop (`jaz`)](https://github.com/gluonfield/jaz)
and [Jaz Cloud (`jaz-cloud`)](https://github.com/gluonfield/jaz-cloud)** —
every API change, DTO, and feature must be verified against both backends' real
structs and handlers, not mocked JSON shapes alone.

## Contents

- [Features](#features)
- [Around the app](#around-the-app)
- [Local and Cloud workspaces](#local-and-cloud-workspaces)
- [Dictation, Shortcuts and the Dynamic Island](#dictation-shortcuts-and-the-dynamic-island)
- [Architecture](#architecture)
- [Build and run](#build-and-run)
- [Tests](#tests)
- [Generated web bundles](#generated-web-bundles)
- [Releases](#releases)
- [Third-party](#third-party)
- [License](#license)

## Features

| Area | What you get |
|---|---|
| **Workspaces** | Local servers over LAN or Tailscale, and Jaz Cloud workspaces. Both share unified Projects, with Cloud adding team visibility and a read-only Viewer role. |
| **Chats** | Threads sorted by project or date, with pins, search, archive and an unread Feed. A new chat picks the agent, model, reasoning effort and project folder, with Plan Mode and Worktree options. |
| **Transcript** | Streaming replies, thinking, tool activity, plan cards, permission prompts and questions. Queue follow-ups, reorder them or send one now. Find in thread. |
| **Bots** | Chats with one bot or a group of them, unread markers, a face editor, and each bot's agent and model. |
| **Bot Tasks** | A bot's tasks under *Waiting for you*, *In progress*, *Queued*, *Done* and *Stopped*. A task opens to its state, a short brief and its threads, with the full request behind *Full details*. |
| **Routines** | When each routine runs, its recent runs and *Run now*. A webhook routine shows its URL. |
| **Apps & Boards** | One library of published apps: *Interactive* pages, *Documents* and *Boards*. Search, filter by kind, and create boards. Sidebar apps and plugin pages open from the menu. |
| **Maps** | Places from the `show_map` tool or a `jaz-map` Markdown fence draw inline on a MapKit map, with pins numbered or marked by one character, place cards and *Open in Maps* for Apple Maps or Google Maps. |
| **Artifacts** | Artifacts run inline in a sandboxed web view, open full screen, and can send a prompt back to the thread. |
| **Documents** | Markdown with tables, highlighted code, LaTeX, diffs and images. Readers for PDF, spreadsheets and Word files, a workspace file browser and a web preview. |
| **Attachments** | Camera, Photos and Files. A file uploads the moment it is attached, with per-file progress and retry. `@` mentions files and `$` mentions skills. |
| **Voice** | Live voice conversations that keep running in the background, and on-device dictation in the chat composer. |
| **System** | Push notifications with inline reply, App Shortcuts, the Action Button, a Control Center control, Live Activities and `jaz://` links. |

## Around the app

```mermaid
flowchart LR
    L["Launch<br/>connect or scan a QR code"] --> H
    subgraph H["Home"]
        direction TB
        C["Chats"]
        B["Bots"]
        M["Menu"]
    end
    C --> T["Thread<br/>transcript and composer"]
    T --> S["Thread sheet<br/>overview, files, web preview"]
    B --> BC["Bot chat"]
    BC --> BP["Bot panel<br/>tasks, routines, activity"]
    M --> A["Apps"]
    A --> P["Page"]
    A --> D["Document"]
    A --> BD["Board"]
```

- **Launch.** The Jaz wordmark over a landscape drawing, with *Connect to a
  server* and *Scan QR code*. Saved servers are listed above them.
- **Home.** One navigation bar. The menu and the Feed sit on the left; the
  switch between Chats and Bots sits on the right, with a dot when a bot has an
  unread reply.
- **Menu.** Artifacts, when the server has an app library, then sidebar apps and
  plugin pages, Archived Threads, the current Server or Workspace,
  *Notifications & Controls* and Sign out.
- **iPhone and iPad.** Compact widths use a navigation stack. Regular widths use
  a split view with the list in the sidebar and the thread, bot or app beside it.
- **Bot panel.** Tasks, Now, Routines and Recent activity, then the bot's
  identity and agent settings. A group shows its members.
- **Artifacts.** A searchable library with shelves for *Yours* and *Shared with
  you*, under an Artifacts tab and a Boards tab. A board lays its apps out as
  tiles.
- **Look.** Light and dark themes share the desktop app's OKLCh colours. The app
  uses native navigation bars, toolbars and sheets throughout.

## Local and Cloud workspaces

Enter a server URL or scan a Jaz server's QR code. The app asks the
server what it is at `/.well-known/jaz-server` and signs in the way it answers.

| | Local server | Jaz Cloud workspace |
|---|---|---|
| **Reach** | HTTPS over LAN or Tailscale | The workspace URL |
| **Sign-in** | Server access token | OIDC in the system browser, with PKCE |
| **Saved** | Several, each renamable | One at a time |
| **Extras** | Local project workspaces on the server's disk | Unified Projects, team visibility, Viewer role, Cloud environments & paired machines |

- Tokens and session cookies are kept in the Keychain.
- A server behind [Teleport](docs/teleport-authentication.md) application access
  signs in with a Teleport account and Browser MFA.
- Chats, Bots and Apps work the same in both modes. `CloudEventMapper` turns
  Cloud threads into the same domain models a local server produces.

### Connect to your Mac over Tailscale

1. Connect your Mac and iPhone or iPad to the same tailnet, with MagicDNS and
   HTTPS certificates enabled. Open Jaz Desktop on the Mac.
2. On the Mac, run `tailscale serve --bg http://127.0.0.1:5299` for the default
   Jaz listener. Copy the HTTPS URL shown by Serve.
3. In Jaz for iOS, enter the Serve URL and use the `api_key` from
   `~/.jaz/auth.json` on the Mac as the access token.

See [Jaz for iOS over Tailscale](https://github.com/gluonfield/jaz/blob/main/docs/tailscale-mobile.md)
for setup, security and troubleshooting.

## Dictation, Shortcuts and the Dynamic Island

Jaz registers three App Shortcuts, so they appear under Jaz in the Shortcuts app
and in **Settings → Action Button → Shortcut**.

| Shortcut | What it does | Opens Jaz |
|---|---|---|
| **Start Dictation** | Records a message to a bot. Leave *Bot* unset for your primary bot. | Only on first run, or when iOS refuses a background start |
| **Talk to Jaz** | Starts live voice with your primary bot in the Dynamic Island. Requires microphone access and Live Activities. | No. Unlock if prompted. |
| **Open Primary Bot** | Opens the primary bot's chat. | Yes |

Two more actions are available when building a shortcut: **Send Message to Jaz**
sends text to a bot in the background, and **Talk to Conversation** starts voice
with a chosen bot or chat.

- **Dynamic Island.** Only a dictation and a voice call have a Live Activity.
  Both show the bot's face, a timer or state, and round controls: *Stop* and
  *Send* for dictation, *Mute* and *End* for voice. The Lock Screen shows the
  same row.
- **Dictation.** Tapping the recording opens the bot's chat on the same
  recording. *Stop* keeps the words as a draft; *Send* sends them. Speech is
  transcribed on the device.
- **Control Center.** The widget extension adds a *Talk to Jaz* control for
  Control Center and the Lock Screen.
- **Notifications.** Bot messages, replies and questions arrive as push
  notifications with inline reply, and open the right conversation. The server
  needs Apple push configured; see
  [`ios-push-delivery.md`](https://github.com/gluonfield/jaz/blob/main/docs/ios-push-delivery.md).
- **Vocal Shortcuts.** Assign a phrase to Start Dictation or Talk to Jaz in
  **Settings → Accessibility → Vocal Shortcuts**.

Start Dictation uses on-device **Telegram TinyASR** (Apache-2.0) and **Silero
VAD** (MIT). The default English pack (`en-es-it-pt`, 30.7 MiB gzipped) and VAD
(1.8 MiB gzipped) download on demand with SHA-256 verification and unload when
idle (0 MB RAM). Download, select, or remove additional language packs in
**Transcription** from the home menu.

## Architecture

```mermaid
flowchart TB
    subgraph App["jaz · app target"]
        direction TB
        F["Features<br/>SwiftUI views"] --> ST["Stores<br/>@Observable state"]
        SY["System<br/>intents, notifications, Live Activities"] --> ST
        ST --> DA["Data<br/>repositories"]
        DA --> N["Network<br/>APIClient, auth, Keychain"]
    end
    W["JazWidgets · extension<br/>Live Activities, control"] -.->|App Group| SY
    N -->|REST + SSE| LS["Jaz server"]
    N -->|REST + SSE| CL["Jaz Cloud"]
```

| Path | Role |
|---|---|
| `jaz/App` | App entry, `RootView` and the `AppServices` container. |
| `jaz/Features` | Views by feature: `Chat`, `Transcript`, `NewChat`, `Threads`, `Bots`, `Apps`, `Boards`, `Voice`, `Connection`, `Shell`. |
| `jaz/Stores` | `@Observable` state: sessions, streams, bots, the app library, uploads, navigation. |
| `jaz/Domain` | Pure value types: sessions, timeline, bots, tasks, routines, published apps, place maps. |
| `jaz/Data` | `SessionRepository` and its two implementations, `RemoteSessionRepository` and `CloudSessionRepository`. |
| `jaz/Network` | `APIClient`, server discovery, system-browser sign-in, Teleport, `KeychainStore`. |
| `jaz/System` | App Intents, App Shortcuts, notifications and Live Activity controllers. |
| `jaz/Shared` | Markdown, LaTeX, maps, artifact web views, attachments, mentions. |
| `jaz/DesignSystem` | `JazTheme`, `JazFont`, spacing, icons and motion. |
| `JazWidgets` | Widget extension: the two Live Activities and the Control Center control. |
| `jazTests` | Unit and hosted-view tests, with a stub backend. |
| `scripts`, `ci_scripts`, `release` | App Store automation and release versioning. |

Conventions and working notes for contributors and agents are in
[`AGENTS.md`](AGENTS.md).

## Build and run

**Requirements**

- Xcode 26.5 or later, with the iOS 26.5 SDK.
- An iOS 26.5 simulator or device.
- A running [Jaz server](https://github.com/gluonfield/jaz) or a
  [Jaz Cloud](https://github.com/gluonfield/jaz-cloud) workspace to connect to.

**Simulator**

```sh
git clone https://github.com/gluonfield/jaz-ios.git
cd jaz-ios
open jaz.xcodeproj        # choose the jaz scheme and a simulator, then Run
```

Or from the command line:

```sh
xcodebuild build \
  -project jaz.xcodeproj -scheme jaz \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/dd
```

**Device**

Set your own team under *Signing & Capabilities* for the `jaz` and `JazWidgets`
targets, and give both a bundle identifier your team owns. The two targets
share an App Group, which must read the same in:

- `jaz/System.entitlements` and `jaz/Simulator.entitlements`
- `JazWidgets/JazWidgets.entitlements`
- `ConversationEntity.suite` in `jaz/System/ConversationIntents.swift`

Push notifications also need the Push Notifications capability on your App ID.

Once the app runs, connect it as described under
[Local and Cloud workspaces](#local-and-cloud-workspaces).

## Tests

The `jaz` scheme runs `jazTests` on a simulator.

```sh
xcrun simctl list devices available       # pick a simulator id

xcodebuild test \
  -project jaz.xcodeproj -scheme jaz \
  -destination 'platform=iOS Simulator,id=<simulator-id>' \
  -derivedDataPath build/dd \
  -parallel-testing-enabled NO
```

Useful additions:

- `-only-testing:jazTests/PlaceMapTests` runs one test class.
- `-collect-test-diagnostics never` ends a failing run without the long
  diagnostics pass.
- Three `LiveVoiceNativeTests` skip without simulator microphone access and
  the local peer fixture (`uv run jazTests/LiveVoice/peer_fixture.py`); see
  [`VOICE.md`](jaz/Features/Voice/VOICE.md).

The App Store scripts have their own tests, which never contact Apple:

```sh
python3 -B -m unittest discover -s scripts/tests -v
```

`build/` and `runs/` are gitignored; keep derived data and logs there.

## Generated web bundles

Two views run web code shared with the desktop app. Each ships as a generated
HTML file that is checked in, so a normal build needs neither Bun nor the
desktop checkout.

| Bundle | Draws | Builder | Reads |
|---|---|---|---|
| `jaz/Features/Chat/document-viewer.html` | Spreadsheets and Word files | `bun jaz/Features/Chat/Web/build.mjs` | The desktop `frontend` folder with dependencies installed, `JAZ_FRONTEND_DIR` |
| `jaz/Features/Apps/mcp-app-host.html` | Sidebar MCP apps | `bun jaz/Features/Apps/Web/build.mjs` | The same `frontend` folder |

- Without `JAZ_FRONTEND_DIR`, the builders look for the Jaz checkout at
  `../../jaz` from the repository root.
- Add `--check` to either builder to verify without writing.
- Live voice no longer uses a web bundle; it runs natively over WebRTC as
  described in [`VOICE.md`](jaz/Features/Voice/VOICE.md).
- The document readers are described in
  [`docs/ios-document-reader-2026-10-31.md`](docs/ios-document-reader-2026-10-31.md).

## Releases

Xcode Cloud archives `main`. `ci_scripts/ci_post_clone.sh` stamps the app and
widget versions from `release/app-store.json` when archive versioning is
enabled. A gated GitHub Actions workflow can then submit eligible builds for
review. Both gates and the release notes are described in
[`docs/app-store-automation.md`](docs/app-store-automation.md).

## Third-party

- [Lucide](https://lucide.dev) icons, ISC: [`Lucide-LICENSE.txt`](jaz/DesignSystem/Lucide-LICENSE.txt).
- Live voice character, MIT: [`LiveVoiceCharacter-LICENSE.txt`](jaz/Features/Chat/LiveVoiceCharacter-LICENSE.txt).
- [iosMath](https://github.com/kostub/iosMath), MIT: Swift package used for LaTeX.
- [WebRTC](https://github.com/stasel/WebRTC), BSD-3-Clause: Swift package used for native live voice.

## Jaz Ecosystem

- [jaz](https://github.com/gluonfield/jaz) — Desktop and web apps and a local server for running AI agents.
- [jaz-ios](https://github.com/gluonfield/jaz-ios) — Native iPhone and iPad client for Jaz and Jaz Cloud.
- [jaz-harness](https://github.com/gluonfield/jaz-harness) — Multi-provider Go agent runtime and sandbox executor.
- [jaz-plugins-official](https://github.com/gluonfield/jaz-plugins-official) — Official plugin marketplace for Jaz.
- [jaz-crm](https://github.com/gluonfield/jaz-crm) — Self-hosted CRM for people, companies, and conversations, with MCP tools.
- [jaz-tasks](https://github.com/gluonfield/jaz-tasks) — Self-hosted issue tracker with MCP and a Linear-compatible GraphQL API.
- [jaz-memory](https://github.com/gluonfield/jaz-memory) — PostgreSQL-backed Markdown memory engine for agents.
- [jaz-skills](https://github.com/gluonfield/jaz-skills) — First-party skills distributed to Jaz installations.
- [jazmem](https://github.com/gluonfield/jazmem) — Personal Markdown memory for Jaz with a rebuildable SQLite index.

## License

[Apache 2.0](LICENSE).
