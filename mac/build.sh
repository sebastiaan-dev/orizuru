#!/bin/sh
# Builds build/Cairn.app. Pass "debug" for a quicker, unoptimised build, or "test" for the one the UI tests use:
# build/CairnTest.app, with a remote control in it and settings of its own.
set -e
cd "$(dirname "$0")"
. ./toolchain.sh
config=${1:-release}
app=build/Cairn.app
flags=
if [ "$config" = test ]; then
  config=debug
  app=build/CairnTest.app
  # Kept apart, so it never ends up in the real one.
  flags="--scratch-path .build/remote -Xswiftc -DREMOTE"
fi
swift build -c "$config" $flags --product Cairn
swift build -c "$config" $flags --product CairnBridge
bin=$(swift build -c "$config" $flags --show-bin-path)
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Cairn" "$app/Contents/MacOS/"
cp "$bin/CairnBridge" "$app/Contents/MacOS/cairn-bridge"
cp -R "$bin"/*.bundle "$app/Contents/Resources/"
cp Resources/*.jpg "$app/Contents/Resources/"
cp -R Resources/Fonts "$app/Contents/Resources/"
cp -R Resources/Styles "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
cp ../LICENSE "$app/Contents/Resources/"
[ -z "$flags" ] || plutil -replace CFBundleIdentifier -string app.cairn.test "$app/Contents/Info.plist"
# The browser button: a folder for Chrome, and the same packed for Firefox and Zen.
button="$app/Contents/Resources/Browser/Cairn Button"
mkdir -p "$button/icons"
cp ../browser/*.js ../browser/*.json ../browser/*.html ../browser/*.css Resources/Fonts/Figtree.ttf "$button/"
cp ../browser/icons/*.png "$button/icons/"
(cd "$button" && zip -qrX ../Cairn.xpi .)
if [ ! -f build/Cairn.icns ] || [ Resources/icon.png -nt build/Cairn.icns ]; then
  rm -rf build/Cairn.iconset && mkdir -p build/Cairn.iconset
  for size in 16 32 128 256 512; do
    sips -z $size $size Resources/icon.png --out "build/Cairn.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Resources/icon.png --out "build/Cairn.iconset/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns build/Cairn.iconset -o build/Cairn.icns
fi
cp build/Cairn.icns "$app/Contents/Resources/"
# "-" signs for this Mac only. Set CAIRN_IDENTITY to a Developer ID to share the app.
codesign --force --deep --options runtime --sign "${CAIRN_IDENTITY:--}" "$app"
echo "Built mac/$app"
