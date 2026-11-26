#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="FileGent"
APP="$APP_NAME.app"
TARGET="/Applications/$APP_NAME.app"

if [ ! -d "$APP" ]; then
    echo "缺少 $APP，先跑 ./build.sh"
    exit 1
fi

osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1 || true
pkill -x "$APP_NAME" >/dev/null 2>&1 || true

rm -rf "$TARGET"
ditto "$APP" "$TARGET"
open "$TARGET"
echo "==> 已安装到 $TARGET"
