#!/bin/bash
# Compiles the iPhone app without an Apple account. The simulator's keychain wants a local signature. SDK=iphoneos CONFIG=Release checks what a real iPhone gets.
set -euo pipefail
cd "$(dirname "$0")/.."
signing=(CODE_SIGNING_ALLOWED=NO)
[ "${SDK:-iphonesimulator}" = iphonesimulator ] && signing=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)
xcodebuild build -quiet -project iOS/SkydiveRemote.xcodeproj -scheme SkydiveRemote -configuration "${CONFIG:-Debug}" -sdk "${SDK:-iphonesimulator}" \
    -derivedDataPath .build/ios ARCHS=arm64 "${signing[@]}"
echo "Built Skydive Remote. The iPhone helper isn’t published yet, so this controls your Mac only."
