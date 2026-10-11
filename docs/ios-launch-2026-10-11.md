# iOS launch — 2026-10-11

Augustinas: opening the app lags, the skeleton stutters at once and the app is unresponsive at first.

## Causes

- Every launch waited on three round trips in a row before showing any thread: `/health`, then `/v1/auth/check` ("Connecting"), then `/v1/sessions` (skeleton). The phone reaches the backend through the Cloudflare tunnel, and the probe and the app each opened their own connection.
- The thread list lived only in memory, so each launch started from a skeleton.
- Once `/v1/mcp/apps` answered, the app created a `WKWebView` on the main thread to draw the CRM and Tasks icons. Starting WebKit's processes during the skeleton cost 81 main-thread samples (~170 ms) on the simulator, more on a phone.

## Changes

- A saved credential opens the app shell at once. Verification runs beside the first requests; only a 401/403 closes the app, and an unreachable server leaves the app on what it last showed while its polling retries.
- `StoredThreadCache` keeps the thread list in Caches, tagged with its server, so a launch shows the last list immediately. Sign-out deletes it; a list saved for another server is ignored.
- Drawn MCP app icons are kept in Caches. Icons not drawn before render three seconds after they load, so WebKit never starts during launch; the menu shows initials meanwhile.

## Verification

Simulator (iPhone 17 Pro, Debug) against `runs/launch-lag/launchfixture`: the backend's own storage serving all 363 live thread rows, the real MCP entrypoints, auth required, 150 ms added to every request.

| | Before | After, first launch | After, later launches |
| --- | --- | --- | --- |
| Screens before the list | Connecting | brief skeleton | none |
| Thread rows on screen after the launch animation starts | 0.78–0.83 s | 0.69 s | 0.57–0.69 s, without waiting on the network |
| WebKit on the main thread during launch | 81 samples | 0 in the first 2.5 s | 0 |

The shell's first frame costs ~200 ms of SwiftUI navigation setup, under the launch screen; after it the main thread is idle for most of launch. Removing the per-row alert made no measurable difference and was reverted.

Unit suite: ConnectionStore tests updated to the new contract and a stored-list relaunch test added; each fails with the old code. Both selection UI tests pass on the final build. Not verified on a physical iPhone.
