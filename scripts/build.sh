#!/bin/bash
# 编译并打包成 dist/轻修.app
set -euo pipefail; cd "$(dirname "$0")/.."
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build -c release --product QingXiu; BIN=$(swift build -c release --show-bin-path)
A="dist/轻修.app"; rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"; cp "$BIN/QingXiu" "$A/Contents/MacOS/"; cp Vendor/webp/COPYING "$A/Contents/Resources/libwebp-LICENSE.txt"
W=$(mktemp -d); swift scripts/icon.swift "$W/i.png"; mkdir "$W/a.iconset"
for s in 16 32 128 256 512; do sips -z $s $s "$W/i.png" --out "$W/a.iconset/icon_${s}x$s.png" >/dev/null; sips -z $((s*2)) $((s*2)) "$W/i.png" --out "$W/a.iconset/icon_${s}x$s@2x.png" >/dev/null; done
iconutil -c icns "$W/a.iconset" -o "$A/Contents/Resources/AppIcon.icns"; rm -rf "$W"
cat > "$A/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.qingxiu.app</string><key>CFBundleName</key><string>轻修</string><key>CFBundleDisplayName</key><string>轻修</string><key>CFBundleExecutable</key><string>QingXiu</string><key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>3.4</string><key>CFBundleVersion</key><string>7</string><key>CFBundleDevelopmentRegion</key><string>zh_CN</string><key>LSMinimumSystemVersion</key><string>26.0</string><key>LSApplicationCategoryType</key><string>public.app-category.photography</string><key>NSHighResolutionCapable</key><true/><key>NSCameraUsageDescription</key><string>用于联机拍摄时接收相机中的新照片</string>
<key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeName</key><string>照片</string><key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Alternate</string><key>LSItemContentTypes</key><array><string>public.camera-raw-image</string><string>public.image</string><string>com.adobe.photoshop-image</string><string>com.adobe.photoshop-large-image</string></array></dict></array></dict></plist>
P
codesign --force --sign - "$A"; du -sh "$A"
