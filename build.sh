#!/bin/bash
# 本地构建；只运行离线逻辑检查，不启动助手或 AutoCAD。
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != test ) ]]; then
    echo "用法  bash build.sh [test]" >&2
    exit 64
fi

if [[ -L build || -L build/Modules ]]; then
    echo "请使用当前项目内的普通 build 目录。" >&2
    exit 1
fi
mkdir -p build/Modules
sdk="$(xcrun --sdk macosx --show-sdk-path)"
swift=(xcrun --sdk macosx swiftc -swift-version 5 -j 2 -num-threads 2 -sdk "$sdk" -module-cache-path "$PWD/build/Modules")

# 仅 Foundation、模拟状态和策略；没有键盘、窗口或权限实现。
"${swift[@]}" -D CAD_IME_TEST_ONLY Policy.swift PolicyTests.swift -o build/PolicyTests
./build/PolicyTests
if [[ $# -eq 1 ]]; then exit 0; fi

app="build/CAD Auto IME Mac.app"
if [[ -e "$app" || -L "$app" ]]; then
    echo "请先退出助手，把已有的 $app 移到其他目录，再重新构建。" >&2
    exit 1
fi

# 较旧 SDK 没有逐个目标应用的权限 API，保留常规辅助功能检查。
header="$sdk/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/Headers/AXUIElement.h"
if [[ -f "$header" ]] && /usr/bin/grep -q 'extern CFStringRef const kAXTrustedCheckOptionTargetBundleIdentifier' "$header"; then
    swift+=(-D CAD_IME_TARGET_GRANTS)
fi

/usr/bin/plutil -lint Info.plist
"${swift[@]}" -O -target arm64-apple-macosx13.0 ./*.swift \
    -framework AppKit -framework ApplicationServices -framework Carbon -framework SwiftUI \
    -o build/CADAutoIMEMac
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
cp CAD.icns "$app/Contents/Resources/CAD.icns"
mv build/CADAutoIMEMac "$app/Contents/MacOS/CADAutoIMEMac"
codesign --force --sign - --timestamp=none --identifier local.cad-auto-ime.mac "$app"
codesign --verify --strict --deep "$app"
echo "已构建并校验本地签名  $app"
