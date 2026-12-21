#!/bin/bash
# ABOUTME: Runs the unit tests under a throwaway home, so the developer's own ~/.mirroir-mcp and settings cannot change a result.
# ABOUTME: Usage: scripts/unit-tests.sh [xctest|swift-testing|all] [swift test options]; each runner gets its own invocation; XCTest runs in parallel.

set -euo pipefail

usage="Usage: scripts/unit-tests.sh [xctest|swift-testing|all] [swift test options]"
runner="all"
case "${1:-}" in
    xctest|swift-testing|all) runner="$1"; shift ;;
    -h|--help) echo "$usage"; exit 0 ;;
    -*|"") ;;
    *) echo "Error: unknown runner '$1'" >&2; echo "$usage" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."

# Build with the real home, so the compiler and package caches stay where they are. With cargo
# the tests run on the binary that ships, the relay terminal app linked; without it, or with
# MIRROIR_DISABLE_RELAY_TUI=1, on the one that prints the manual steps. The digest stays in the
# environment because SwiftPM caches the manifest per environment: the `swift` calls below
# would otherwise read the one made before the library existed.
if [ "${MIRROIR_DISABLE_RELAY_TUI:-}" != "1" ] && command -v cargo >/dev/null; then
    echo "Relay terminal app: linked"
    bash scripts/build.sh --build-tests
    MIRROIR_RELAY_TUI_BUILT="$(shasum -a 256 target/relay-tui/libmirroir_relay_tui.a | cut -d' ' -f1)"
    export MIRROIR_RELAY_TUI_BUILT
else
    echo "Relay terminal app: not linked"
    export MIRROIR_DISABLE_RELAY_TUI=1
    swift build --build-tests
fi

home="$(mktemp -d "${TMPDIR:-/tmp}/mirroir-unit-tests.XXXXXX")"
trap 'rm -rf "$home"' EXIT

# Foundation resolves ~ through this variable, so every ~/.mirroir-mcp lookup
# (settings, permissions, skills, graphs, the debug log) lands in the throwaway
# home. The project-local settings.json is read through the working directory,
# which must stay the package root, so it is replaced by naming a file that
# does not exist.
export CFFIXED_USER_HOME="$home"
export MIRROIR_SETTINGS_FILE="$home/settings.json"

# Apple Vision compiles its text model into ~/Library/Caches the first time a
# process reads an image, about 45 s. Caches kept under .build pay that once per
# checkout rather than once per run; they hold only what macOS frameworks cache,
# nothing of mirroir's.
mkdir -p .build/unit-test-caches "$home/Library"
ln -s "$PWD/.build/unit-test-caches" "$home/Library/Caches"

# The whole XCTest suite, one xctest process per test class, as many at once
# as the Mac has cores. Most of the suite's time is tests waiting out real
# settle delays, so it is wall time that parallelism wins back. A queue of
# classes keeps every core busy until the end, where fixed shards would wait
# on whichever drew the slow classes; `swift test --parallel` would spawn a
# process per test case instead, and concurrent `swift test` runs queue on the
# .build lock, so the bundles are run with xctest directly.
run_all_xctest() {
    local bin logs workers
    bin="$(swift build --show-bin-path)"
    logs="$home/xctest"
    workers="$(sysctl -n hw.logicalcpu)"
    mkdir -p "$logs"

    # swift-testing tests are the entries listed with parentheses, "name()" or
    # "name(argument:)"; an XCTest name never has them.
    swift test list --skip-build | grep -v '(' | grep -v '^IntegrationTests\.' > "$logs/cases"

    # Classes with the most tests go first, so the long ones do not start last
    # and run alone. Each class runs from the bundle its target was built into:
    # one bundle per test target (Swift 6.4), or one bundle for the whole
    # package (the Swift 6.1 of Xcode 16).
    local class module
    cut -d/ -f1 "$logs/cases" | sort | uniq -c | sort -rn | awk '{ print $2 }' \
        | while read -r class; do
            module="${class%%.*}"
            if [ -d "$bin/$module.xctest" ]; then
                echo "$class $bin/$module.xctest"
            else
                echo "$class $(ls -d "$bin"/*PackageTests.xctest)"
            fi
        done > "$logs/queue"

    echo "XCTest: $(wc -l < "$logs/queue" | tr -d ' ') classes on $workers workers"
    local queue_status=0
    # Each class gets its own Foundation home. A pause or permission written by
    # one process must never affect another. Share only the framework caches.
    LOGS="$logs" xargs -P "$workers" -L1 sh -c '
        set -eu
        class_home=$(mktemp -d "$LOGS/home.XXXXXXXX")
        mkdir -p "$class_home/Library"
        ln -s "$PWD/.build/unit-test-caches" "$class_home/Library/Caches"
        export CFFIXED_USER_HOME="$class_home"
        export MIRROIR_SETTINGS_FILE="$class_home/settings.json"
        xcrun xctest -XCTest "$1" "$2" > "$LOGS/$1.log" 2>&1 \
            || { echo "FAILED: $1"; cat "$LOGS/$1.log"; exit 1; }
    ' sh < "$logs/queue" || queue_status=$?

    # Every listed test has to run: a class that matched nothing, or a bundle
    # that loaded none of its tests, executes fewer than were listed.
    local listed executed
    listed="$(wc -l < "$logs/cases" | tr -d ' ')"
    executed="$(grep -h -A1 "Test Suite 'Selected tests' \(passed\|failed\)" "$logs"/*.log \
        | awk '/Executed/ { total += $2 } END { print total + 0 }')"
    echo "XCTest: executed $executed of $listed tests"
    if [ "$executed" -ne "$listed" ]; then
        echo "Error: XCTest executed $executed tests, $listed listed" >&2
        return 1
    fi
    return "$queue_status"
}

status=0
if [ "$runner" = "xctest" ] || [ "$runner" = "all" ]; then
    if [ "$#" -eq 0 ]; then
        run_all_xctest || status=$?
    else
        swift test --skip-build --skip IntegrationTests --disable-swift-testing "$@" || status=$?
    fi
fi
if [ "$runner" = "swift-testing" ] || [ "$runner" = "all" ]; then
    # Serial: swift-testing runs on the cooperative pool, one thread per core,
    # and the Vision and CoreML tests block their thread until the framework
    # finishes work of its own. On a 3-core CI runner three of them at once
    # starve the pool and the run hangs; serial costs about 5 s.
    swift test --skip-build --skip IntegrationTests --disable-xctest --no-parallel "$@" || status=$?
fi
exit "$status"
