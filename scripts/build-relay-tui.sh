#!/bin/bash
# ABOUTME: Builds the relay terminal app (crates/mirroir-relay-tui) and pre-links it into target/relay-tui/libmirroir_relay_tui.a.
# ABOUTME: The pre-link keeps only the seven C exports global, so the archive links beside libembacle.a without a duplicate symbol.

set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"

# The workspace pins its toolchain in rust-toolchain.toml; rustup's cargo honours the pin,
# another cargo on PATH (Homebrew's) does not.
export PATH="$HOME/.cargo/bin:$PATH"

crate="mirroir-relay-tui"
exports="$repo/crates/$crate/exported_symbols.txt"
# Package.swift looks for the library here and nowhere else, whatever CARGO_TARGET_DIR says.
out_dir="$repo/target/relay-tui"
out_lib="$out_dir/libmirroir_relay_tui.a"
# The deployment target of Package.swift (`.macOS(.v14)`).
macos_version="14.0"

cargo build --release --locked -p "$crate"

cargo_lib="${CARGO_TARGET_DIR:-$repo/target}/release/libmirroir_relay_tui.a"
if [ ! -f "$cargo_lib" ]; then
    echo "Error: cargo produced no $cargo_lib" >&2
    exit 1
fi

# The archive is built for the host: the pinned toolchain installs only the host's Apple target.
host="$(rustc -vV | sed -n 's/^host: //p')"
case "$host" in
    aarch64-apple-darwin) arch="arm64" ;;
    x86_64-apple-darwin) arch="x86_64" ;;
    *) echo "Error: unsupported host $host (the relay terminal app is macOS only)" >&2; exit 1 ;;
esac

work="$(mktemp -d "${TMPDIR:-/tmp}/relay-tui-link.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Pre-link: cargo's archive carries its own copy of the Rust standard library, and so does
# libembacle.a. Linked side by side they collide on _rust_eh_personality, in both link orders
# (measured with ld-27200, Rust 1.100.0). `ld -r` resolves our objects against our own std into
# one relocatable object and the exported-symbols list turns every other global into a local
# one, so nothing but the seven mirroir_relay_tui_* names can collide. Measured: the same
# `ld -r` without -exported_symbols_list still collides; with it, a C main linked against this
# archive and libembacle.a, in either order, calls both. The std objects carry LLVM bitcode newer
# than Apple's nm reads, and Xcode 16.4's linker keeps it in the pre-linked object, so nm is told
# to leave bitcode alone and list the machine code's symbols.
relay_object="$work/relay_tui.o"
xcrun ld -r -arch "$arch" -platform_version macos "$macos_version" "$macos_version" \
    -exported_symbols_list "$exports" \
    -force_load "$cargo_lib" \
    -o "$relay_object"

expected="$(grep -c . "$exports")"
exported="$(xcrun nm --no-llvm-bc -gU "$relay_object" | grep -c ' T _mirroir_relay_tui_' || true)"
global="$(xcrun nm --no-llvm-bc -gU "$relay_object" | grep -c . || true)"
if [ "$exported" != "$expected" ] || [ "$global" != "$expected" ]; then
    echo "Error: the pre-linked object has $global global symbols, $exported of them exports; expected exactly $expected" >&2
    exit 1
fi

mkdir -p "$out_dir"
rm -f "$out_lib"
xcrun libtool -static -o "$out_lib" "$relay_object"
echo "Built $out_lib ($arch)"
