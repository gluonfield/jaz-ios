# iOS App Icon — 2026-10-08

Request: apply the current desktop Jaz app icon to iOS.

- [x] Replace the rainbow wordmark with the desktop j and blue dot.
- [x] Verify the opaque 1024px asset, inspect the result and build the app.
- [x] Commit the verified change.

| Before | After |
| --- | --- |
| Rainbow wordmark on a dark background | Desktop black j and Jaz blue (`#2f8de3`) dot on white |

Source: desktop `frontend/src/assets/jaz-tile.svg` at `bd01d608`. Render its original mark on a full white square at 1024px, preserving its proportions and colours. The PNG is opaque; iOS applies the corner mask.

Verification: inspected the source and Xcode-compiled icon; confirmed 1024×1024 RGB, exact brand colours and white edges. The final Debug simulator build and `git diff --check` pass. The Xcode MCP build tool is unavailable; verification used `xcodebuild` with normal simulator signing. No runtime code changed.

## Update: jaz wordmark icon

Request: apply the desktop app's new icon, the "jaz" wordmark, to iOS.

- [x] Replace the j with "jaz" in Inter ExtraBold, ink (`#17181c`) with the Jaz blue (`#2f8de3`) dot, on white.
- [x] Verify the opaque 1024px asset, inspect the result and build the app.
- [x] Commit the verified change.

Source: desktop `frontend/src/assets/jaz-tile.svg` at `15fc5eb3`, rendered on a full white square at 1024px with the same proportions (the wordmark spans 67.7% of the width). The PNG is RGB with no alpha; iOS applies the corner mask.

Verification: inspected the 1024px asset and the compiled `AppIcon60x60@2x.png`; `assetutil` shows the 1024px AppIcon in `Assets.car`. The Debug simulator build passes with `xcodebuild`. No runtime code changed.
