#!/bin/bash
# 把 dist/轻修.app 打包成可以发给别人的 DMG。用法：dmg.sh [输出文件夹]
set -euo pipefail; cd "$(dirname "$0")/.."; A="dist/轻修.app"; V=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$A/Contents/Info.plist"); O="${1:-dist}/轻修-$V.dmg"
[ -e "$O" ] && { echo "已经有 $O，请先移走"; exit 1; }
W=$(mktemp -d); M="$W/mnt"; trap 'hdiutil detach "$M" -quiet 2>/dev/null || true; rm -rf "$W"' EXIT; mkdir "$W/s" "$M"
ditto --noextattr --noqtn "$A" "$W/s/轻修.app"; B="$W/s/轻修.app/Contents/MacOS/QingXiu"
# 调试信息里有本机路径和用户名：发出去的版本去掉，原件留在 dist/调试符号，用来看懂别人发来的闪退报告
mkdir -p dist/调试符号; cp "$B" "dist/调试符号/QingXiu-$V"; xcrun strip -S -x "$B" 2>/dev/null; codesign --force --sign - "$W/s/轻修.app" 2>/dev/null
if grep -rlaiE "/Users/|$(id -un)" "$W/s/轻修.app" scripts/安装说明.txt; then echo "上面的文件里还有本机信息，没有打包"; exit 1; fi
codesign --verify --deep --strict "$W/s/轻修.app"; ln -s /Applications "$W/s/Applications"; cp scripts/安装说明.txt "$W/s/请先看：安装说明.txt"; cp "$A/Contents/Resources/AppIcon.icns" "$W/s/.VolumeIcon.icns"
hdiutil create -quiet -volname "轻修 $V 测试版" -srcfolder "$W/s" -fs HFS+ -format UDRW -ov "$W/rw.dmg"; hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$M" "$W/rw.dmg"; xcrun SetFile -a C "$M" 2>/dev/null || true; hdiutil detach -quiet "$M"
hdiutil convert -quiet "$W/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$O"; hdiutil verify -quiet "$O"; du -h "$O" | cut -f1; shasum -a 256 "$O"
