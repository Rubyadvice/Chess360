#!/bin/bash
# Rebuilds ../Openings.json. Pass a folder holding a.tsv ... e.tsv from lichess-org/chess-openings.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
clang++ -O2 -std=c++17 "$here/BuildOpenings.cpp" "$here/../FunSearch.cpp" -o "$scratch/BuildOpenings"
"$scratch/BuildOpenings" "$1" "$here/../Openings.json"
