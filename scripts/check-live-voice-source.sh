#!/bin/sh
set -eu
cd "${SRCROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)}"
voice_bun="${JAZ_BUN:-bun}"
if ! command -v "$voice_bun" >/dev/null 2>&1; then
    echo 'Shared voice test builds require the existing Bun bundler. Set JAZ_BUN to its executable.' >&2
    exit 1
fi
"$voice_bun" jaz/Features/Voice/Web/build.mjs --check
"$voice_bun" test ./jazTests/LiveVoice
