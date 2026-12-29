#!/bin/sh
# Runs the Swift tests. Works with Xcode or with only the Command Line Tools.
set -e
cd "$(dirname "$0")"
. ./toolchain.sh
exec swift test $TEST_FLAGS "$@"
