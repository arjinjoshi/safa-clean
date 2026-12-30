# Sourced by the other scripts. Uses Xcode when it's ready. Otherwise falls back to Apple's
# Command Line Tools, which need extra paths for SwiftUI and Swift Testing.
BUILD_FLAGS=()
TEST_FLAGS=()
if [[ "$(xcode-select -p 2>/dev/null)" == */CommandLineTools ]] || ! swift --version >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
if [[ "${DEVELOPER_DIR:-}" == */CommandLineTools ]]; then
  # SDKs from macOS 27 on need a SwiftUI plugin that only Xcode includes.
  SDKROOT="$(ls -d "$DEVELOPER_DIR"/SDKs/MacOSX26.*.sdk "$DEVELOPER_DIR"/SDKs/MacOSX15.*.sdk 2>/dev/null | head -1)"
  export SDKROOT
  frameworks="$DEVELOPER_DIR/Library/Developer/Frameworks"
  BUILD_FLAGS=(--build-system native)
  TEST_FLAGS=(
    -Xswiftc -F -Xswiftc "$frameworks"
    -Xswiftc -plugin-path -Xswiftc "$DEVELOPER_DIR/usr/lib/swift/host/plugins/testing"
    -Xlinker -F -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$frameworks"
    -Xlinker -rpath -Xlinker "$DEVELOPER_DIR/Library/Developer/usr/lib"
  )
fi
