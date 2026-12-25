#!/bin/bash
# Rebuilds ../Meshes and ../Wood from main.swift. Needs only Xcode's command line tools.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -O "$here/main.swift" -o "$scratch/generate"
mkdir -p "$here/../Meshes" "$here/../Wood"
"$scratch/generate" "$here/.." "$scratch"
for model in "$scratch"/*.usda; do
    usdcat "$model" -o "$here/../Meshes/$(basename "$model" .usda).usdc"
done
