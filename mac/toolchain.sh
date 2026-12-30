# The macOS 27 SDK makes @State a macro whose plugin only ships with Xcode, so the
# Command Line Tools build against the newest 26.x SDK instead.
tools=/Library/Developer/CommandLineTools
if [ "$(xcode-select -p)" = "$tools" ]; then
  SDKROOT=$(ls -d "$tools"/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)
  if [ -z "$SDKROOT" ]; then
    echo "Orizuru needs the macOS 26 SDK. Update the Command Line Tools or install Xcode." >&2
    exit 1
  fi
  export SDKROOT
  TEST_FLAGS="-Xswiftc -plugin-path -Xswiftc $tools/usr/lib/swift/host/plugins/testing"
fi
