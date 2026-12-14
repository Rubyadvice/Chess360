#!/bin/sh
# Xcode Cloud runs this after each xcodebuild action. After an archive meant for TestFlight it
# writes the "What to Test" notes internal testers see, from the latest commit messages.
set -e

if [ "$CI_XCODEBUILD_ACTION" != "archive" ] || [ -z "$CI_APP_STORE_SIGNED_APP_PATH" ]; then
    exit 0
fi

NOTES_DIR="$CI_PRIMARY_REPOSITORY_PATH/TestFlight"
mkdir -p "$NOTES_DIR"
{
    echo "Vienna Chess build $CI_BUILD_NUMBER (${CI_BRANCH:-$CI_TAG})"
    echo
    git -C "$CI_PRIMARY_REPOSITORY_PATH" log -8 --pretty=format:"• %s" || true
} | cut -c 1-4000 > "$NOTES_DIR/WhatToTest.en-US.txt"

echo "TestFlight notes:"
cat "$NOTES_DIR/WhatToTest.en-US.txt"
