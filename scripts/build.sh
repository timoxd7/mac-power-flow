#!/bin/bash
# Builds build/Power Flow.app (release, ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Power Flow.app"
ICONSET="build/AppIcon.iconset"

swift build -c release

rm -rf "$APP" "$ICONSET"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ICONSET"

# Icon: render once at 1024 px, downsample into an iconset.
swift scripts/make_icon.swift build/icon_1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cp "$(swift build -c release --show-bin-path)/PowerFlow" "$APP/Contents/MacOS/PowerFlow"
cp "$(swift build -c release --show-bin-path)/PowerFlowHelper" "$APP/Contents/MacOS/PowerFlowHelper"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/local.powerflow.helper.plist "$APP/Contents/Resources/"
# Nested code first, then the app.
codesign --force --sign - --timestamp=none --identifier local.powerflow.helper "$APP/Contents/MacOS/PowerFlowHelper"
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"
