#!/bin/bash
# 배포용 압축 파일 만들기:  bash release.sh 0.3.0
# 1) 버전 번호를 바꾸고  2) 앱을 만들고  3) dist/BlockPet-0.3.0.zip 을 만들어요.
# 그다음 깃허브 저장소의 Releases에 v0.3.0 태그로 이 zip을 올리면,
# 사람들이 쓰는 앱이 켜질 때 "새 버전이 있어요" 창을 띄워요.
set -e
cd "$(dirname "$0")"

VER="$1"
if ! [[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "버전을 숫자 세 개로 적어 주세요. 예)  bash release.sh 0.3.0"
  echo "지금 버전: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
  exit 1
fi
if grep -q '"OWNER/REPO"' Sources/Updater.swift; then
  echo "먼저 Sources/Updater.swift 맨 위의 repo를 깃허브 저장소로 바꿔 주세요. (예: \"아이디/BlockPet\")"
  exit 1
fi

BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Info.plist)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VER" Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((BUILD + 1))" Info.plist

bash build.sh

mkdir -p dist
ZIP="dist/BlockPet-$VER.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "build/BlockPet.app" "$ZIP"

echo ""
echo "배포 파일: $(pwd)/$ZIP"
echo "깃허브에 올리는 법:"
echo "  저장소 > Releases > Draft a new release"
echo "  태그: v$VER   제목: 블록 펫 v$VER   설명: 바뀐 점"
echo "  아래 칸에 $ZIP 를 끌어다 놓고 Publish release"
