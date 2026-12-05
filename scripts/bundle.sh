#!/bin/bash
# SwiftPM 빌드 결과로 DiskSizeTracer.app 번들을 만든다 (Xcode 불필요).
#   scripts/bundle.sh            → build/DiskSizeTracer.app
#   scripts/bundle.sh --install  → /Applications 에 설치 후 실행
#   SIGN_ID="My Cert" scripts/bundle.sh
#       고정 인증서로 서명하면 재빌드해도 전체 디스크 접근 권한이 유지된다(기본은 ad-hoc 서명).
set -euo pipefail

cd "$(dirname "$0")/.."
APP_NAME=DiskSizeTracer
APP="build/${APP_NAME}.app"

swift build -c release --product "$APP_NAME"
BIN="$(swift build -c release --show-bin-path)/${APP_NAME}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "$APP/Contents/Info.plist"

codesign --force --deep --options runtime --sign "${SIGN_ID:--}" "$APP"
echo "built: $APP"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$APP" /Applications/
    open "/Applications/${APP_NAME}.app"
    echo "installed: /Applications/${APP_NAME}.app"
fi
