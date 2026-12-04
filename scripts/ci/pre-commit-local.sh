#!/usr/bin/env bash
# ABOUTME: mirroir-mcp's own pre-commit checks, run by the shared .asyncio/hooks/pre-commit after its checks pass
# ABOUTME: swift build when Swift is staged, then the MCP protocol and tool-schema probe when MCP files are staged
#
# The shared hook (Async-IO/build-config hooks/pre-commit) covers secrets, submodule
# rewinds, the license and ABOUTME headers and backup files for every Async-IO repo.
# What only this repo knows how to check lives here. It runs from the repository root
# with the staged index in place; a non-zero exit refuses the commit.

set -euo pipefail

# The debug binary swift build leaves behind, which the MCP probe drives over stdio.
BINARY=".build/debug/mirroir-mcp"
# The newest (stateless) MCP revision server/discover must lead with.
MODERN_PROTOCOL="2026-07-28"
# The newest initialize-era revision initialize must negotiate.
INITIALIZE_PROTOCOL="2025-11-25"

staged() {
    git diff --cached --name-only --diff-filter=ACM | grep -E "$1" || true
}

# Check that staged Swift files compile.
check_swift_build() {
    [ -n "$(staged '\.swift$')" ] || return 0
    echo "Running swift build..."
    if ! swift build 2>&1; then
        echo ""
        echo "ERROR: Commit blocked - swift build failed!"
        echo "Please fix compilation errors before committing."
        return 1
    fi
    echo "Swift build passed"
}

# Run MCP compliance validation when MCP-related files are changed.
check_mcp_compliance() {
    [ -n "$(staged '(MCPServer|Tool|protocol|MCP)')" ] || return 0
    echo "MCP-related files changed - running MCP compliance validation..."

    # Reuse the debug binary already built by check_swift_build.
    if [ ! -x "$BINARY" ]; then
        echo "WARNING: Debug binary not found, skipping MCP compliance check"
        return 0
    fi

    # Quick MCP protocol version check, both eras: server/discover leads with
    # the newest (stateless) revision; initialize negotiates the newest
    # initialize-era one.
    local version_result
    version_result=$(printf '%s\n' \
        '{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{}}' \
        '{"jsonrpc":"2.0","id":2,"method":"initialize","params":{}}' \
        | "$BINARY" 2>/dev/null | head -2)

    if ! echo "$version_result" | MODERN="$MODERN_PROTOCOL" INIT="$INITIALIZE_PROTOCOL" python3 -c "
import os, sys, json
discover = json.loads(sys.stdin.readline())
initialize = json.loads(sys.stdin.readline())
assert discover['result']['supportedVersions'][0] == os.environ['MODERN'], \
    f'server/discover must lead with {os.environ[\"MODERN\"]}, got: {discover[\"result\"][\"supportedVersions\"]}'
assert initialize['result']['protocolVersion'] == os.environ['INIT'], \
    f'initialize must negotiate {os.environ[\"INIT\"]}, got: {initialize[\"result\"][\"protocolVersion\"]}'
assert initialize['result']['serverInfo']['name'] == 'mirroir-mcp'
assert initialize.get('jsonrpc') == '2.0'
print('OK')
" 2>&1 | grep -q "OK"; then
        echo ""
        echo "ERROR: Commit blocked - MCP protocol compliance failed!"
        echo "server/discover must lead with $MODERN_PROTOCOL (latest MCP spec), and initialize must negotiate $INITIALIZE_PROTOCOL."
        return 1
    fi

    # Quick tools/list validation.
    local tools_result
    tools_result=$(printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}\n' \
        | "$BINARY" --dangerously-skip-permissions 2>/dev/null | tail -1)

    if ! echo "$tools_result" | python3 -c "
import sys, json
obj = json.loads(sys.stdin.readline())
tools = obj['result']['tools']
for t in tools:
    assert 'name' in t, 'Tool missing name'
    assert 'description' in t, f'{t[\"name\"]}: missing description'
    assert 'inputSchema' in t, f'{t[\"name\"]}: missing inputSchema'
print('OK')
" 2>&1 | grep -q "OK"; then
        echo ""
        echo "ERROR: Commit blocked - Tool schema validation failed!"
        echo "All tools must have name, description, and inputSchema fields."
        return 1
    fi

    echo "MCP compliance check passed"
}

checks_passed=true
check_swift_build || checks_passed=false
check_mcp_compliance || checks_passed=false
[ "$checks_passed" = true ] || exit 1
echo "mirroir-mcp pre-commit checks passed"
