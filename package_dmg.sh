#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DMG="${1:-$DIR/NizomiyIsland_Beta.dmg}"
STAGE="$(mktemp -d)"
APP="$STAGE/NizomiyIsland.app"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "[1/5] Compiling MediaRemote ObjC bridge (arm64)..."
clang -O2 -shared -fobjc-arc \
    -target arm64-apple-macos14.0 \
    -framework Foundation \
    "$DIR/Bridge/MediaBridge.m" \
    -o "$APP/Contents/Resources/libNizomiyMediaBridge.dylib"

cp "$DIR/Bridge/media_bridge.pl" "$APP/Contents/Resources/media_bridge.pl"
chmod +x "$APP/Contents/Resources/media_bridge.pl"
cp "$DIR/Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "[2/5] Compiling NizomiyIsland v5.0 Swift 6 app (arm64)..."
swiftc -O \
    -target arm64-apple-macosx14.0 \
    -framework AppKit \
    -framework SwiftUI \
    -framework UniformTypeIdentifiers \
    -framework IOKit \
    -framework IOBluetooth \
    -framework CoreAudio \
    -framework AudioToolbox \
    -framework CoreGraphics \
    -framework Combine \
    -framework ApplicationServices \
    -framework ServiceManagement \
    -o "$APP/Contents/MacOS/NizomiyIsland" \
    "$DIR/Sources/Localization.swift" \
    "$DIR/Sources/Models.swift" \
    "$DIR/Sources/MediaRemoteClient.swift" \
    "$DIR/Sources/LyricsEngine.swift" \
    "$DIR/Sources/NotificationEngine.swift" \
    "$DIR/Sources/HardwareEventsEngine.swift" \
    "$DIR/Sources/ShelfClipboardEngine.swift" \
    "$DIR/Sources/IslandState.swift" \
    "$DIR/Sources/NotchShape.swift" \
    "$DIR/Sources/IslandViews.swift" \
    "$DIR/Sources/AppMain.swift"

cp "$DIR/Info.plist" "$APP/Contents/Info.plist"
chmod +x "$APP/Contents/MacOS/NizomiyIsland"

echo "[3/5] Signing release bundle (universal ad-hoc)..."
codesign --force --deep --identifier uz.nizomiy.island --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "[4/5] Building drag-to-Applications DMG..."
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT_DMG"
hdiutil create -volname "NizomiyIsland Beta" -srcfolder "$STAGE" -ov -format UDZO -imagekey zlib-level=9 "$OUT_DMG"

echo "[5/5] Verifying DMG..."
hdiutil verify "$OUT_DMG"
ls -lh "$OUT_DMG"
shasum -a 256 "$OUT_DMG"
