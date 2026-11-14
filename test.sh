#!/bin/bash
# PhotoFix 로직 회귀 테스트. 앱 소스(App.swift 제외 — @main 충돌 방지)와 Tests/Tests.swift를
# 함께 컴파일해 실행합니다.
set -euo pipefail
cd "$(dirname "$0")"

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

echo "▶ 테스트 컴파일…"
SRC=$(ls Sources/*.swift | grep -v 'Sources/App.swift')
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
    -o "$OUT/tests" $SRC Tests/Tests.swift

echo "▶ 실행…"
"$OUT/tests"
