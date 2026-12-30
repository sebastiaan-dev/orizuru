#!/bin/sh
# Builds build/Orizuru.app. Pass "debug" for a quicker, unoptimised build, or "test" for the one the UI tests use:
# build/OrizuruTest.app, with a remote control in it and settings of its own.
set -e
cd "$(dirname "$0")"
. ./toolchain.sh
config=${1:-release}
app=build/Orizuru.app
flags=
if [ "$config" = test ]; then
  config=debug
  app=build/OrizuruTest.app
  # Kept apart, so it never ends up in the real one.
  flags="--scratch-path .build/remote -Xswiftc -DREMOTE"
fi
swift build -c "$config" $flags --product Orizuru
swift build -c "$config" $flags --product OrizuruBridge
bin=$(swift build -c "$config" $flags --show-bin-path)
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Orizuru" "$app/Contents/MacOS/"
cp "$bin/OrizuruBridge" "$app/Contents/MacOS/orizuru-bridge"
cp -R "$bin"/*.bundle "$app/Contents/Resources/"
cp Resources/*.jpg "$app/Contents/Resources/"
cp -R Resources/Fonts "$app/Contents/Resources/"
cp -R Resources/Styles "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
cp ../LICENSE "$app/Contents/Resources/"
[ -z "$flags" ] || plutil -replace CFBundleIdentifier -string app.orizuru.test "$app/Contents/Info.plist"
# The browser button: a folder for Chrome, and the same packed for Firefox and Zen.
button="$app/Contents/Resources/Browser/Orizuru Button"
mkdir -p "$button/icons"
cp ../browser/*.js ../browser/*.json ../browser/*.html ../browser/*.css Resources/Fonts/Figtree.ttf "$button/"
cp ../browser/icons/*.png "$button/icons/"
(cd "$button" && zip -qrX ../Orizuru.xpi .)
if [ ! -f build/Orizuru.icns ] || [ Resources/icon.png -nt build/Orizuru.icns ]; then
  rm -rf build/Orizuru.iconset && mkdir -p build/Orizuru.iconset
  for size in 16 32 128 256 512; do
    sips -z $size $size Resources/icon.png --out "build/Orizuru.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Resources/icon.png --out "build/Orizuru.iconset/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns build/Orizuru.iconset -o build/Orizuru.icns
fi
cp build/Orizuru.icns "$app/Contents/Resources/"
# "-" signs for this Mac only. Set ORIZURU_IDENTITY to a Developer ID to share the app.
codesign --force --deep --options runtime --sign "${ORIZURU_IDENTITY:--}" "$app"
echo "Built mac/$app"
