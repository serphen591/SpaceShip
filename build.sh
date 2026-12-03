#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
RELEASE="$ROOT/release"
APP="$RELEASE/SpaceShip.app"
STAGE="$RELEASE/dmg-stage"
BUILD="$RELEASE/compile"

rm -rf "$APP" "$STAGE" "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/app/assets" "$STAGE" "$BUILD"

swiftc -O -parse-as-library -target arm64-apple-macosx13.0 -framework AppKit -framework WebKit -o "$BUILD/SpaceShip-arm64" "$ROOT/main.swift"
swiftc -O -parse-as-library -target x86_64-apple-macosx13.0 -framework AppKit -framework WebKit -o "$BUILD/SpaceShip-x64" "$ROOT/main.swift"
lipo -create "$BUILD/SpaceShip-arm64" "$BUILD/SpaceShip-x64" -output "$APP/Contents/MacOS/SpaceShip"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleExecutable</key><string>SpaceShip</string>
  <key>CFBundleIconFile</key><string>SpaceShip.icns</string>
  <key>CFBundleIdentifier</key><string>ai.spaceship.desktopsearch</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>SpaceShip</string>
  <key>CFBundleDisplayName</key><string>SpaceShip</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

cp "$ROOT/build/icon.icns" "$APP/Contents/Resources/SpaceShip.icns"
cp "$ROOT/index.html" "$ROOT/renderer.js" "$APP/Contents/Resources/app/"
cp "$ROOT/assets/style.css" "$APP/Contents/Resources/app/assets/"
cp "$ROOT/README.md" "$RELEASE/安装说明.txt"

codesign --force --deep --sign - "$APP"
ln -s /Applications "$STAGE/Applications"
cp -R "$APP" "$STAGE/SpaceShip.app"
cp "$RELEASE/安装说明.txt" "$STAGE/安装说明.txt"

DMG="$RELEASE/SpaceShip-1.0.0-universal.dmg"
rm -f "$DMG"
hdiutil create -volname "SpaceShip 1.0.0" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
hdiutil verify "$DMG"
rm -rf "$STAGE" "$BUILD"
echo "Created $DMG"
