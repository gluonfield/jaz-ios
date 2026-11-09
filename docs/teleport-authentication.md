# Teleport application access

Jaz supports Teleport local accounts with passwords and Browser MFA, including browser passkeys and security keys. Authentication uses Teleport directly: no server companion, ingress changes, hardcoded domain, RP ID or Associated Domains entitlement is required. An initial login and connection succeeded on a physical iPhone against Teleport 18.11.7.

## Sign-in

1. A native request receives an HTTPS `/web/launch/...` redirect. Jaz stops the redirect so device keys, pairing secrets and uploads never reach a login page.
2. Jaz discovers the proxy from that redirect and displays its hostname before requesting the user's Teleport username/password. The password is sent only to that proxy over HTTPS and is not persisted.
3. Jaz requests `/webapi/mfa/login/begin` with a random AES-256 key and a loopback callback. The system authentication browser opens Teleport's `/web/mfa/browser/{requestID}` page.
4. Teleport completes WebAuthn on its own origin and returns an authenticated, encrypted response to a temporary listener bound only to `127.0.0.1` on the iPhone. Jaz verifies/decrypts the response and completes its system browser session with a random-state `jaz://` callback. The listener is bounded in size/connections, one-use, and closed on completion/cancellation.
5. Jaz submits the verified assertion to `/webapi/mfa/login/finishsession`, then uses that isolated native web session to request `/webapi/sessions/app`. The proxy cookies and bearer token exist only in an ephemeral session for this exchange.
6. Only the selected application's secure host cookies are sent to `/health`. After a successful JSON health check, those app cookies are saved to Keychain for native HTTP, uploads, SSE and WebSocket preflight. Proxy credentials are never forwarded to the application or persisted.

## Login prompts and supported configurations

**A first login can ask for credentials twice and require two WebAuthn confirmations.** Browser MFA requires native username/password to initiate its challenge. Its web page also requires a portal session; when that session is missing, the user must first log into the portal, then approve the application's MFA challenge. A valid portal session can skip the portal login. A valid saved application session skips the entire flow.

This implementation does not claim a single browser login for local accounts. It does not implement passwordless-only accounts, SSO connectors, or additional application-session MFA policies. Those require separate protocol work. It does not disable MFA, store passwords, read Safari cookies, inject JavaScript, or bypass TLS validation.

Session lifetime and revocation are controlled by Teleport. Refreshing a web bearer token cannot extend the absolute expiry of its parent session. Headless authentication is not a replacement for durable App Access: its issued credentials have a one-minute TTL. A system-browser SSO certificate flow is a separate potential way to remove the native password prompt; it has not been implemented or tested here.

## Renewal and cancellation

Concurrent requests share one authentication window. A recognized Teleport redirect causes one retry after login; backend mutations are never retried after ordinary backend errors or successful responses. Cancel suppresses repeated prompts until explicit reconnect. Sign-out removes saved application cookies and the Jaz device key, and server switches/cancellation reject late completions. Portal browser sessions remain under the system browser and Teleport's control. Jaz device pairing remains separate from Teleport authentication.

## Verification

- `TeleportTransportTests`: nine tests for redirect isolation, persistence, concurrent login, cancellation, sign-out and bounded retry.
- `TeleportDirectLoginTests`: four tests for the native request sequence, credential scoping, rejected login, authenticated envelope handling and a real loopback exchange including replay rejection.
- Both groups passed on the iOS 26.3.1 simulator with Xcode 26.2 and a private deployment-target override to 26.2. The repository target is unchanged.
- Physical iPhone: installation, browser WebAuthn, callback, native session creation and connection confirmed by the tester. Session expiry/revocation, additional clusters, SSO and passwordless-only login are not live-verified.

Sources: [Teleport Browser MFA](https://goteleport.com/docs/zero-trust-access/authentication/browser-mfa/), [Teleport web login protocol](https://github.com/gravitational/teleport/blob/master/lib/client/weblogin.go), [browser response encryption](https://github.com/gravitational/teleport/blob/master/lib/auth/internal/browsermfa/browser_mfa.go), [application sessions](https://github.com/gravitational/teleport/blob/master/lib/web/apps.go), and [Apple system browser authentication](https://developer.apple.com/documentation/authenticationservices/authenticating-a-user-through-a-web-service).
