#!/usr/bin/env python3
# ABOUTME: Runs real tool calls through a built mirroir-mcp over stdio, in a throwaway home, and fails when it crashes.
# ABOUTME: Usage: scripts/ci/release-binary-check.py <mirroir-mcp binary>; release.yml runs it before anything is published.
"""A release build can crash where the debug build the tests run does not: the
optimizer of one toolchain wrote a type name the Swift runtime could not read,
and every tools/call ended in a segmentation fault while tools/list answered.
The tools below send nothing to a window, so no iPhone is needed: a tool that
answers with an error has still been served."""

import json
import os
import signal
import subprocess
import sys
import tempfile
import threading

SECONDS = 60
TOOLS = ["status", "list_skills", "list_targets"]


def requests():
    yield {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
        "protocolVersion": "2025-06-18", "capabilities": {},
        "clientInfo": {"name": "release-binary-check", "version": "1"}}}
    yield {"jsonrpc": "2.0", "method": "notifications/initialized"}
    yield {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}
    for number, tool in enumerate(TOOLS, start=3):
        yield {"jsonrpc": "2.0", "id": number, "method": "tools/call",
               "params": {"name": tool, "arguments": {}}}


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: release-binary-check.py <mirroir-mcp binary>")
    binary = os.path.abspath(sys.argv[1])
    waiting = {message["id"]: message.get("params", {}).get("name", message["method"])
               for message in requests() if "id" in message}
    problems = []
    with tempfile.TemporaryDirectory() as home:
        env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, MIRROIR_UPDATE_CHECK="false")
        server = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env, cwd=home)
        timer = threading.Timer(SECONDS, server.kill)
        timer.start()
        try:
            for message in requests():
                server.stdin.write((json.dumps(message) + "\n").encode())
            server.stdin.flush()
            while waiting:
                line = server.stdout.readline()
                if not line:
                    break
                reply = json.loads(line)
                name = waiting.pop(reply.get("id"), None)
                if name and "result" not in reply:
                    problems.append(f"{name}: {reply.get('error')}")
            server.stdin.close()
        except BrokenPipeError:
            pass
        code = server.wait()
        timer.cancel()
    problems += [f"{name}: no answer" for name in waiting.values()]
    if code != 0:
        problems.append(f"the server ended with {signal.Signals(-code).name if code < 0 else code}")
    if problems:
        sys.exit("FAILED: " + "; ".join(problems))
    print(f"OK: tools/list and {', '.join(TOOLS)} answered, and the server ended cleanly")


if __name__ == "__main__":
    main()
