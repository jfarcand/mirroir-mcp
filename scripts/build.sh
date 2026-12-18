#!/bin/bash
# ABOUTME: The supported way to build mirroir-mcp with the relay terminal app linked; arguments go to `swift build`.
# ABOUTME: Builds the Rust library, forces SwiftPM to re-read the manifest and to relink the binary.

set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"

bash scripts/build-relay-tui.sh

library="$repo/target/relay-tui/libmirroir_relay_tui.a"

# The configuration `swift build "$@"` builds, so the right binary is deleted below.
configuration="debug"
previous=""
for argument in "$@"; do
    case "$previous" in
        -c|--configuration) configuration="$argument" ;;
    esac
    case "$argument" in
        --configuration=*) configuration="${argument#--configuration=}" ;;
    esac
    previous="$argument"
done

# Two SwiftPM behaviours this works around (measured 2026-12-18, Xcode toolchain on macOS 27):
#
# 1. The manifest is cached and the cache does not notice the library. A build made while the
#    library was absent, followed by the library appearing and a second `swift build` with the
#    same environment, kept the stub: `nm mirroir-mcp` counted 0 mirroir_relay_tui_ symbols.
#    The reverse also holds: with the library removed, the cached manifest still asked for it
#    and the link failed on "library 'mirroir_relay_tui' not found". Touching Package.swift
#    did not make SwiftPM read it again; changing an environment value did (7 symbols), so the
#    library's digest goes into MIRROIR_RELAY_TUI_BUILT, which changes whenever it does.
#    The cache holds one entry per environment: a plain `swift build` made before the library
#    existed, then this script (7 symbols), then a plain `swift build --build-tests` went back
#    to the stub (0 symbols, the 6 stub tests). A later build must carry the same variable.
# 2. The relink. With the default build system (.build/<config> links to
#    .build/out/Products/<Config>), touching the library relinked the binary. With
#    `--build-system native` it did not: the binary kept its timestamp. Deleting the binary
#    relinks it under both.
digest="$(shasum -a 256 "$library" | cut -d' ' -f1)"
rm -f ".build/$configuration/mirroir-mcp"

MIRROIR_RELAY_TUI_BUILT="$digest" swift build "$@"
