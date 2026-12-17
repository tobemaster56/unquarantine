#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
TEST_BIN="$ROOT_DIR/build/unquarantine-tests"
mkdir -p "$ROOT_DIR/build"

echo "==> Compiling test suite..."
swiftc \
  -framework AppKit \
  -framework Foundation \
  "$ROOT_DIR/Sources/Models.swift" \
  "$ROOT_DIR/Sources/AppLogger.swift" \
  "$ROOT_DIR/Sources/QuarantineService.swift" \
  "$ROOT_DIR/Sources/GatekeeperLogParser.swift" \
  "$ROOT_DIR/Tests/run_tests.swift" \
  -o "$TEST_BIN"

echo "==> Running tests..."
"$TEST_BIN"
rm -f "$TEST_BIN"
