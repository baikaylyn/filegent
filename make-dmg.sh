#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="FileGent"
APP="$APP_NAME.app"

if [ "${1:-}" != "--no-build" ]; then
    ./build.sh
else
    if [ ! -d "$APP" ]; then
        echo "缺少 $APP，先跑 ./build.sh"
        exit 1
    fi
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
STAGE="build/dmg-stage"
DMG="build/$APP_NAME-$VERSION.dmg"

rm -rf "$STAGE"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$APP"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/安装说明.txt" <<EOF
$APP_NAME $VERSION

安装：
1. 把 $APP_NAME.app 拖进 Applications 文件夹。
2. 首次打开若提示「未验证的开发者」，右键 App → 打开，或到「系统设置 → 隐私与安全性」允许。
3. 首次浏览桌面 / 文稿 / 下载目录时，系统会弹出文件访问授权，点允许即可。

说明：
- 本包为 arm64、ad-hoc 签名、未做 Apple 公证。
- 内置播放器与选集功能随 App 提供，不需要额外安装播放器。
EOF

rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
hdiutil verify "$DMG"

echo "==> 完成：$DMG"
ls -lh "$DMG"
