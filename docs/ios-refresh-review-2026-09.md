# iOS refresh review — 12 September 2026

Four parallel scopes covered every requested area: backend compatibility, continuous voice, login/pairing, and both composers. Voice and composer authors exchanged review scopes; the voice reviewer also checked the history correction and login authentication changes.

| Before | After |
| --- | --- |
| Public keyless pairing expected a top-level `device` that the backend does not return. | `DeviceAuthService` reads the actual nested pairing device and accepts the public 202 response. |
| Rejected requests could poll forever. | Rejected/expired statuses and terminal authentication errors stop polling with a useful error. |
| Delayed registration, verification or root-token migration could restore a cancelled connection. | `ConnectionStore` checks the active operation after asynchronous work before publishing or saving credentials. |
| Temporary network failures deleted existing credentials or discarded a newly approved token. | Saved and newly issued tokens survive transient failures; Retry verifies them again. Actual authentication rejection still clears them. |
| Simulator builds lacked the entitlement needed for real Keychain persistence. | Debug simulator signing includes the app's Keychain identity, and ordinary Xcode test commands exercise actual credential storage. |
| A late camera permission response or queued start could run capture after scanner dismissal. | Scanner visibility gates configuration/callbacks, and capture start/stop share one serial queue. |
| Checking/scanner text and controls had fixed small sizes; checking animation ignored Reduce Motion. | Native Dynamic Type, explicit scanner label, 44pt escape/close targets, cancellable checking delay and Reduce Motion support. |
| Plan, attachments and picker results could carry into another chat. | Changing drafts resets transient state, dismisses pickers and rejects stale attachment callbacks while restoring that chat's text. |
| Filled composer fields lost their accessible names. | Both inputs retain explicit labels. |
| Typing during speech could overwrite the active spoken transcript; distinct user turns could concatenate. | Typed input receives its own transcript identity, and distinct turns stay separate. |
| Stale ACP state could leave interrupted voice sessions marked working. | Interrupted session status takes precedence. |
| WebKit termination left native event subscriptions reconnecting. | Failure cleanup cancels those subscriptions. |
| Refreshed HTTP text snapshots could be appended to their previous full text. | History keeps older page chunks separate and replaces the latest page. A moved event boundary uses the fresh cursor, avoiding an ambiguous split inside a text run. |

The existing screenshot-guided composer hierarchy, pixelated artwork, provider-owned voice settings and selected native agent are preserved. Native UI checks cover both themes, keyboard/landscape, actual pairing and voice entry routes, model/agent/project selections, Plan submission and switching drafts.

Backend commit `89ad34e8` landed during review. Its optional archive pagination preserves the unlimited response when iOS omits `limit`; further additive desktop gaps are listed in [the compatibility audit](backend-compatibility-2026-09.md).

Final simulator and unsigned device builds pass. The normal XCTest command passes all 54 non-voice tests, including 11 auth and 11 compatibility tests, with zero failures or skips (`Test-jaz-2026.09.12_15-44-00-+0200.xcresult`). Voice validation includes 40 passing JavaScript tests and all 8 native tests exercised, including actual simulator microphone capture and rejected-signaling cleanup. Auth, composer, history and voice fixes have failing negative controls. Seven composer UI checks and actual RootView approval/sign-out/rejection, cancelled registration, light/landscape and scanner-denial flows pass. Disposable UI fixtures, captures and result bundles live under `/tmp/jaz-ios-september-review`, `/tmp/jaz-login-review` and `/tmp/jaz-composer-review`.

Live-provider voice connectivity, physical-device audio quality and physical camera scanning remain unverified. No release or real-device installation was performed.
