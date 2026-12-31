#!/usr/bin/env bash
# ABOUTME: Packs a mirroir-mcp binary as the menu bar app, mirroir.app, in a compressed read-only disk image.
# ABOUTME: Mounts the image it made at a private folder and checks the app's signature, identifier and version.
#
# Usage: bash scripts/build-dmg.sh <path-to-mirroir-mcp-binary> <output.dmg>
#
# The binary builds its own app (`mirroir-mcp bundle-app --menu-bar`), signed ad
# hoc. The image holds that app and a link to /Applications to drag it onto.

set -euo pipefail

VOLUME_NAME="mirroir"
APP_NAME="mirroir.app"
APP_IDENTIFIER="dev.mirroir.app"
# The release binary is Apple Silicon only (embacle-ffi ships arm64 alone).
REQUIRED_ARCH="arm64"
# hdiutil answers "Resource busy" while another process, often Spotlight, holds the volume.
HDIUTIL_ATTEMPTS=5
HDIUTIL_RETRY_SECONDS=3

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

# Runs hdiutil with only its errors shown, again after a pause when it fails; the last failure is final.
hdiutil_retrying() {
    local attempt
    for ((attempt = 1; attempt <= HDIUTIL_ATTEMPTS; attempt++)); do
        if hdiutil "$@" >/dev/null; then return 0; fi
        echo "hdiutil $1 failed (attempt $attempt of $HDIUTIL_ATTEMPTS)" >&2
        if [ "$attempt" -lt "$HDIUTIL_ATTEMPTS" ]; then sleep "$HDIUTIL_RETRY_SECONDS"; fi
    done
    return 1
}

if [ "$#" -ne 2 ]; then
    echo "usage: $0 <path-to-mirroir-mcp-binary> <output.dmg>" >&2
    exit 64
fi

binary="$1"
case "$2" in
    *.dmg) ;;
    *) fail "the output path must end in .dmg (got $2)" ;;
esac
output_dir="$(cd "$(dirname "$2")" && pwd)"
output="$output_dir/$(basename "$2")"

if [ ! -f "$binary" ] || [ ! -x "$binary" ]; then
    fail "$binary is not an executable file"
fi
archs="$(lipo -archs "$binary")"
case " $archs " in
    *" $REQUIRED_ARCH "*) ;;
    *) fail "$binary has no $REQUIRED_ARCH slice (found: $archs)" ;;
esac
expected_version="$(plutil -extract version raw -o - "$repo_root/server.json")"

work="$(mktemp -d "${TMPDIR:-/tmp}/mirroir-dmg.XXXXXX")"
mount_point="$work/mount"
mounted=false

# Never removes the work folder while the image is still mounted inside it.
cleanup() {
    local status=$?
    trap - EXIT
    if [ "$mounted" = true ] && ! hdiutil_retrying detach "$mount_point" -force; then
        echo "ERROR: the image is still mounted at $mount_point" >&2
        exit 1
    fi
    rm -rf -- "$work"
    exit "$status"
}
trap cleanup EXIT

stage="$work/stage"
image="$work/$(basename "$output")"
mkdir "$stage" "$mount_point"
"$binary" bundle-app --menu-bar --app "$stage/$APP_NAME"
ln -s /Applications "$stage/Applications"

hdiutil_retrying create -volname "$VOLUME_NAME" -srcfolder "$stage" -fs APFS -format UDZO -ov "$image"

hdiutil verify "$image" >/dev/null
hdiutil_retrying attach "$image" -readonly -nobrowse -noautoopen -mountpoint "$mount_point"
mounted=true

app="$mount_point/$APP_NAME"
info="$app/Contents/Info.plist"
codesign --verify --deep --strict "$app"
identifier="$(plutil -extract CFBundleIdentifier raw -o - "$info")"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$info")"
if [ "$identifier" != "$APP_IDENTIFIER" ]; then
    fail "the app's identifier is $identifier, expected $APP_IDENTIFIER"
fi
if [ "$version" != "$expected_version" ]; then
    fail "the app's version is $version, server.json says $expected_version"
fi
if [ "$(readlink "$mount_point/Applications")" != /Applications ]; then
    fail "the image has no link to /Applications"
fi

hdiutil_retrying detach "$mount_point"
mounted=false

# Only a checked image reaches the output path.
mv -f -- "$image" "$output"
echo "Built $output ($APP_NAME $version)"
