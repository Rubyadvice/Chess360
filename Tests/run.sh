#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/chess-tests.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

if [ "$#" -eq 0 ]; then
    xcodebuild -project "$root/MBChess.xcodeproj" -scheme MBChess \
        -configuration Development -destination 'generic/platform=macOS' \
        -derivedDataPath "$scratch/build" CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=YES build
    set -- "$scratch/build/Build/Products/Development/Vienna Chess.app"
fi

app="$1"
xcrun clang++ -std=c++17 -I "$root/Sources" "$root/Tests/ChessRegressionTests.mm" \
    -framework Cocoa -framework GameKit -o "$scratch/ChessRegressionTests"
"$scratch/ChessRegressionTests" "$app/Contents/MacOS/Vienna Chess.debug.dylib" "$scratch"
python3 "$root/Tests/EngineChecks.py" "$app/Contents/Resources"
