"""Fast app-build guard; the test target also rebuilds from pinned Git source."""

import hashlib
import json
from pathlib import Path
import re

root = Path(__file__).resolve().parent.parent
web = root / 'jaz/Features/Voice/Web'
lock = json.loads((web / 'source.lock.json').read_text())
bundle = (web.parent / 'live-voice.html').read_bytes()


def require(condition, message):
    if not condition:
        raise SystemExit(message)


require(re.fullmatch(r'[a-f0-9]{40}', lock['commit']), 'Invalid shared voice source pin')
require(f'<meta name="jaz-voice-source" content="{lock["commit"]}">'.encode() in bundle, 'Shared voice source pin mismatch')
require(f'<meta name="jaz-voice-bun" content="{lock["bunVersion"]}">'.encode() in bundle, 'Shared voice Bun version mismatch')
require(hashlib.sha256(bundle).hexdigest() == lock['bundleSha256'], 'Shared voice bundle hash mismatch')
wrappers = ['main.js', 'bridge.js', 'build.mjs']
shell = '\0'.join(name + '\0' + (web / name).read_text() for name in wrappers)
require(hashlib.sha256(shell.encode()).hexdigest() == lock['shellSha256'], 'Shared voice shell changed; regenerate the bundle')
