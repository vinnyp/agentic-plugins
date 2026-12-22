#!/usr/bin/env bash
# Keep the bin test entry point compatible with the conformance suite location.
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
exec bash "$SELF_DIR/../test/test-conformance-worker.sh" "$@"
