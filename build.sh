#!/bin/bash
# Builds build/Coevo.app with swiftc and the Metal compiler. No other dependencies.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Coevo.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun -sdk macosx metal -std=metal3.1 -O2 -IShaders -o "$APP/Contents/Resources/default.metallib" Shaders/*.metal
swiftc -O -wmo -swift-version 5 -target arm64-apple-macosx14.0 \
  -import-objc-header Shaders/Types.h \
  -framework Metal -framework MetalKit -framework AppKit -framework ImageIO -framework QuartzCore \
  Sources/*.swift -o "$APP/Contents/MacOS/Coevo"
cp Tests/reference.json "$APP/Contents/Resources/reference.json"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>algovivo3d coevo</string>
<key>CFBundleIdentifier</key><string>local.algovivo3dcoevo</string>
<key>CFBundleExecutable</key><string>Coevo</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign -s - --force "$APP" >/dev/null 2>&1
echo "built $APP"
