#!/bin/bash
# A chat-only Mac build. Leave the installed app, its global shortcut and
# microphone permissions alone. The development builds use the same login.
set -euo pipefail
cd "$(dirname "$0")/.."

name="Tachyon AI Bot"
app="build/$name.app"
binary="$(swift build -c release --show-bin-path)/TachyonAI"
swift build -c release -j "${JOBS:-4}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/$name"
cp Assets/Assets.xcassets/ChatMark.imageset/ChatMark.png "$app/Contents/Resources/"
plist="$app/Contents/Info.plist"
cp Config/Dev-Info.plist "$plist"
plutil -replace CFBundleIdentifier -string one.tachy.ai.bots.release "$plist"
for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    plutil -replace "$key" -string "$name" "$plist"
done
plutil -insert TachyonChatOnly -bool YES "$plist"
plutil -remove NSMicrophoneUsageDescription "$plist"
if [[ -n "${APP_ICON_ICNS:-}" ]]; then
    cp "$APP_ICON_ICNS" "$app/Contents/Resources/AppIcon.icns"
fi
if [[ ! -f "$app/Contents/Resources/AppIcon.icns" ]]; then
    iconset="build/BotIcon.iconset"
    mkdir -p "$iconset"
    for size in 16 32 128 256 512; do
        for scale in "" "@2x"; do
            cp "Assets/Assets.xcassets/AppIcon.appiconset/mac-$size$scale.png" \
                "$iconset/icon_${size}x${size}$scale.png"
        done
    done
    iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
fi
plutil -lint "$plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built: $(pwd)/$app"
