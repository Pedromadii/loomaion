#!/usr/bin/env bash
# Builds Loomaion.app and Loomaion.dmg (needs macOS with Xcode 16+).
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD_NUMBER="${BUILD_NUMBER:-1}"
APP="dist/Loomaion.app"

echo "▶ Compilando…"
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

echo "▶ Montando la app…"
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Loomaion" "$APP/Contents/MacOS/Loomaion"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

echo "▶ Icono…"
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "▶ Firmando (ad-hoc)…"
codesign --force --deep --sign - --identifier com.loomaion.app "$APP"
codesign --verify --verbose "$APP"

echo "▶ Creando DMG…"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Aplicaciones"
hdiutil create -volname "Loomaion" -srcfolder "$STAGE" -ov -format UDZO "dist/Loomaion.dmg" >/dev/null

echo "✅ Listo: dist/Loomaion.dmg"
