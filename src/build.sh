#!/bin/bash
set -euo pipefail
SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
DESTINATION="${1:-$SOURCE_DIR/build}"
TASK_BUILD="$DESTINATION/.build"
APP="$DESTINATION/Codex额度条.app"
mkdir -p "$TASK_BUILD/module-cache" "$APP/Contents/MacOS" "$APP/Contents/Resources"
for ARCH in arm64 x86_64; do
  xcrun swiftc -j 6 -O -swift-version 5 -target "$ARCH-apple-macos13.0" \
    -module-cache-path "$TASK_BUILD/module-cache" -framework AppKit -framework CoreGraphics -framework SystemConfiguration -framework QuartzCore -framework Network \
    "$SOURCE_DIR/Design.swift" "$SOURCE_DIR/Usage.swift" "$SOURCE_DIR/Tile.swift" "$SOURCE_DIR/Connectivity.swift" "$SOURCE_DIR/ModelPicker.swift" "$SOURCE_DIR/ModelCosts.swift" "$SOURCE_DIR/WorldModelRanking.swift" "$SOURCE_DIR/ProxyIO.swift" "$SOURCE_DIR/ProxyTraffic.swift" "$SOURCE_DIR/Traffic.swift" "$SOURCE_DIR/Quota.swift" "$SOURCE_DIR/AppServer.swift" "$SOURCE_DIR/main.swift" \
    -o "$TASK_BUILD/CodexQuotaBar-$ARCH"
done
xcrun lipo -create "$TASK_BUILD/CodexQuotaBar-arm64" "$TASK_BUILD/CodexQuotaBar-x86_64" -output "$APP/Contents/MacOS/CodexQuotaBar"
cp "$SOURCE_DIR/Rankings.json" "$APP/Contents/Resources/Rankings.json"
cp "$SOURCE_DIR/Info.plist" "$APP/Contents/Info.plist"
"$APP/Contents/MacOS/CodexQuotaBar" --self-test
cp "$SOURCE_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
printf 'Built: %s\n' "$APP"
