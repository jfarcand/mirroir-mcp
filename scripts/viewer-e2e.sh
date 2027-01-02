#!/bin/bash
# ABOUTME: End-to-end test of the live viewer: serve --viewer against FakeMirroring, a headless browser clicks "General".
# ABOUTME: Runs serve under a throwaway home with its own token, password and permissions, on ports apart from a real serve.

set -euo pipefail

cd "$(dirname "$0")/.."

binary="${MIRROIR_BINARY:-.build/release/mirroir-mcp}"
fake_app="${FAKE_MIRRORING_APP:-.build/release/FakeMirroring.app}"
bundle_id="com.jfarcand.FakeMirroring"
mcp_port="${VIEWER_E2E_MCP_PORT:-18765}"
viewer_port="${VIEWER_E2E_VIEWER_PORT:-18766}"
vnc_port="${VIEWER_E2E_VNC_PORT:-15901}"
: "${MIRROIR_PLAYWRIGHT_HOME:?set MIRROIR_PLAYWRIGHT_HOME to the directory holding node_modules/@playwright/test}"

for path in "$binary" "$fake_app"; do
    [ -e "$path" ] || { echo "Error: $path is missing; build it first" >&2; exit 1; }
done
binary="$(cd "$(dirname "$binary")" && pwd)/$(basename "$binary")"

home="$(mktemp -d "${TMPDIR:-/tmp}/mirroir-viewer-e2e.XXXXXX")"
serve_pid=""
cleanup() {
    if [ -n "$serve_pid" ]; then
        kill "$serve_pid" 2>/dev/null || true
        # serve holds a screen-capture slot; later lanes of the same binary need it back.
        wait "$serve_pid" 2>/dev/null || true
    fi
    # Leave no floating FakeMirroring behind; later lanes launch their own.
    osascript -e "quit app id \"$bundle_id\"" 2>/dev/null || true
    rm -rf "$home"
}
trap cleanup EXIT

# The token and password files must be private, in a private directory.
umask 077
mkdir -p "$home/.mirroir-mcp"
openssl rand -hex 32 > "$home/.mirroir-mcp/serve-token"
openssl rand -hex 4 > "$home/.mirroir-mcp/viewer-password"
# The viewer's clicks are tool calls under permissions.json.
echo '{"allow": ["*"]}' > "$home/.mirroir-mcp/permissions.json"

# A fresh FakeMirroring shows its Settings screen, where "General" is.
osascript -e "quit app id \"$bundle_id\"" 2>/dev/null || true
for _ in $(seq 1 20); do pgrep -x FakeMirroring >/dev/null || break; sleep 0.5; done
pkill -9 -x FakeMirroring 2>/dev/null || true
open --env FAKEMIRRORING_FLOATING=1 "$fake_app"
sleep 3

# The working directory is the throwaway home, so no project .mirroir-mcp/ is read.
(cd "$home" && exec env CFFIXED_USER_HOME="$home" MIRROIR_SETTINGS_FILE="$home/settings.json" \
    MIRROIR_BUNDLE_ID="$bundle_id" \
    "$binary" serve --port "$mcp_port" --token-file "$home/.mirroir-mcp/serve-token" \
    --viewer --viewer-port "$viewer_port" --vnc-port "$vnc_port") > "$home/serve.log" 2>&1 &
serve_pid=$!

for _ in $(seq 1 60); do
    curl -s -o /dev/null "http://127.0.0.1:$viewer_port/" && break
    kill -0 "$serve_pid" 2>/dev/null || { cat "$home/serve.log" >&2; exit 1; }
    sleep 0.5
done

status=0
NODE_PATH="$MIRROIR_PLAYWRIGHT_HOME/node_modules" \
    VIEWER_PORT="$viewer_port" MIRROIR_BINARY="$binary" MCP_URL="http://127.0.0.1:$mcp_port/mcp" \
    TOKEN_FILE="$home/.mirroir-mcp/serve-token" \
    node scripts/viewer-e2e/viewer-e2e.js || status=$?
if [ "$status" -ne 0 ]; then
    echo "--- serve log ---" >&2
    tail -50 "$home/serve.log" >&2
    echo "--- debug log ---" >&2
    tail -50 "$home/.mirroir-mcp/debug.log" >&2 2>/dev/null || true
fi
exit "$status"
