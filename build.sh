#!/bin/bash
# 블록 펫 앱 만들기: 이 폴더에서  bash build.sh
# 애플 실리콘·인텔 맥 모두에서 열리는 앱(유니버설)으로 만들어요.
set -e
cd "$(dirname "$0")"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "swiftc가 없어요. 터미널에서  xcode-select --install  을 먼저 실행해 주세요."
  exit 1
fi

APP="build/BlockPet.app"
rm -rf "build/BlockPet.app" "build/obj"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "build/obj"

compile() {   # $1 = arm64 또는 x86_64
  xcrun swiftc -O -swift-version 5 \
    -target "$1-apple-macos12.0" \
    -framework Cocoa -framework WebKit -framework Carbon \
    Sources/*.swift -o "build/obj/BlockPet-$1"
}

echo "1/3 코드 컴파일 중... (두 종류 맥용으로 한 번씩)"
if compile arm64 && compile x86_64; then
  lipo -create "build/obj/BlockPet-arm64" "build/obj/BlockPet-x86_64" -output "$APP/Contents/MacOS/BlockPet"
else
  echo "   두 종류로 만들기가 안 돼서, 이 맥에 맞는 것만 만들어요."
  compile "$(uname -m)"
  cp "build/obj/BlockPet-$(uname -m)" "$APP/Contents/MacOS/BlockPet"
fi

echo "2/3 파일 넣는 중..."
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/pet.html "$APP/Contents/Resources/pet.html"

echo "3/3 서명 중..."
codesign --force --sign - "$APP"

VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
echo "완료: $(pwd)/$APP  (v$VER)"
echo "실행:  open $APP"
