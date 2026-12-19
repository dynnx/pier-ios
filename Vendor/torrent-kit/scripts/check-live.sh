#!/bin/bash
# Streams a free film (Sintel, CC BY) on this Mac through the library and the Swift file.
# scripts/check-live.sh [magnet link or info hash] uses another one.

source "$(dirname "$0")/slice.sh"
export MACOSX_DEPLOYMENT_TARGET=15.0
WORK="$CARGO_TARGET_DIR/check-live"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT
symbols_of_header >"$WORK/symbols.txt"
slice aarch64-apple-darwin macosx macos $MACOSX_DEPLOYMENT_TARGET "$WORK/symbols.txt" "$WORK/libpier_torrent.a"
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos15.0 \
  -I "$HERE/include" "$HERE/Swift/TorrentKit.swift" "$HERE/scripts/check-live.swift" \
  "$WORK/libpier_torrent.a" -o "$WORK/check"
LINK="${1:-08ada5a7a6183aae1e09d831df6748d566095a10}"
"$WORK/check" "$LINK" "$WORK/cache"
