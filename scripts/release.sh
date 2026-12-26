#!/bin/bash
# Builds a universal, Developer ID signed and notarized disk image.
# Needs MAC_SIGNING_IDENTITY ("Developer ID Application: …") and a notarytool
# keychain profile named in NOTARY_PROFILE. See RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${VERSION:?Set VERSION, for example 0.2.0}"
: "${MAC_SIGNING_IDENTITY:?Set MAC_SIGNING_IDENTITY to your Developer ID Application identity}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool keychain profile}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION must look like 0.2.0" >&2; exit 1; }
case "$MAC_SIGNING_IDENTITY" in "Developer ID Application:"*) ;; *) echo "Use a Developer ID Application identity." >&2; exit 1;; esac

UNIVERSAL=1 CONFIG=release scripts/build-mac.sh
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/image"
ditto "out/Skydive Remote.app" "$work/image/Skydive Remote.app"
ln -s /Applications "$work/image/Applications"
image="out/Skydive-Remote-$VERSION.dmg"
rm -f "$image"
hdiutil create -volname "Skydive Remote" -srcfolder "$work/image" -format UDZO "$image"
codesign --force --timestamp --sign "$MAC_SIGNING_IDENTITY" "$image"
xcrun notarytool submit "$image" --keychain-profile "$NOTARY_PROFILE" ${NOTARY_KEYCHAIN:+--keychain "$NOTARY_KEYCHAIN"} --wait
xcrun stapler staple "$image"
spctl --assess --type open --context context:primary-signature --verbose "$image"
(cd out && shasum -a 256 "Skydive-Remote-$VERSION.dmg" > "Skydive-Remote-$VERSION.dmg.sha256")
echo "$image"
