#!/bin/bash
# Builds MyFLAC.app (Intel + Apple chips), MyFLAC.zip (for the app's own updates) and MyFLAC.dmg. Runs on a Mac.
#   BUILD=<number> VERSION=<text> OUT=<folder> macos/build.sh
set -euo pipefail
cd "$(dirname "$0")"
BUILD=${BUILD:-1}; VERSION=${VERSION:-dev}; OUT=${OUT:-out}
CLIENT_ID=$(tr -d ' \n' < google-client-id.txt)
rm -rf "$OUT" && mkdir -p "$OUT/obj"
APP="$OUT/MyFLAC.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos12.0" -module-name MyFLAC Sources/*.swift -o "$OUT/obj/MyFLAC-$arch"
done
lipo -create "$OUT/obj/MyFLAC-arm64" "$OUT/obj/MyFLAC-x86_64" -output "$APP/Contents/MacOS/MyFLAC"
sed -e "s/__BUILD__/$BUILD/" -e "s/__VERSION__/$VERSION/" -e "s/__CLIENT_ID__/$CLIENT_ID/" Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
# icon: macOS shows it as it is, so icon.png has Apple's rounded shape, margin and shadow drawn in
ICON="$OUT/obj/AppIcon.iconset"; mkdir -p "$ICON"
for s in 16 32 128 256 512; do
  sips -z $s $s icon.png --out "$ICON/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); sips -z $d $d icon.png --out "$ICON/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICON" -o "$APP/Contents/Resources/AppIcon.icns"
# no paid Apple signature: a local ("ad-hoc") one, which Apple chips require to run at all. It says the app is the one
# named io.github.soiwibu.myflac (not "this exact build"), so macOS keeps what the person allowed (the whole-Mac PEQ's
# permission to take other apps' sound) after every update.
codesign --force --deep --sign - --requirements '=designated => identifier "io.github.soiwibu.myflac"' "$APP"
codesign --verify --verbose=2 "$APP"
codesign -d -r- "$APP" 2>&1 | grep -F 'designated => identifier "io.github.soiwibu.myflac"'
(cd "$OUT" && ditto -c -k --keepParent MyFLAC.app MyFLAC.zip)
STAGE="$OUT/obj/dmg"; mkdir -p "$STAGE"; cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
hdiutil create -volname MyFLAC -srcfolder "$STAGE" -ov -format UDZO "$OUT/MyFLAC.dmg" >/dev/null
rm -rf "$OUT/obj"
ls -l "$OUT"
