#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
app="$PWD/out/Skydive Remote.app"
config="${CONFIG:-release}"
version="${VERSION:-0.4.0}"
flags=(--package-path Mac -c "$config" --only-use-versions-from-resolved-file)
# Releases run on both Apple silicon and Intel. Local builds only need this Mac.
if [ "${UNIVERSAL:-0}" = 1 ]; then flags+=(--arch arm64 --arch x86_64); fi
swift build "${flags[@]}"
bin="$(swift build "${flags[@]}" --show-bin-path)"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/Remote" "$app/Contents/MacOS/Remote"
mkdir -p "$app/Contents/Resources/Web"
cp Mac/Sources/Remote/Web/* "$app/Contents/Resources/Web/"
cp LICENSE NOTICE ThirdParty.txt "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Remote</string>
<key>CFBundleName</key><string>Skydive Remote</string>
<key>CFBundleIdentifier</key><string>io.github.seanfergyy.skydive-remote</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSScreenCaptureUsageDescription</key><string>Preview your main display on your paired iPhone while sharing is enabled.</string>
</dict></plist>
PLIST
identity="${MAC_SIGNING_IDENTITY:--}"
sign=(--force --options runtime --sign "$identity")
if [ "$identity" != "-" ]; then sign+=(--timestamp); fi
codesign "${sign[@]}" "$app"
codesign --verify --strict "$app"
echo "$app"
