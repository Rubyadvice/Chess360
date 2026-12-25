#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/chess-mobile-core.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
for file in MBCBoard MBCMoveGenerator MBCPlayer; do
    xcrun clang++ -std=c++17 -fno-objc-arc -I "$root/Sources" -c "$root/Sources/$file.mm" -o "$scratch/$file.o"
done
xcrun clang++ -O2 -std=c++17 -Wall -Wextra -c "$root/Mobile/Engine/FunSearch.cpp" -o "$scratch/FunSearch.o"
xcrun clang++ -std=c++17 -fobjc-arc -I "$root/Sources" -I "$root/Mobile" -I "$root/Mobile/Engine" \
    "$root/Mobile/MobileChessCore.mm" "$root/Tests/MobileChessCoreTests.mm" "$scratch/"*.o \
    -framework Cocoa -o "$scratch/MobileChessCoreTests"
"$scratch/MobileChessCoreTests"
