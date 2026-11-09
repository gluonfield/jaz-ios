# Teleport browser handoff for Jaz

This companion lets Jaz iOS use the system authentication browser with an existing Teleport Application Access deployment. Teleport handles passwords, passkeys, security keys and SSO. No relying-party domain, team ID or certificate is compiled into the iOS app. A stock Teleport deployment does **not** provide these Jaz handoff endpoints: deploy this component once per Jaz application origin.

## Placement

Run the companion **at the trusted TLS ingress, before Teleport**, on the application's public HTTPS origin. Route only the paths below to it. All other requests keep their existing route through Teleport. This component must receive the browser's application cookies: Teleport strips them before forwarding requests to the protected Jaz backend, so running it behind Application Access will not work.

The companion has access to Teleport application session credentials. Treat it as part of the authentication boundary. Keep its HTTP listener private, do not log request bodies or cookies, and do not publish it on a separate origin. It never receives the Teleport proxy's host-only login cookie or the user's password/passkey.

```sh
cd tools/teleport-handoff
go test -race ./...
go build -o teleport-handoff ./cmd/teleport-handoff
./teleport-handoff -listen 127.0.0.1:8081 -app-origin https://jaz.example.com
```

Go 1.26 is required. `app-origin` is the configured public origin, including any nonstandard HTTPS port. The companion discovers the Teleport login URL from the application's unauthenticated `/health` redirect; it does not assume a proxy hostname, cluster name or authentication provider. It validates sessions against `/health` with TLS certificate verification and redirects disabled.

Add these locations to the **existing** TLS virtual host for the Jaz application (nginx example; keep the existing Teleport routes and TLS settings):

```nginx
location = /.well-known/jaz-teleport-auth {
    proxy_set_header Host $http_host;
    proxy_pass http://127.0.0.1:8081;
}
location ^~ /_jaz/teleport/ {
    proxy_set_header Host $http_host;
    proxy_pass http://127.0.0.1:8081;
}
```

Do not replace Teleport's listener or change its WebAuthn RP ID. If Teleport currently terminates TLS directly, introducing an HTTP ingress requires a separate infrastructure change; these snippets are not a drop-in replacement for Teleport's TLS routing.

## Exchange

1. Native discovery: `GET /.well-known/jaz-teleport-auth` returns `{"version":1}`.
2. The app generates independent random 32-byte `state` and PKCE verifier values, encoded as unpadded base64url. It opens `/_jaz/teleport/authorize?state=…&code_challenge=…` in `ASWebAuthenticationSession`. The challenge is base64url(SHA256(verifier)).
3. The companion redirects unauthenticated browsers through Teleport's application launcher, with a return path to the approval page. Existing WebAuthn/SSO happens entirely in the system browser.
4. After explicit browser approval, the companion validates the application session and returns `jaz://teleport/callback?state=…&code=…`. Cookie values never enter this URL. The callback destination is fixed, not caller-supplied.
5. The app checks the callback and state, then posts JSON `{"code":"…","code_verifier":"…"}` to `/_jaz/teleport/token`. A successful response contains only the application cookie names/values. The app verifies `/health` before persisting them in Keychain.

Codes expire after 60 seconds, require the matching verifier and can be consumed once, atomically. The companion holds at most 1,024 pending grants in memory. Use one instance per origin, or sticky routing across the entire approval/redemption exchange; restart loses pending grants and the user retries. Browser approval requires a same-origin POST and a secure, HttpOnly CSRF cookie. Responses are non-cacheable, pages cannot be framed, and neither server validation nor native token requests follow redirects.

The companion does not extend session lifetime or bypass Teleport authorization. Revoked/expired cookies still fail at Teleport. Jaz device pairing and its device credential remain separate. Signing out of the app clears its saved application cookies; it does not sign the user out of Safari or their identity provider.

## Verify and roll back

- Discovery returns 200 and version 1 without authentication; ordinary `/health` still redirects to Teleport without cookies.
- Start from the app, authenticate with a passkey/security key or SSO, approve, and confirm native requests succeed.
- Cancel login, retry, relaunch, revoke the Teleport application session, and sign out. Check that renewal uses the same browser flow and concurrent requests produce one prompt.
- Verify the grant cannot be redeemed twice or with a different verifier. `go test -race ./...` covers approval, CSRF, expiry, atomic redemption, host isolation, redirect handling and session-cookie scoping.
- To roll back, remove the two ingress routes and stop the companion. Teleport and the existing browser experience remain unchanged; native browser handoff becomes unavailable.
