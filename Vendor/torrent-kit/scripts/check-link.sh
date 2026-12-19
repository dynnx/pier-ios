#!/bin/bash
# Links a small program for every slice of PierTorrent.xcframework, with the Swift file
# in Swift 6 and Swift 5 mode, so missing symbols show up here and not in the apps.
#
#   scripts/check-link.sh [Libdovi.xcframework ...]
#
# Libdovi (part of MPVKit) is another Rust library. Given here, all of it is linked into
# the same program, which fails if the two share a symbol.

set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$HERE/target/check-link"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT
cat >"$WORK/main.swift" <<'SWIFT'
import Foundation

@main struct Check {
    static func main() async throws {
        let kit = TorrentKit.shared
        print(kit.version, kit.isRunning)
        try await kit.start()
        let torrent = try await kit.add("", trackers: [], season: 1, episode: 2)
        print(try await kit.stats(torrent.infoHash), try await kit.streamURL(for: torrent.infoHash))
        try await kit.pause(torrent.infoHash)
        try await kit.resume(torrent.infoHash)
        try await kit.remove(torrent.infoHash)
        print(try await kit.revive(), try await kit.sweep())
        await kit.stop()
    }
}
SWIFT

check() {
  local slice="$1" sdk="$2" triple="$3"
  shift 3
  local library="$HERE/PierTorrent.xcframework/$slice" extra=() dovi archive
  for dovi in "$@"; do
    archive="$(find "$dovi" -type f \( -name 'Libdovi' -o -name '*.a' \) -path "*/$(dovi_slice "$dovi" "$slice")/*" | head -1)"
    [[ -n "$archive" ]] || continue
    # A fat file may hold more than one kind of processor.
    if lipo -info "$archive" | grep -q '^Architectures in the fat file'; then
      lipo "$archive" -thin arm64 -output "$WORK/dovi-$slice.a"
      archive="$WORK/dovi-$slice.a"
    fi
    extra+=(-Xlinker -force_load -Xlinker "$archive")
  done
  local mode
  for mode in 6 5; do
    xcrun --sdk "$sdk" swiftc -swift-version $mode -warnings-as-errors -parse-as-library -O \
      -target "$triple" -I "$library/Headers" \
      "$HERE/Swift/TorrentKit.swift" "$WORK/main.swift" "$library/libpier_torrent.a" \
      -Xlinker -ObjC -Xlinker -fatal_warnings -Xlinker -dead_strip ${extra[@]+"${extra[@]}"} -o "$WORK/out"
  done
  echo "$slice: links$([[ ${#extra[@]} -gt 0 ]] && echo ', also together with Libdovi'), program $(du -k "$WORK/out" | cut -f1) KB, $(xcrun vtool -show-build "$WORK/out" | awk '/platform|minos/{printf "%s ", $2}')"
}

# Other frameworks name their folders differently: ios-arm64, ios-arm64_x86_64-simulator, ...
dovi_slice() {
  local name
  for name in "$1"/*/; do
    name="$(basename "$name")"
    case "$2" in
      *-simulator) [[ "$name" == "${2%%-*}"-*-simulator ]] && echo "$name" && return ;;
      *) [[ "$name" == "${2%%-*}"-* && "$name" != *-simulator && "$name" != *-maccatalyst ]] && echo "$name" && return ;;
    esac
  done
  echo none
}

check ios-arm64 iphoneos arm64-apple-ios26.0 "$@"
check ios-arm64-simulator iphonesimulator arm64-apple-ios26.0-simulator "$@"
check tvos-arm64 appletvos arm64-apple-tvos18.0 "$@"
check tvos-arm64-simulator appletvsimulator arm64-apple-tvos18.0-simulator "$@"
