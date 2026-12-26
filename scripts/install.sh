#!/bin/bash
# Builds Skydive Remote from this folder and installs it for the current user.
# No sudo. Does not change privacy settings or install anything else.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "✗ $1" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "Skydive Remote runs on a Mac."
[ "$(id -u)" != 0 ] || fail "Run this without sudo."
os="$(sw_vers -productVersion)"
[ "${os%%.*}" -ge 26 ] || fail "macOS 26 or later is required. This Mac has $os."
xcode-select -p >/dev/null 2>&1 || fail "Install Apple's developer tools with: xcode-select --install. Then run this again."
swift="$(swift --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+)\.([0-9]+).*/\1 \2/p' | head -1)"
read -r major minor <<<"${swift:-0 0}"
[ "$major" -gt 6 ] || { [ "$major" -eq 6 ] && [ "$minor" -ge 2 ]; } ||
  fail "Swift 6.2 or later is required. Update Xcode or the Command Line Tools."

echo "Building. The first build takes a few minutes…"
scripts/build-mac.sh

folder="$HOME/Applications"
target="$folder/Skydive Remote.app"
mkdir -p "$folder"
if [ -e "$target" ]; then
  # Only stop the copy being replaced.
  pkill -f "^$target/Contents/MacOS/Remote" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "^$target/Contents/MacOS/Remote" >/dev/null || break; sleep 0.3; done
  # The old version is kept, zipped so macOS doesn't see two copies of one app.
  old="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$target/Contents/Info.plist" 2>/dev/null || echo unknown)"
  backup="$folder/Skydive Remote $old backup $(date +%Y-%m-%d-%H%M%S).zip"
  ditto -c -k --keepParent "$target" "$backup"
  rm -rf "$target.old"
  mv "$target" "$target.old"
fi
if ditto "out/Skydive Remote.app" "$target"; then
  rm -rf "$target.old"
else
  rm -rf "$target"
  [ -e "$target.old" ] && mv "$target.old" "$target"
  fail "Could not copy the app."
fi
open "$target"
echo "✓ Installed $target"
[ -z "${backup:-}" ] || echo "  The version before this one is in: $backup"
echo "  Look for Remote next to the clock. After an update, macOS may ask for permissions again."
