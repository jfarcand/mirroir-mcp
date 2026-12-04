#!/usr/bin/env bash
# ABOUTME: Pre-push gate for the runner/ Rust workspace: the fixture-mode check, then the shared
# ABOUTME: Async-IO satellite gate (validate.sh, fmt, clippy, tests) which stamps the marker hooks/pre-push reads.
#
# Tiers, run in order; the first failure aborts:
#   runner/scripts/ci/check-fixture-modes.sh  a sample fixture with a shebang must be
#                                             mode 100755 in the git index
#   .asyncio/validation/satellite-pre-push-validate.sh with SATELLITE_CARGO_DIR=runner:
#     Tier 0  .asyncio/validation/validate.sh (architectural scans, the Rust toolchain pin's
#             copies, the llm-registre limitation gates over registre.toml's scan_dirs)
#     Tier 1  cargo fmt --all -- --check
#     Tier 2  cargo clippy --workspace --all-targets --all-features
#     Tier 3  cargo test --workspace --all-features (fails when no test ran)
#
# On full success the shared gate writes "<unix time> <HEAD sha>" to
# <git-dir>/validation-passed; .asyncio/hooks/pre-push admits a push touching a path
# scripts/ci/pre-push-validated-paths names only with that marker, under 15 minutes old.
#
# Runnable from anywhere inside the repo: it cds to the repository root itself.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1

GATE=.asyncio/validation/satellite-pre-push-validate.sh
if [ ! -f "$GATE" ]; then
    echo "BLOCKED: $GATE is missing. Run: git submodule update --init --recursive .asyncio"
    exit 1
fi

# The shared gate removes any earlier marker before its first tier; this runs before it,
# so a stale marker must go here too, or a fixture failure would leave one behind.
rm -f "$(git rev-parse --absolute-git-dir)/validation-passed"

echo "--- runner fixture modes (runner/scripts/ci/check-fixture-modes.sh) ---"
if ! bash runner/scripts/ci/check-fixture-modes.sh; then
    echo ""
    echo "BLOCKED: a sample fixture lost its executable bit."
    exit 1
fi
echo ""

SATELLITE_CARGO_DIR=runner SATELLITE_FEATURES="--all-features" exec bash "$GATE" "$@"
