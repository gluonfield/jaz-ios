# Teleport application access

Jaz uses the system authentication browser (`ASWebAuthenticationSession`) for Teleport sign-in. Passkeys, security keys, local login and SSO run on Teleport's normal browser pages. No Teleport hostname, RP ID, Apple team ID or Associated Domains entitlement is built into the client.

**This requires the [server handoff companion](../tools/teleport-handoff/README.md).** Unmodified Teleport Application Access does not expose a generic callback that exports its browser session to an arbitrary native app. The companion runs at the application's trusted TLS ingress, before Teleport; this is an additional deployment component, not a built-in Teleport API. A server without discovery support receives an explicit unsupported-server error instead of opening a browser that cannot complete native sign-in.

## Authentication boundary

1. A native request receives Teleport's HTTPS `/web/launch/...` redirect. Jaz does not forward the API request, device key, pairing secret or upload to the login server.
2. Jaz discovers the handoff protocol on the application origin, generates independent random state and PKCE verifier values, and opens the system browser with the S256 challenge.
3. Teleport authenticates the user with its existing configuration. The companion validates the application cookies against the protected `/health` endpoint and asks the user to approve access by Jaz.
4. The browser returns a one-use authorization code through the existing `jaz://` scheme. The client verifies the callback destination and state, redeems the code over HTTPS using its verifier, and verifies `/health` before completing login.
5. Only `__Host-grv_app_session` and `__Host-grv_app_session_subject` for the selected application host are saved in Keychain and used by native networking. Proxy login cookies, passwords and passkeys are not exported. Cookies are never placed in callback URLs.

The companion discovers the proxy from the application's existing Teleport redirect. Its configured public application origin is independent of the client build. No TLS verification bypass, browser entitlement, JavaScript injection or WKWebView authentication is used. Plain Jaz deployments continue to work without the companion.

## Renewal and cancellation

API calls, uploads, SSE streams and terminal connection preflight share the same authentication coordinator. Concurrent requests share one login window. A recognized Teleport redirect causes one retry after login; successful/failed backend mutations and Jaz 401/403 errors are not automatically replayed. Codes expire after 60 seconds and cannot be reused, even by concurrent token requests.

Cancel suppresses repeated prompts until an explicit connection attempt. Signing out deletes native application cookies and the Jaz device key. It does not sign the user out of Safari, Teleport's browser session or their identity provider. Switching servers or cancelling invalidates late browser completions. Revoked/expired Teleport application sessions go through the same browser flow again. Teleport does not replace Jaz device pairing.

## Verification

- `jazTests/TeleportTransportTests.swift`: redirect handling, cookie isolation/persistence, concurrent login, cancellation and bounded replay.
- `jazTests/TeleportHandoffTests.swift`: RFC 7636 challenge vector, random proofs, callback/state rejection, HTTPS-only origins, discovery, token exchange and native session validation.
- `cd tools/teleport-handoff && go test -race ./...`: browser approval, CSRF, grant expiry/capacity, atomic redemption, redirect safety and host isolation. The companion tests also run in GitHub Actions.

Before considering a deployment verified, test a real iPhone: initial passkey/security-key login, Jaz pairing, relaunch, session revocation, concurrent requests, cancellation, switching servers, sign-out, uploads, SSE and terminal preflight. Unit tests and compilation do not establish that the companion is deployed or that a real WebAuthn login has passed.

References: Apple's [system browser authentication](https://developer.apple.com/documentation/authenticationservices/authenticating-a-user-through-a-web-service), [WKWebView passkey restrictions](https://developer.apple.com/documentation/authenticationservices/supporting-passkeys), and Teleport's [application authentication exchange](https://github.com/gravitational/teleport/blob/master/lib/web/app/auth.go) and [removal of application cookies before backend forwarding](https://github.com/gravitational/teleport/blob/master/lib/web/app/transport.go).
