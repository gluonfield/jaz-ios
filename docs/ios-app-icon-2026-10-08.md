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
