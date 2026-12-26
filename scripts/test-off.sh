#!/bin/bash
# iPhone control is switched off in this version. This checks that it stays off.
set -euo pipefail
cd "$(dirname "$0")/.."
# The app may hold no address or link for a helper anywhere, and only one place may open links.
if grep -rnE 'ictrl://|:8200' iOS; then echo "FAILED: the app can reach a helper" >&2; exit 1; fi
[ "$(grep -rn 'UIApplication.shared.open(' iOS --include=*.swift | grep -vc 'open(link)')" = 0 ] || { echo "FAILED: a link is opened somewhere else" >&2; exit 1; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Mac/Sources/Remote/Proof.swift iOS/SkydiveRemote/Wire.swift iOS/SkydiveRemote/Phone/{Envelope,Helper}.swift scripts/test-off.swift -o "$work/test"
"$work/test"
