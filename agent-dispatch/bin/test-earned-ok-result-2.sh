#!/usr/bin/env bash
# Earned-ok regressions are split across the main suite and the -2/-3 wrappers.
# This is share 2; the main file owns case bodies, labels, and --all.
set -uo pipefail
BIN_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cases=$(bash "$BIN_DIR/test-earned-ok-result.sh" --list 2) || exit $?
failures=0
for test_case in $cases; do
  # The shared reporter invokes --case and retains labels and timing retries.
  bash "$BIN_DIR/test-earned-ok-result.sh" --report-case "$test_case" || failures=$((failures + 1))
done
[ "$failures" -eq 0 ]
