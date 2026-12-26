#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library iOS/SkydiveRemote/Address.swift scripts/test-address.swift -o "$out/test"
"$out/test"
