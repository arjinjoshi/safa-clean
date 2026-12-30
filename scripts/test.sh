#!/bin/bash
# Runs the tests. Extra arguments go to `swift test`, for example: scripts/test.sh --filter Safety
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/toolchain.sh
swift test --scratch-path .build/tests "${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"}" "${TEST_FLAGS[@]+"${TEST_FLAGS[@]}"}" "$@"
