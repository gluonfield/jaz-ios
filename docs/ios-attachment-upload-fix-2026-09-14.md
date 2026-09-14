# iOS image-upload response fix — 2026-09-14

Image upload succeeded on the backend, but iOS rejected its response because `Attachment.uri` was mandatory. The current response contains `id`, `name`, `mime_type` and `size`, with no URI or server path. The resulting Swift `keyNotFound` was shown as “Could not read backend response: The data couldn’t be read because it is missing.”

`Attachment.uri` is now optional, matching the desktop model and the server's `omitempty` contract. ID and name remain required. Existing upload consumers already accept an optional URI and send the backend attachment ID. No fallback file URL, custom decoder, or backend change was added.

The server contract dates to backend commit `4ce1b4fd` on July 8, 2026; this fixes an outdated iOS requirement.

Validation:

- An isolated current-backend handler accepted a real PNG with the mobile platform header and returned HTTP 200 without URI/server path. Stored bytes matched, the ID resolved, and the content endpoint returned the identical image.
- The new regression exercises production New Chat launch → store → repository → multipart upload → decoding → queue. It verifies original image bytes, file field/name, returned attachment ID, and message text.
- Actual iOS app build and 17 focused tests passed. Independent strict review approved with zero blockers; `git diff --check` passed.

The source correction remains local beside the existing model extraction and test changes. The exact two-file patch is preserved separately; this is not a released or physically tested iPhone build. Opening metadata-only attachment chips through the authenticated content endpoint remains an existing separate limitation; it does not block sending.

[Evidence, response captures, patch, hashes and passing logs](/Users/wins/.jaz/workspaces/default/jaz-ios/.jaz-attachments/20260914-attachment-upload/). Disposable test builds and Xcode results remain in `/tmp/jaz-ios-attachment-20260914/`.
