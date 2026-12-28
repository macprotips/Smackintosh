#!/bin/bash
# Builds Hackintosh.app next to this script.
# `./build.sh install` then moves it to Applications. Quit it first. It shouldn't run from an external drive: if that
# disconnects, the app crashes.
# `./build.sh release` also packs it into a signed disk image. With NOTARY_PROFILE set (a profile saved by
# `xcrun notarytool store-credentials`), it has Apple notarize that image, so it opens on other Macs without a warning.
set -euo pipefail
cd "$(dirname "$0")"
app=Hackintosh.app version=1.51 build=52 release=${1:-}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
if [ ! -f "$app/Contents/Resources/Hackintosh.icns" ] || [ icon.swift -nt "$app/Contents/Resources/Hackintosh.icns" ]; then
  swift icon.swift "$tmp/icon.png"
  mkdir "$tmp/Hackintosh.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$tmp/icon.png" --out "$tmp/Hackintosh.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$tmp/icon.png" --out "$tmp/Hackintosh.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$tmp/Hackintosh.iconset" -o "$app/Contents/Resources/Hackintosh.icns"
fi
bin="$app/Contents/MacOS/Hackintosh"   # built again only if something changed, so `./build.sh` then `./build.sh install` is quick
[ -f "$bin" ] && [ -z "$(find Sources build.sh -newer "$bin")" ] ||
  swiftc -O -wmo -swift-version 5 -target arm64-apple-macos14.0 $(find Sources -name '*.swift') -o "$bin"
# The identifier keeps the old name, so the permissions and settings carry over.
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Hackintosh</string>
<key>CFBundleIdentifier</key><string>local.windfall</string>
<key>CFBundleExecutable</key><string>Hackintosh</string>
<key>CFBundleIconFile</key><string>Hackintosh</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build</string>
<key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSDesktopFolderUsageDescription</key><string>To preview an icon when you press the Space bar.</string>
</dict></plist>
P
# A real certificate keeps the two permissions across rebuilds; without one, macOS asks again each time.
id=$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')
[ -n "$id" ] || id=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
stamp=--timestamp=none; [ "$release" = release ] && stamp=--timestamp   # a release needs Apple's signed time
codesign --force --options runtime $stamp -s "${id:--}" "$app"
"$app/Contents/MacOS/Hackintosh" --check

if [ "$release" = install ]; then
  pgrep -xq Hackintosh && { echo "Quit Hackintosh first." >&2; exit 1; }
  rm -rf "/Applications/$app.new"
  ditto "$app" "/Applications/$app.new"
  codesign --verify --strict --deep "/Applications/$app.new"
  rm -rf "/Applications/$app"
  mv "/Applications/$app.new" "/Applications/$app"
  rm -rf "$app"
  echo "/Applications/$app"
fi
[ "$release" = release ] || exit 0
[ -n "$id" ] || { echo "A release needs a Developer ID certificate." >&2; exit 1; }
dmg=Hackintosh-$version.dmg
mkdir "$tmp/dmg"; cp -R "$app" "$tmp/dmg/"; ln -s /Applications "$tmp/dmg/Applications"
hdiutil create -quiet -ov -volname Hackintosh -srcfolder "$tmp/dmg" -format UDZO "$dmg"
codesign --timestamp -s "$id" "$dmg"
if [ -n "${NOTARY_PROFILE:-}" ]; then
  xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$dmg"
fi
echo "$dmg"
