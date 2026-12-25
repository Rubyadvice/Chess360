#!/bin/sh
# Builds the fun opponent for the Mac and plays it against simulated people. See
# FunSimulation/main.swift for what each mode prints.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
# Set FUN_BUILD to a folder to keep the built program there.
if [ -n "${FUN_BUILD:-}" ]; then
    scratch=$FUN_BUILD
    mkdir -p "$scratch"
else
    scratch=$(mktemp -d "${TMPDIR:-/tmp}/chess-fun.XXXXXX")
    trap 'rm -rf "$scratch"' EXIT
fi
for file in MBCBoard MBCMoveGenerator MBCPlayer; do
    xcrun clang++ -O2 -w -std=c++17 -fno-objc-arc -I "$root/Sources" -c "$root/Sources/$file.mm" -o "$scratch/$file.o" &
done
xcrun clang++ -O2 -std=c++17 -c "$root/Mobile/Engine/FunSearch.cpp" -o "$scratch/FunSearch.o" &
xcrun clang++ -O2 -std=c++17 -fobjc-arc -I "$root/Sources" \
    -c "$root/Mobile/MobileChessCore.mm" -o "$scratch/MobileChessCore.o" &
wait
xcrun swiftc -O -swift-version 5 -import-objc-header "$root/Mobile/MobileChess-Bridging-Header.h" \
    "$root/Mobile/Engine/"*.swift "$root/Tests/FunSimulation/main.swift" "$scratch/"*.o \
    -framework Cocoa -lc++ -o "$scratch/simulate"
[ "${1:-}" = build ] || "$scratch/simulate" "$root/Mobile/Engine/Openings.json" "$@"
