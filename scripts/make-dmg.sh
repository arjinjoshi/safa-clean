#!/bin/bash
# Packs "dist/Safa Clean.app" into a disk image people can download and install from.
# Set NOTARY_PROFILE to a saved `notarytool` profile to notarize it. That also needs an app
# signed with a Developer ID certificate (see build-app.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
app="dist/Safa Clean.app"
dmg="dist/Safa-Clean-$(cat VERSION).dmg"
[[ -d "$app" ]] || { echo "Run scripts/build-app.sh first." >&2; exit 1; }

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
chmod 755 "$staging"
ditto "$app" "$staging/Safa Clean.app"
ln -s /Applications "$staging/Applications"
rm -f "$dmg"
cp TERMS.md "$staging/Terms and Conditions.txt"

python3 scripts/dmg-layout.py "$staging" "Safa Clean.app=160,130" "Applications=440,130" "Terms and Conditions.txt=300,290"

# Give the disk the app's logo. That needs a disk that can still be changed.
cp Resources/AppIcon.icns "$staging/.VolumeIcon.icns"
draft="$(mktemp -d)/draft.dmg"
hdiutil create -volname "Safa Clean" -srcfolder "$staging" -format UDRW -fs HFS+ -quiet "$draft"
volume=$(hdiutil attach "$draft" -nobrowse -noautoopen | sed -n 's#.*\(/Volumes/.*\)#\1#p')
xcrun SetFile -a C "$volume"
hdiutil detach "$volume" -quiet
hdiutil convert "$draft" -format UDZO -quiet -o "$dmg"
rm -rf "$(dirname "$draft")"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$dmg"
fi
(cd dist && shasum -a 256 "$(basename "$dmg")" | tee "$(basename "$dmg").sha256")
