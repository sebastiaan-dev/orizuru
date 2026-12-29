#!/bin/sh
# Runs the Swift tests. Works with Xcode or with only the Command Line Tools. "ui" as the first word builds the app for the UI
# tests and runs those instead. They use a window behind yours, and never your library, settings, mouse or keyboard.
set -e
cd "$(dirname "$0")"
. ./toolchain.sh
if [ "$1" = ui ]; then
  shift
  rm -rf build/ui
  ./build.sh test
  CAIRN_UI="$PWD/build/CairnTest.app" exec swift test $TEST_FLAGS --filter "${1:-CairnUITests}"
fi
exec swift test $TEST_FLAGS --skip CairnUITests "$@"
