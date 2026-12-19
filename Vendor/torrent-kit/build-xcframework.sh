#!/bin/bash
# Builds PierTorrent.xcframework: iPhone and Apple TV, devices and simulators (arm64).
# Needs Xcode and: rustup target add aarch64-apple-ios aarch64-apple-ios-sim \
#                                    aarch64-apple-tvos aarch64-apple-tvos-sim
# JOBS=4 ./build-xcframework.sh uses fewer cores.

source "$(dirname "$0")/scripts/slice.sh"
cd "$HERE"

# The same as deploymentTarget in the apps' project.yml.
IOS=26.0
TVOS=18.0
export IPHONEOS_DEPLOYMENT_TARGET=$IOS TVOS_DEPLOYMENT_TARGET=$TVOS

SLICES="$CARGO_TARGET_DIR/xcframework"
rm -rf "$SLICES"
mkdir -p "$SLICES"
SYMBOLS="$SLICES/symbols.txt"
symbols_of_header >"$SYMBOLS"

slice aarch64-apple-ios iphoneos ios $IOS "$SYMBOLS" "$SLICES/ios/libpier_torrent.a"
slice aarch64-apple-ios-sim iphonesimulator ios-simulator $IOS "$SYMBOLS" "$SLICES/ios-sim/libpier_torrent.a"
slice aarch64-apple-tvos appletvos tvos $TVOS "$SYMBOLS" "$SLICES/tvos/libpier_torrent.a"
slice aarch64-apple-tvos-sim appletvsimulator tvos-simulator $TVOS "$SYMBOLS" "$SLICES/tvos-sim/libpier_torrent.a"

NEW="$SLICES/PierTorrent.xcframework"
xcodebuild -create-xcframework \
  -library "$SLICES/ios/libpier_torrent.a" -headers include \
  -library "$SLICES/ios-sim/libpier_torrent.a" -headers include \
  -library "$SLICES/tvos/libpier_torrent.a" -headers include \
  -library "$SLICES/tvos-sim/libpier_torrent.a" -headers include \
  -output "$NEW" >"$LOGS/xcframework.log" 2>&1 || { cat "$LOGS/xcframework.log"; exit 1; }
rm -rf PierTorrent.xcframework
mv "$NEW" PierTorrent.xcframework
rm -rf "$SLICES"
du -sh PierTorrent.xcframework
