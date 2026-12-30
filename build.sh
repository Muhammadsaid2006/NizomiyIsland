#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="/Applications/NizomiyIsland.app"
TMP_APP="$DIR/build/NizomiyIsland.app"

rm -rf "$DIR/build"
mkdir -p "$TMP_APP/Contents/MacOS" "$TMP_APP/Contents/Resources"

echo "[1/4] Compiling MediaRemote ObjC bridge (arm64)..."
clang -O2 -shared -fobjc-arc \
    -target arm64-apple-macos14.0 \
    -framework Foundation \
    "$DIR/Bridge/MediaBridge.m" \
    -o "$TMP_APP/Contents/Resources/libNizomiyMediaBridge.dylib"

cp "$DIR/Bridge/media_bridge.pl" "$TMP_APP/Contents/Resources/media_bridge.pl"
chmod +x "$TMP_APP/Contents/Resources/media_bridge.pl"

echo "[2/4] Compiling NizomiyIsland v4.0 Swift 6 app (arm64)..."
swiftc -O \
    -target arm64-apple-macosx14.0 \
    -framework AppKit \
    -framework SwiftUI \
    -framework IOKit \
    -framework IOBluetooth \
    -framework CoreAudio \
    -framework AudioToolbox \
    -framework CoreGraphics \
    -framework Combine \
    -framework ApplicationServices \
    -framework ServiceManagement \
    -o "$TMP_APP/Contents/MacOS/NizomiyIsland" \
    "$DIR/Sources/Models.swift" \
    "$DIR/Sources/MediaRemoteClient.swift" \
    "$DIR/Sources/LyricsEngine.swift" \
    "$DIR/Sources/NotificationEngine.swift" \
    "$DIR/Sources/HardwareEventsEngine.swift" \
    "$DIR/Sources/IslandState.swift" \
    "$DIR/Sources/NotchShape.swift" \
    "$DIR/Sources/IslandViews.swift" \
    "$DIR/Sources/AppMain.swift"

cp "$DIR/Info.plist" "$TMP_APP/Contents/Info.plist"
chmod +x "$TMP_APP/Contents/MacOS/NizomiyIsland"

echo "[3/4] Ad-hoc signing..."
codesign --force --deep --identifier uz.nizomiy.island --sign - "$TMP_APP"

echo "[4/4] Installing & launching..."
pkill -x NizomiyIsland 2>/dev/null || true
pkill -f 'media_bridge.pl' 2>/dev/null || true
pkill -f 'usernoted.*NotificationRecord' 2>/dev/null || true
sleep 0.5
rm -rf "$APP"
mv "$TMP_APP" "$APP"
rm -rf "$DIR/build"

open -a "$APP"
sleep 1.5
pgrep -fl 'NizomiyIsland|media_bridge'
