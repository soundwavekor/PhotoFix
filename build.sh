#!/bin/bash
# Builds PhotoFix.app (universal: Apple Silicon + Intel), a .dmg and a .pkg installer.
set -euo pipefail
cd "$(dirname "$0")"

APP=PhotoFix
VERSION=1.0.0
BUILD=build
APPDIR="$BUILD/$APP.app"
MIN_OS=14.0

rm -rf "$BUILD"
mkdir -p "$APPDIR/Contents/MacOS" "$APPDIR/Contents/Resources"

# 역공학 난이도를 높이기 위한 공통 컴파일 옵션:
#   -gnone                       디버그 정보를 넣지 않음 (소스 줄 번호·변수명 유출 차단)
#   -Xcc -g0                     C/Core Image 보조 코드도 디버그 정보 제외
#   -Xfrontend -enable-ossa-modules 는 쓰지 않음(불필요). 심볼 제거는 lipo 뒤 strip에서 처리.
SWIFTFLAGS=(-O -whole-module-optimization -swift-version 5 -parse-as-library -gnone
            -Xcc -g0 -Xfrontend -no-serialize-debugging-options)

echo "▶ 컴파일 (arm64)…"
swiftc "${SWIFTFLAGS[@]}" -target arm64-apple-macos$MIN_OS \
    -o "$BUILD/$APP-arm64" Sources/*.swift
echo "▶ 컴파일 (x86_64)…"
swiftc "${SWIFTFLAGS[@]}" -target x86_64-apple-macos$MIN_OS \
    -o "$BUILD/$APP-x86_64" Sources/*.swift
lipo -create -output "$APPDIR/Contents/MacOS/$APP" "$BUILD/$APP-arm64" "$BUILD/$APP-x86_64"

echo "▶ 심볼 제거…"
# 함수·타입 이름과 로컬 심볼을 지워 디스어셈블 분석을 어렵게 만든다.
# (-x: 전역이 아닌 심볼 제거, -S: 디버그 심볼 제거)
strip -x -S "$APPDIR/Contents/MacOS/$APP"

cp Resources/Info.plist "$APPDIR/Contents/Info.plist"

echo "▶ 아이콘 생성…"
swiftc -O -o "$BUILD/makeicon" Tools/MakeIcon.swift
"$BUILD/makeicon" "$BUILD/AppIcon.iconset"
iconutil -c icns "$BUILD/AppIcon.iconset" -o "$APPDIR/Contents/Resources/AppIcon.icns"

echo "▶ 서명 (ad-hoc + 하드닝)…"
# --options runtime : 하드닝된 런타임. 디버거 attach·코드 주입·DYLD 변조를 차단해
#   실행 중 메모리에서 로직을 들여다보기 어렵게 만든다.
# 실제 배포(공증, Gatekeeper 무경고)에는 아래 ad-hoc(-) 대신 Developer ID 인증서가 필요하다.
codesign --force --deep --options runtime --timestamp=none --sign - "$APPDIR"

echo "▶ DMG 생성…"
STAGE="$BUILD/dmg"
mkdir -p "$STAGE"
cp -R "$APPDIR" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$APP $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$BUILD/$APP-$VERSION.dmg" >/dev/null

echo "▶ PKG 생성…"
pkgbuild --component "$APPDIR" --install-location /Applications \
    --identifier app.photofix.studio --version "$VERSION" "$BUILD/$APP-$VERSION.pkg" >/dev/null

rm -rf "$STAGE" "$BUILD/$APP-arm64" "$BUILD/$APP-x86_64" "$BUILD/makeicon" "$BUILD/AppIcon.iconset"
echo "✅ 완료:"
ls -lh "$BUILD"
