#!/bin/bash
# A panic in Rust has to come back as an error, also after the linking that the
# shipped library goes through. Builds it for this Mac with one extra function that
# panics on purpose.

source "$(dirname "$0")/slice.sh"
export MACOSX_DEPLOYMENT_TARGET=15.0
WORK="$CARGO_TARGET_DIR/check-panics"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT
{ symbols_of_header; echo _pier_torrent_panic_check; } >"$WORK/symbols.txt"
slice aarch64-apple-darwin macosx macos $MACOSX_DEPLOYMENT_TARGET "$WORK/symbols.txt" \
  "$WORK/libpier_torrent.a" --features panic-check
cat >"$WORK/main.c" <<'C'
#include <PierTorrent/pier_torrent.h>
#include <stdio.h>
#include <string.h>
char *pier_torrent_panic_check(bool on_a_task);
int main(void) {
  for (int i = 0; i < 4; i++) {
    char *text = pier_torrent_panic_check(i % 2);
    printf("%s\n", text);
    if (!strstr(text, "\"code\":\"failed\"")) return 1;
    pier_torrent_free_string(text);
  }
  puts("ALL GOOD");
  return 0;
}
C
xcrun clang -arch arm64 -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET -I "$HERE/include" \
  "$WORK/main.c" "$WORK/libpier_torrent.a" -o "$WORK/check"
"$WORK/check"
