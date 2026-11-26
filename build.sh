#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="FileGent"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"
TC_ROOT="$(xcode-select -p)"
SHIM="$PWD/.toolchain-shim"

echo "==> 准备本地工具链 shim"
# CLT 16.x 偶发残留旧的 usr/include/swift/module.modulemap，会与 bridging.modulemap
# 重复定义 SwiftBridging。这里复制一份 include 到项目内并去掉旧文件，不改系统。
if [ ! -d "$SHIM/usr/include/swift" ]; then
    rm -rf "$SHIM"
    mkdir -p "$SHIM/usr/lib"
    ln -s "$TC_ROOT/usr/lib/swift" "$SHIM/usr/lib/swift"
    ditto "$TC_ROOT/usr/include" "$SHIM/usr/include"
    rm -f "$SHIM/usr/include/swift/module.modulemap"
fi
RESOURCE_DIR="$SHIM/usr/lib/swift"

echo "==> 清理旧构建"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [ ! -f "assets/AppIcon.icns" ]; then
    echo "==> 生成图标"
    python3 assets/make_icon.py
fi

echo "==> 编译 Swift"
swiftc -O -swift-version 5 \
    -target arm64-apple-macos14.0 \
    -sdk "$SDK" \
    -resource-dir "$RESOURCE_DIR" \
    -framework AppKit \
    -framework AVKit \
    -framework AVFoundation \
    -framework PDFKit \
    -framework QuickLookThumbnailing \
    -framework QuartzCore \
    -framework ImageIO \
    -framework UniformTypeIdentifiers \
    -framework CoreGraphics \
    src/*.swift \
    -o "$APP/Contents/MacOS/$APP_NAME"

echo "==> 组装 App Bundle"
cp Info.plist "$APP/Contents/Info.plist"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "==> ad-hoc 签名"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "==> 同步到项目根目录"
rm -rf "$APP_NAME.app"
ditto "$APP" "$APP_NAME.app"

echo "==> 完成：$APP_NAME.app"
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist"
