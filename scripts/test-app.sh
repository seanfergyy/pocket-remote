#!/bin/bash
# Needs a build first: CONFIG=debug scripts/build-mac.sh
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
server=""
trap '[ -z "$server" ] || kill "$server" 2>/dev/null || true; rm -rf "$work"' EXIT
swiftc -parse-as-library Mac/Sources/Remote/Proof.swift iOS/SkydiveRemote/{Wire,Bridge}.swift scripts/test-app.swift -o "$work/test"
Mac/.build/debug/Remote --demo > "$work/port" &
server=$!
for _ in $(seq 1 100); do [ -s "$work/port" ] && break; sleep 0.1; done
read -r port _ < "$work/port"
"$work/test" "$port"
