#!/bin/bash
# The rules for controlling the iPhone, with a pretend phone and a pretend Claude.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
swiftc -suppress-warnings -parse-as-library Mac/Sources/Remote/Proof.swift iOS/SkydiveRemote/Wire.swift \
    iOS/SkydiveRemote/Phone/{Envelope,Helper,Page,Apps,Policy,Limits,Claude,Worker}.swift scripts/test-phone.swift -o "$work/test"
"$work/test"
