# Shared by build-xcframework.sh and scripts/check-panics.sh.
#
#   slice <rust target> <sdk> <ld platform> <minimum OS> <symbols file> <out.a> [cargo arguments]
#
# Builds the library and links it into one object in which only the functions of the
# header are visible. Other Rust libraries in the same app (Libdovi has one) bring
# their own copy of Rust's runtime, and two of those must not meet.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CARGO_TARGET_DIR="$HERE/target"
JOBS="${JOBS:-8}"
LOGS="$HERE/logs"
mkdir -p "$LOGS"

# No paths of this computer in the result. The last one that fits counts.
CARGO_DIR="${CARGO_HOME:-$HOME/.cargo}"
export RUSTFLAGS="--remap-path-prefix=$HOME=/home --remap-path-prefix=$CARGO_DIR=/cargo --remap-path-prefix=$(rustc --print sysroot)=/rust --remap-path-prefix=$HERE=/pier-torrent"
export CFLAGS="-ffile-prefix-map=$HOME=/home"
export ZERO_AR_DATE=1

slice() {
  local target="$1" sdk="$2" platform="$3" minimum="$4" symbols="$5" out="$6"
  shift 6
  local log="$LOGS/build-$target.log" work="$CARGO_TARGET_DIR/slices/$target"
  echo "== $target"
  if ! cargo build --manifest-path "$HERE/Cargo.toml" --locked --release --lib \
    -j "$JOBS" --target "$target" "$@" >"$log" 2>&1; then
    grep -A12 '^error' "$log" | head -60 || tail -30 "$log"
    return 1
  fi
  rm -rf "$work"
  mkdir -p "$work" "$(dirname "$out")"
  local sdk_version
  sdk_version="$(xcrun --sdk "$sdk" --show-sdk-version)"
  xcrun --sdk "$sdk" ld -r -arch arm64 \
    -platform_version "$platform" "$minimum" "$sdk_version" \
    -exported_symbols_list "$symbols" \
    -force_load "$CARGO_TARGET_DIR/$target/release/libpier_torrent.a" \
    -o "$work/pier_torrent.o"
  xcrun strip -S -x "$work/pier_torrent.o"
  rm -f "$out"
  xcrun --sdk "$sdk" libtool -static -o "$out" "$work/pier_torrent.o"
  rm -rf "$work"

  # Exactly the functions of the header, and nothing personal.
  local extra
  extra="$(nm -gU "$out" 2>/dev/null | awk 'NF==3{print $3}' | sort | comm -3 - <(sort "$symbols"))"
  if [[ -n "$extra" ]]; then
    echo "Visible symbols and the header differ:" >&2
    echo "$extra" >&2
    return 1
  fi
  if strings -a "$out" | grep -F -e "$HOME" -e "/Users/" -e "$(id -un)" | head -5 | grep .; then
    echo "A path of this computer is in $out." >&2
    return 1
  fi
}

# The names in the header, as the linker writes them.
symbols_of_header() {
  grep -oE '\bpier_torrent_[a-z_]+\(' "$HERE/include/PierTorrent/pier_torrent.h" \
    | grep -v '^$' | tr -d '(' | sort -u | sed 's/^/_/'
}
