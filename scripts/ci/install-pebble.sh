#!/bin/bash
#
# Copyright 2026 Async-IO.org
#
# Licensed under the Apache License, Version 2.0 (the "License"); you may not
# use this file except in compliance with the License. You may obtain a copy of
# the License at
#
# http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
# WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
# License for the specific language governing permissions and limitations under
# the License.
#
# ABOUTME: Installs the pinned Pebble ACME test authority into .build/pebble and exports MIRROIR_PEBBLE_DIR
# ABOUTME: The release binary of letsencrypt/pebble, checked against the SHA-256 recorded here
#
# Usage: scripts/ci/install-pebble.sh
#
# The end-to-end issuance test (Tests/MCPServerTests/ACMEPebbleIssuanceTests.swift) starts pebble
# from the directory MIRROIR_PEBBLE_DIR names and orders a certificate for MIRROIR_PEBBLE_HOSTNAME,
# and fails, naming this script, when either is not set. On GitHub Actions both are written to
# $GITHUB_ENV, so later steps of the job see them; elsewhere the script prints the export lines.
#
# Pebble's validator really dials that name, through the in-test relay listening on ::1. It is a
# *.localhost name (RFC 6761), which recent macOS resolves to loopback by itself; where it does not
# (the GitHub runners), the runner's /etc/hosts maps it to ::1. Only pebble itself is installed:
# no mock DNS server, no -dnsserver, nothing that answers the validation in the device's place.
#
# The version and digests are those mirroir-relay pins (scripts/ci/install-pebble.sh there).
# To move to another release: change VERSION and the digests. GitHub publishes each asset's
# digest: gh api repos/letsencrypt/pebble/releases/tags/<tag> --jq '.assets[] | "\(.name) \(.digest)"'
set -euo pipefail

VERSION="v2.10.3"
# The device name the issuance test orders a certificate for.
DEVICE_HOSTNAME="mirroir-device.localhost"
BASE="https://github.com/letsencrypt/pebble/releases/download/$VERSION"

# sha256 of pebble-<os>-<arch>.tar.gz at $VERSION.
digest_of() {
    case "$1" in
        pebble-linux-amd64) echo 7e33cf3e426b67e9e647c44e8cc91683caa8ab331f7a99e5e27fcee291c4c7e2 ;;
        pebble-linux-arm64) echo 1dc8fa9b1dd68529eb62fe685d3a40d5929cea8a17fefbff0940aed0901a1a47 ;;
        pebble-darwin-amd64) echo bc1bbf5f923e355ee7f4f3ca88b9eb606e95ec7c326787ce09e83330bb8480b2 ;;
        pebble-darwin-arm64) echo 4d829e2bcb4541e6d4ecd0a9cf3d1350e83699d8929a51bba5cb500aef599096 ;;
        *) return 1 ;;
    esac
}

case "$(uname -s)" in
    Linux) OS=linux ;;
    Darwin) OS=darwin ;;
    *) echo "install-pebble: no pinned binary for $(uname -s)" >&2; exit 1 ;;
esac
case "$(uname -m)" in
    x86_64 | amd64) ARCH=amd64 ;;
    arm64 | aarch64) ARCH=arm64 ;;
    *) echo "install-pebble: no pinned binary for $(uname -m)" >&2; exit 1 ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEST="$ROOT/.build/pebble"
WORK="$DEST/download"
mkdir -p "$WORK"

sha256_of() {
    if command -v sha256sum > /dev/null; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

asset="pebble-$OS-$ARCH"
expected="$(digest_of "$asset")"
if [ -x "$DEST/pebble" ] && [ "$(cat "$DEST/pebble.version" 2>/dev/null)" = "$VERSION $expected" ]; then
    echo "install-pebble: pebble $VERSION is already in $DEST"
else
    archive="$WORK/$asset.tar.gz"
    curl --fail --silent --show-error --location --retry 3 -o "$archive" "$BASE/$asset.tar.gz"
    actual="$(sha256_of "$archive")"
    if [ "$actual" != "$expected" ]; then
        echo "install-pebble: $asset.tar.gz has sha256 $actual, expected $expected" >&2
        exit 1
    fi
    # The archive holds one directory with the binary; nothing else is taken from it.
    tar -xzf "$archive" -C "$WORK"
    found="$(find "$WORK" -type f -name pebble | head -1)"
    if [ -z "$found" ]; then
        echo "install-pebble: $asset.tar.gz holds no file named pebble" >&2
        exit 1
    fi
    install -m 0755 "$found" "$DEST/pebble"
    echo "$VERSION $expected" > "$DEST/pebble.version"
    echo "install-pebble: pebble $VERSION installed in $DEST"
fi

# Whether the device name resolves to an address here, as Pebble's validator will ask.
resolves() {
    if command -v dscacheutil > /dev/null; then
        dscacheutil -q host -a name "$DEVICE_HOSTNAME" | grep -q address
    else
        getent hosts "$DEVICE_HOSTNAME" > /dev/null
    fi
}
if ! resolves; then
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
        # An ephemeral runner: map the name to IPv6 loopback, where the test's relay listens.
        echo "::1 $DEVICE_HOSTNAME" | sudo tee -a /etc/hosts > /dev/null
        echo "install-pebble: mapped $DEVICE_HOSTNAME to ::1 in /etc/hosts"
    else
        echo "install-pebble: $DEVICE_HOSTNAME does not resolve here; add '::1 $DEVICE_HOSTNAME' to /etc/hosts" >&2
    fi
fi

if [ -n "${GITHUB_ENV:-}" ]; then
    {
        echo "MIRROIR_PEBBLE_DIR=$DEST"
        echo "MIRROIR_PEBBLE_HOSTNAME=$DEVICE_HOSTNAME"
    } >> "$GITHUB_ENV"
    echo "install-pebble: MIRROIR_PEBBLE_DIR=$DEST and MIRROIR_PEBBLE_HOSTNAME=$DEVICE_HOSTNAME written to GITHUB_ENV"
else
    echo "export MIRROIR_PEBBLE_DIR=$DEST"
    echo "export MIRROIR_PEBBLE_HOSTNAME=$DEVICE_HOSTNAME"
fi
