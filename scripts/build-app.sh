#!/bin/bash
# Builds "dist/Clean My App.app".
#   scripts/build-app.sh           release build for Apple silicon and Intel
#   scripts/build-app.sh --debug   quick build for this Mac only
# Set SIGN_IDENTITY to a "Developer ID Application" certificate for a build that opens
# without a warning on other Macs. Without it, the app is signed ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/toolchain.sh
flags=("${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"}" --product CleanMyApp)

if [[ "${1:-}" == --debug ]]; then
  app="dist/debug/Clean My App.app"
  swift build "${flags[@]}"
  binaries=(.build/debug/CleanMyApp)
else
  app="dist/Clean My App.app"
  pids=()
  for arch in arm64 x86_64; do
    swift build -c release --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch" "${flags[@]}" &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do wait "$pid"; done
  binaries=(.build/arm64/release/CleanMyApp .build/x86_64/release/CleanMyApp)
fi

if [[ ! -f Resources/AppIcon.icns || scripts/make-icon.swift -nt Resources/AppIcon.icns ]]; then
  swift scripts/make-icon.swift .build/AppIcon.iconset docs/images/logo.png
  iconutil --convert icns .build/AppIcon.iconset --output Resources/AppIcon.icns
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/CleanMyApp"
cp Resources/AppIcon.icns TERMS.md "$app/Contents/Resources/"
sed "s/VERSION/$(cat VERSION)/" Resources/Info.plist > "$app/Contents/Info.plist"
timestamp=--timestamp
[[ "${SIGN_IDENTITY:--}" == - ]] && timestamp=--timestamp=none
codesign --force --options runtime $timestamp --entitlements Resources/CleanMyApp.entitlements \
  --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app ($(lipo -archs "$app/Contents/MacOS/CleanMyApp"))"
