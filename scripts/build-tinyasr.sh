#!/bin/sh
set -eu

TINYASR_COMMIT="${TINYASR_COMMIT:-c2e03f26442ab2e4b9e14c3919a85eede2f86d84}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-$ROOT/../jaz/frontend/native/dictation/third_party/tinyasr}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ ! -f "$SRC/Cargo.toml" ]; then
    echo "Expected vendored tinyasr source at $SRC (pinned commit $TINYASR_COMMIT)" >&2
    exit 1
fi

mkdir -p "$WORK/headers" "$WORK/ios-arm64" "$WORK/ios-arm64-sim"
cp "$SRC/include/tinyasr.h" "$WORK/headers/"
cat <<'MAP' > "$WORK/headers/module.modulemap"
module TinyASR {
    header "tinyasr.h"
    export *
}
MAP

(cd "$SRC" && cargo build --release --features c-api --target aarch64-apple-ios)
(cd "$SRC" && cargo build --release --features c-api --target aarch64-apple-ios-sim)

strip -x -o "$WORK/ios-arm64/libtinyasr.a" "$SRC/target/aarch64-apple-ios/release/libtinyasr.a"
strip -x -o "$WORK/ios-arm64-sim/libtinyasr.a" "$SRC/target/aarch64-apple-ios-sim/release/libtinyasr.a"

mkdir -p "$ROOT/Vendor"
rm -rf "$ROOT/Vendor/TinyASR.xcframework"
xcodebuild -create-xcframework \
    -library "$WORK/ios-arm64/libtinyasr.a" -headers "$WORK/headers" \
    -library "$WORK/ios-arm64-sim/libtinyasr.a" -headers "$WORK/headers" \
    -output "$ROOT/Vendor/TinyASR.xcframework"
cp "$SRC/LICENSE" "$SRC/NOTICE" "$ROOT/Vendor/"
