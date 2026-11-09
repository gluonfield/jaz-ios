# Teleport application access

Connecting to a Jaz URL behind Teleport opens an in-app browser when the proxy redirects to `/web/launch/...`. Complete the Teleport login, then pair the device with Jaz as usual. Teleport access and the Jaz device credential are separate.

The browser uses WebKit's persistent website data store. After returning to the application origin, Jaz verifies `/health` with the application cookies before closing the browser. Only the secure, host-specific `__Host-grv_app_session` and `__Host-grv_app_session_subject` cookies are copied to native networking and saved in Keychain. Proxy login cookies and passwords are never exported.

API calls, uploads, SSE streams and the terminal's connection preflight share this flow. A recognized Teleport redirect triggers one retry after login; a Jaz 401/403 or a failed/accepted mutation is never automatically replayed. Concurrent requests share one login window. Cancel suppresses further login prompts until an explicit connection attempt. Signing out deletes the saved application cookies and Jaz device key.

## WebAuthn and passkeys

WebAuthn in `WKWebView` requires a signed app associated with the Teleport relying-party domain. Adding a domain in the connection form cannot grant this entitlement. A stock build cannot use passkeys for arbitrary, unconfigured domains.

For a deployment-specific build:

1. Enable **Associated Domains** for the app's App ID and provisioning profile.
2. Add the following entry to the app's signing entitlements (`jaz/System.entitlements`; also `jaz/Simulator.entitlements` for development), substituting the actual Teleport WebAuthn RP ID:

   ```xml
   <key>com.apple.developer.associated-domains</key>
   <array>
       <string>webcredentials:teleport.example.com</string>
   </array>
   ```

3. Serve this JSON at `https://teleport.example.com/.well-known/apple-app-site-association`, with HTTP 200, `Content-Type: application/json`, a trusted certificate, and no authentication or redirect. Replace `TEAMID.bundle.identifier` with the signed app's application identifier:

   ```json
   {"webcredentials":{"apps":["TEAMID.bundle.identifier"]}}
   ```

4. Rebuild and install the app, allow Apple's association cache to update, then test a real WebAuthn login on an iPhone. If the login origin and RP ID differ, configure the required associated domains for that deployment. External SSO providers have their own domain-association requirements.

The AASA file belongs on the Teleport authentication domain, not merely on the Jaz application host. The RP ID must remain the one the existing credentials were registered for. No browser entitlement, injected WebAuthn implementation, TLS bypass or JavaScript cookie extraction is used.

`ASWebAuthenticationSession`/`SFSafariViewController` can authenticate arbitrary websites, but do not expose their cookies to `URLSession`. Switching to either alone would leave native API calls unauthenticated. A generic system-browser solution needs a server-side handoff protocol; it is outside this client-only implementation.

Apple references: [Supporting passkeys](https://developer.apple.com/documentation/authenticationservices/supporting-passkeys), [Supporting associated domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains). Teleport protocol: [app authentication exchange](https://github.com/gravitational/teleport/blob/v18.9.1/lib/web/app/auth.go).

## Device verification

- Connect without cookies; finish Teleport login and Jaz pairing.
- Use passkeys/security keys with the signed domain association configured.
- Relaunch the app and verify that saved application cookies are reused.
- Revoke the Teleport application session while connected, then open a thread, upload a file, start a stream and open the terminal. Each should require renewal before its request proceeds.
- Cancel login with several requests pending; verify one dismissal and no repeated prompt. Connect explicitly to retry.
- Sign out or switch servers while login is open; a late browser completion must not restore the old connection.
- Confirm a plain Jaz deployment still connects normally and that its 401/403 responses do not open Teleport.
