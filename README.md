<div align="center">

# Jaz for iOS

**Your agents, bots and apps, in your pocket.**

The native iPhone and iPad client for [Jaz](https://github.com/gluonfield/jaz).
It connects to a Jaz server you run or to a Jaz Cloud workspace.

![iOS](https://img.shields.io/badge/iOS-26.5%2B-000000?logo=apple&logoColor=white)
![Xcode](https://img.shields.io/badge/Xcode-26.5%2B-147EFB?logo=xcode&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-native-F05138?logo=swift&logoColor=white)
![Devices](https://img.shields.io/badge/iPhone%20%C2%B7%20iPad-universal-555555)
![Dependencies](https://img.shields.io/badge/packages-1-2EA44F)

</div>

Jaz splits client from server: the server runs agents, bots and routines and owns
your memory and workspaces, and clients are control surfaces. This app is the
mobile one. It reads the same threads as the desktop app and mirrors its API
payloads, so the server needs no iOS-specific paths.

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
- [Further reading](#further-reading)

## Features

| Area | What you get |
|---|---|
| **Workspaces** | Local servers over LAN or Tailscale, and one Jaz Cloud workspace. Cloud adds Spaces and a read-only Viewer role. |
| **Chats** | Threads sorted by project or date, with pins, search, archive and an unread Feed. A new chat picks the agent, model, reasoning effort and project folder, with Plan Mode and Worktree options. |
| **Transcript** | Streaming replies, thinking, tool activity, plan cards, permission prompts and questions. Queue follow-ups, reorder them or send one now. Find in thread. |
| **Bots** | Chats with one bot or a group of them, unread markers, a face editor, and each bot's agent and model. |
| **Bot Tasks** | A bot's tasks under *Waiting for you*, *In progress*, *Queued*, *Done* and *Stopped*. A task opens to its state, a short brief and its threads, with the full request behind *Full details*. |
| **Routines** | When each routine runs, its recent runs and *Run now*. A webhook routine shows its URL. |
| **Apps & Boards** | One library of published apps: *Interactive* pages, *Documents* and *Boards*. Search, filter by kind, and create boards. Sidebar apps and plugin pages open from the menu. |
| **Maps** | Places from the `show_map` tool or a `jaz-map` Markdown fence draw inline on a MapKit map, with numbered pins, place cards and *Open in Maps* for Apple Maps or Google Maps. |
| **Artifacts** | Artifacts run inline in a sandboxed web view, open full screen, and can send a prompt back to the thread. |
| **Documents** | Markdown with tables, highlighted code, LaTeX, diffs and images. Readers for PDF, spreadsheets and Word files, a workspace file browser and a web preview. |
| **Attachments** | Camera, Photos and Files. A file uploads the moment it is attached, with per-file progress and retry. `@` mentions files and `$` mentions skills. |
| **Voice** | Live voice conversations that keep running in the background, and on-device dictation in the chat composer. |
| **System** | Push notifications with inline reply, App Shortcuts, the Action Button, a Control Center control, Live Activities and `jaz://` links. |

## Around the app

There are no screenshots in this repository yet; the notes below describe the
layout as the code draws it.

```mermaid
flowchart LR
    L["Launch<br/>connect or scan a QR code"] --> H
    subgraph H["Home"]
        direction TB
        C["Chats"]
        B["Bots"]
        A["Apps"]
    end
    C --> T["Thread<br/>transcript and composer"]
    T --> S["Thread sheet<br/>overview, files, web preview"]
    B --> BC["Bot chat"]
    BC --> BP["Bot panel<br/>tasks, routines, activity"]
    A --> P["Page"]
    A --> D["Document"]
    A --> BD["Board"]
```

- **Launch.** The Jaz wordmark over a landscape drawing, with *Connect to a
  server* and *Scan QR code*. Saved servers are listed above them.
- **Home.** One navigation bar. The menu and the Feed sit on the left; the
  switch between Chats, Bots and Apps sits on the right, with a dot when a bot
  has an unread reply. Apps appears when the server has an app library.
- **Menu.** Sidebar apps and plugin pages, Archived Threads, the current Server
  or Workspace, *Notifications & Controls* and Sign out.
- **iPhone and iPad.** Compact widths use a navigation stack. Regular widths use
  a split view with the list in the sidebar and the thread, bot or app beside it.
- **Thread.** The transcript above a composer that holds attachments, the model
  picker, dictation and voice mode. A sheet shows the thread's overview, files
  and web preview.
- **Bot panel.** Tasks, Now, Routines and Recent activity, then the bot's
  identity and agent settings. A group shows its members.
- **Apps.** A searchable library with shelves for *Yours* and *Shared with you*.
  A board lays its apps out as tiles.
- **Look.** Light and dark themes share the desktop app's OKLCh colours. The app
  uses native navigation bars, toolbars and sheets throughout.

## Local and Cloud workspaces

Enter a server URL or scan a Jaz server's QR code. The app asks the
server what it is at `/.well-known/jaz-server` and signs in the way it answers.

| | Local server | Jaz Cloud workspace |
|---|---|---|
| **Reach** | LAN or Tailscale | The workspace URL |
| **Sign-in** | Bearer token or QR code | OIDC in the system browser, with PKCE |
| **Saved** | Several, each renamable | One at a time |
| **Extras** | Project folders on the server's disk | Spaces, team visibility, Viewer role |

- Tokens and session cookies are kept in the Keychain.
- A server behind [Teleport](docs/teleport-authentication.md) application access
  signs in with a Teleport account and Browser MFA.
- Chats, Bots and Apps work the same in both modes. `CloudEventMapper` turns
  Cloud threads into the same domain models a local server produces.

## Dictation, Shortcuts and the Dynamic Island

Jaz registers three App Shortcuts, so they appear under Jaz in the Shortcuts app
and in **Settings → Action Button → Shortcut**.

| Shortcut | What it does | Opens Jaz |
|---|---|---|
| **Start Dictation** | Records a message to a bot. Leave *Bot* unset for your primary bot. | Only on first run, or when iOS refuses a background start |
| **Talk to Jaz** | Starts live voice with your primary bot, or opens its chat. | Yes |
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
- **Vocal Shortcuts.** Assign a phrase to either shortcut in
  **Settings → Accessibility → Vocal Shortcuts**.

Start Dictation needs a physical device: the Simulator has no on-device speech
model. Details are in
[`docs/ios-system-integrations.md`](docs/ios-system-integrations.md).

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
| `scripts`, `ci_scripts`, `release` | Voice bundle checks and App Store automation. |

Conventions: `async`/`await` over Combine, main-actor isolation by default, and
native navigation chrome. The only Swift package is
[iosMath](https://github.com/kostub/iosMath), for LaTeX.

## Build and run

**Requirements**

- Xcode 26.5 or later, with the iOS 26.5 SDK.
- An iOS 26.5 simulator or device.
- A running [Jaz server](https://github.com/gluonfield/jaz) or a Jaz Cloud
  workspace to connect to.
- Python 3 at `/usr/bin/python3`, which the Xcode command line tools provide.
  Every build runs `scripts/check-live-voice.py` to verify the bundled voice page.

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
share an App Group, named in three places that must match:

- `jaz/System.entitlements` and `jaz/Simulator.entitlements`
- `JazWidgets/JazWidgets.entitlements`
- `ConversationEntity.suite` in `jaz/System/ConversationIntents.swift`

Push notifications also need the Push Notifications capability on your App ID.

**First launch**

Tap *Connect to a server*, then enter the server's URL or scan its QR code. A
local server asks for its access token; a Cloud workspace opens its sign-in page.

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

Building the test target also rebuilds the voice page from its pinned source and
runs its JavaScript tests. That step needs two things:

| Need | How |
|---|---|
| Bun at the version in `jaz/Features/Voice/Web/source.lock.json` | Put it on the path, or pass `JAZ_BUN=/path/to/bun` to `xcodebuild`. |
| A Jaz checkout containing the pinned commit | Set `JAZ_VOICE_SOURCE` to it. The default is `../../jaz` from the repository root. |

Useful additions:

- `-only-testing:jazTests/PlaceMapTests` runs one test class.
- `-collect-test-diagnostics never` ends a failing run without the long
  diagnostics pass.
- Three `LiveVoiceNativeTests` skip without simulator microphone access and
  the local peer fixture; see [`VOICE.md`](jaz/Features/Voice/VOICE.md).

The App Store scripts have their own tests, which never contact Apple:

```sh
python3 -B -m unittest discover -s scripts/tests -v
```

`build/` and `runs/` are gitignored; keep derived data and logs there.

## Generated web bundles

Three views run web code shared with the desktop app. Each ships as a generated
HTML file that is checked in, so a normal build needs neither Bun nor the
desktop checkout.

| Bundle | Draws | Rebuild |
|---|---|---|
| `jaz/Features/Voice/live-voice.html` | Live voice over WebRTC | `bun jaz/Features/Voice/Web/build.mjs` |
| `jaz/Features/Chat/document-viewer.html` | Spreadsheets and Word files | `bun jaz/Features/Chat/Web/build.mjs` |
| `jaz/Features/Apps/mcp-app-host.html` | Sidebar MCP apps | `bun jaz/Features/Apps/Web/build.mjs` |

The document viewer and the app host resolve packages from the desktop
frontend; set `JAZ_FRONTEND_DIR` to its `frontend` folder with dependencies
installed. Add `--check` to any builder to verify without writing.

## Releases

Xcode Cloud archives `main`. `ci_scripts/ci_post_clone.sh` stamps the app and
widget versions from `release/app-store.json` when archive versioning is
enabled. A gated GitHub Actions workflow can then submit eligible builds for
review. Both gates and the release notes are described in
[`docs/app-store-automation.md`](docs/app-store-automation.md).

## Further reading

- [`docs/ios-system-integrations.md`](docs/ios-system-integrations.md): notifications, Shortcuts, Live Activities and background dictation.
- [`jaz/Features/Voice/VOICE.md`](jaz/Features/Voice/VOICE.md): live voice transport, the pinned source and its tests.
- [`docs/teleport-authentication.md`](docs/teleport-authentication.md): Teleport sign-in.
- [`docs/ios-mcp-sidebar-apps-2026-10-10.md`](docs/ios-mcp-sidebar-apps-2026-10-10.md): sidebar MCP apps.
- [`docs/ios-document-reader-2026-10-31.md`](docs/ios-document-reader-2026-10-31.md): the document readers.
- [`CLAUDE.md`](CLAUDE.md): working notes and conventions for contributors and agents.
- [Jaz](https://github.com/gluonfield/jaz): the server and desktop app.

## Third-party

- [Lucide](https://lucide.dev) icons, ISC: [`Lucide-LICENSE.txt`](jaz/DesignSystem/Lucide-LICENSE.txt).
- Live voice character, MIT: [`LiveVoiceCharacter-LICENSE.txt`](jaz/Features/Chat/LiveVoiceCharacter-LICENSE.txt).
- [iosMath](https://github.com/kostub/iosMath), MIT.
