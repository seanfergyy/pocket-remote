#!/bin/bash
# Installs Skydive Remote on the iPhone connected to this Mac.
# The helper that iPhone control needs isn't published yet.
#   scripts/install-iphone.sh          builds, signs with your own Apple account and installs it
#   scripts/install-iphone.sh --check  only builds it, unsigned
# Run it again to update, or when a free account's 7 days are over.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "✗ $1" >&2; exit 1; }
say() { echo "▸ $1"; }
note="The iPhone helper isn’t published yet, so this controls your Mac only."
check=0; [ "${1:-}" = --check ] && check=1
local=iOS/Config/Signing.local.xcconfig
work="$PWD/.build/iphone"; mkdir -p "$work"

xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 || fail "Xcode’s iOS support is missing. Open Xcode > Settings > Components and get iOS."

if [ $check = 0 ]; then
    # The team is in the certificate itself. The code in its name is a person's, not the team's.
    if [ ! -f "$local" ]; then
        name="$(security find-identity -v -p codesigning | sed -nE 's/.*"(Apple Development: [^"]*)".*/\1/p' | head -1)"
        [ -n "$name" ] || fail "No Apple Development certificate. In Xcode open Settings > Apple Accounts, add your account, then Manage Certificates > + > Apple Development."
        team="$(security find-certificate -c "$name" -p | openssl x509 -noout -subject -nameopt multiline | awk -F' = ' '/organizationalUnitName/ { print $2; exit }')"
        [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "Couldn’t read your team. Copy iOS/Config/Signing.example.xcconfig to $local and fill it in."
        # Apple allows each app id only once in the world, so yours carries your team.
        printf 'DEVELOPMENT_TEAM = %s\nAPP_PREFIX = %s\n' "$team" "${APP_PREFIX:-io.github.seanfergyy.$(echo "$team" | tr '[:upper:]' '[:lower:]')}" > "$local"
        say "Saved your team in $local. Git ignores that file."
    fi
    xcrun devicectl list devices --quiet --json-output "$work/devices.json" >/dev/null || fail "Couldn’t look for an iPhone."
    phone="$(/usr/bin/python3 -I - "$work/devices.json" <<'PY'
import json, sys
found = [d for d in json.load(open(sys.argv[1]))["result"]["devices"]
         if d.get("hardwareProperties", {}).get("deviceType") == "iPhone" and d["hardwareProperties"].get("reality") == "physical"
         and d.get("connectionProperties", {}).get("tunnelState") != "unavailable"]
if len(found) != 1: sys.exit("No iPhone is connected. Use a cable, unlock it and tap Trust." if not found else "More than one iPhone is connected. Unplug the others.")
if found[0].get("connectionProperties", {}).get("pairingState") != "paired": sys.exit("Unlock the iPhone, tap Trust, and try again.")
if found[0].get("deviceProperties", {}).get("developerModeStatus") != "enabled": sys.exit("Turn on Settings > Privacy & Security > Developer Mode on the iPhone. It restarts. Then try again.")
print(found[0]["hardwareProperties"]["udid"])
PY
)" || exit 1
    signing=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration -destination "id=$phone" -xcconfig "$PWD/$local")
else
    signing=(CODE_SIGNING_ALLOWED=NO -destination "generic/platform=iOS")
fi

say "Building Skydive Remote…"
xcodebuild build -quiet -project iOS/SkydiveRemote.xcodeproj -scheme SkydiveRemote -configuration Release -derivedDataPath "$work/app" ARCHS=arm64 "${signing[@]}"
app="$work/app/Build/Products/Release-iphoneos/SkydiveRemote.app"

if [ $check = 1 ]; then echo "✓ Skydive Remote builds for an iPhone. Nothing was signed or installed. $note"; exit 0; fi
say "Installing it on your iPhone…"
xcrun devicectl device install app --quiet --device "$phone" "$app"
echo "✓ Installed Skydive Remote. $note"
echo "  First time: on the iPhone open Settings > General > VPN & Device Management and trust your own account."
