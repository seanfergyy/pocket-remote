#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -parse-as-library Mac/Sources/Remote/{Gate,Memory,Proof,Tailscale}.swift scripts/test-gate.swift -o .build/test-gate
.build/test-gate
