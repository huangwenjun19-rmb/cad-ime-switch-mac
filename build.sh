#!/bin/bash
# 在本地构建。只运行独立的纯逻辑测试，不启动助手或 AutoCAD。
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

# 此可执行文件只含 Foundation、模拟的状态和策略。没有键盘、窗口或权限相关实现。
"${swift[@]}" Policy.swift PolicyTests.swift -o build/PolicyTests
./build/PolicyTests
if [[ $# -eq 1 ]]; then exit 0; fi

app="build/CAD IME Switch.app"
if [[ -e "$app" || -L "$app" ]]; then
    echo "请先退出助手，把已有的 $app 移到其他目录，再重新构建。" >&2
    exit 1
fi

# 旧 SDK 没有按目标应用检查权限的 API。此时使用通常的辅助功能权限检查。
header="$sdk/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/Headers/AXUIElement.h"
if [[ -f "$header" ]] && grep -q 'extern CFStringRef const kAXTrustedCheckOptionTargetBundleIdentifier' "$header"; then
    swift+=(-D CAD_IME_TARGET_GRANTS)
fi

/usr/bin/plutil -lint Info.plist
"${swift[@]}" -O -target arm64-apple-macosx13.0 Inputs.swift Inspector.swift Policy.swift Monitor.swift main.swift \
    -framework AppKit -framework ApplicationServices -framework Carbon -framework SwiftUI \
    -o build/CADIMESwitch
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
mv build/CADIMESwitch "$app/Contents/MacOS/CADIMESwitch"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
echo "已构建并校验本地签名  $app"
