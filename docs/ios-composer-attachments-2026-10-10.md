# iOS composer attachments — 2026-10-10

Request: an attached image shows no preview in the composer; match the macOS desktop app.

- [x] Show attachments inside the composer card as desktop's `ComposerAttachmentList` does: images as cropped previews, other files as a named tile, each with a visible remove button.
- [x] Open an attached image full screen and zoomable before sending.
- [x] Send attachments without text, as desktop and the backend allow.
- [x] Verify in the simulator, run the unit suite and commit.

## What changed

`DraftAttachmentTiles` replaces the text chips in the chat and New Chat composers and sits inside the composer card above the input row, like desktop. Images decode off the main thread at the tile's pixel size (76 pt square, `radiusControl` corners, hairline outline). Other files show a 76 × 132 pt tile with their name and size. The tiles scroll horizontally so the composer keeps its height. Tapping an image opens `DraftImageViewer`, which reuses the transcript's `ZoomableImageScrollView`.

Send is enabled when the draft has text or attachments, matching desktop's `hasSendableDraft` and the backend's `HasMessageContent` and `NormalizeQueuedMessage`, which accept attachments as content. The guards in `ChatComposer`, `StreamCoordinator.sendMessage`, `SessionStore.queuePrompt` and New Chat follow that rule. While an agent runs, an image-only draft shows the queue button instead of Stop.

## Verification

- Throwaway headless simulator with a library photo added through `simctl addmedia`, driving the real composer through the system photo picker against the local fixture server (`runs/chat-ux/fixture`). The server gained the backend's upload and attachment-content routes; nothing was sent to the live backend.
- Attaching shows the preview inside the composer; tapping it opens the full-screen viewer; Remove clears it. Send was enabled with only an image. The server received the upload, then a send with empty text and the attachment ID. The image appeared in the transcript within 0.3 s and stayed the same single image after the server persisted the message.
- Unit suite: 148 tests, 145 passed, 0 failed, 3 skipped (real-audio voice tests).
- Screenshots: `../.jaz-attachments/20261010-composer-attachments/`.
- Not verified: a physical iPhone, the Files importer path for non-image files, iPad.
