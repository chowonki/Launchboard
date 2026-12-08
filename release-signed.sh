#!/bin/bash
# GitHub 릴리스의 파일을 Developer ID 서명·Apple 공증을 거친 것으로 교체합니다.
#
# 사용법:
#   ./release-signed.sh 1.0.12              # 태그 v1.0.12 의 소스로 만들어 릴리스 파일 교체
#   ./release-signed.sh 1.0.12 --no-upload  # 만들고 검증만 (업로드 안 함)
#
# 순서: 태그를 푸시하면 GitHub Actions가 임시 서명본으로 릴리스를 먼저 만듭니다.
#       이 스크립트는 그 작업이 끝나기를 기다린 뒤 같은 이름의 파일을 서명·공증본으로 덮어씁니다.
#       (먼저 덮어쓰면 나중에 끝난 Actions가 임시 서명본으로 다시 덮어쓰기 때문)
#
# 필요한 것 (이 Mac):
#   - 키체인의 "Developer ID Application" / "Developer ID Installer" 인증서
#   - 공증 자격 증명 프로필:
#       xcrun notarytool store-credentials AppsPad --apple-id "Apple ID" --team-id T998ZQDGUB
#   - gh (GitHub CLI) 로그인
set -euo pipefail

VERSION="${1:-}"
VERSION="${VERSION#v}"
UPLOAD=1
[ "${2:-}" = "--no-upload" ] && UPLOAD=0
if [ -z "$VERSION" ]; then
  echo "사용법: $0 <버전> [--no-upload]   예) $0 1.0.12"
  exit 1
fi
TAG="v$VERSION"

TEAM="T998ZQDGUB"
APP_ID="Developer ID Application: wonki cho ($TEAM)"
INSTALLER_ID="Developer ID Installer: wonki cho ($TEAM)"
PROFILE="${NOTARY_PROFILE:-AppsPad}"
REPO="chowonki/Launchboard"

cd "$(dirname "$0")"
REPO_DIR="$PWD"

step() { echo; echo "▶ $*"; }
fail() { echo "❌ $*" >&2; exit 1; }

step "준비 확인"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || fail "태그 $TAG 가 없습니다. 먼저 태그를 만들고 푸시하세요."
security find-identity -v -p codesigning | grep -q "$APP_ID" || fail "인증서가 없습니다: $APP_ID"
security find-identity -v -p basic | grep -q "$INSTALLER_ID" || fail "인증서가 없습니다: $INSTALLER_ID"
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
  || fail "공증 자격 증명 프로필 '$PROFILE' 이 없습니다. 위 주석의 store-credentials 명령을 먼저 실행하세요."

WORK="$(mktemp -d -t appspad-release)"
trap 'rm -rf "$WORK"' EXIT
echo "작업 폴더: $WORK"

step "태그 $TAG 의 소스로 빌드 (Apple Silicon + Intel)"
mkdir -p "$WORK/src"
git archive "$TAG" | tar -x -C "$WORK/src"
(
  cd "$WORK/src"
  xcodebuild -project Launchboard.xcodeproj -scheme Launchboard -configuration Release \
    -derivedDataPath "$WORK/build" -destination "generic/platform=macOS" \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" \
    MARKETING_VERSION="$VERSION" build > "$WORK/build-log.txt" 2>&1 \
    || { grep -E "error:" "$WORK/build-log.txt" | head -20; fail "빌드 실패"; }
)
APP="$WORK/build/Build/Products/Release/AppsPad.app"
echo "아키텍처: $(lipo -archs "$APP/Contents/MacOS/AppsPad")"

step "앱 서명 (Developer ID, Hardened Runtime, 타임스탬프)"
codesign --force --options runtime --timestamp \
  --entitlements "$WORK/src/Launchboard.entitlements" --sign "$APP_ID" "$APP"
codesign --verify --deep --strict "$APP"

notarize() {   # $1: 제출할 파일, $2: 티켓을 붙일 대상
  local out
  out="$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait 2>&1)" || true
  echo "$out" | grep -E "^\s*(id|status):" | awk '!seen[$0]++' || true
  if ! echo "$out" | grep -q "status: Accepted"; then
    local id
    id="$(echo "$out" | awk '/^ *id:/ {print $2; exit}')"
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" || true
    fail "공증 실패: $(basename "$1")"
  fi
  xcrun stapler staple "$2" >/dev/null
}

step "앱 공증"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/app-notarize.zip"
notarize "$WORK/app-notarize.zip" "$APP"
spctl -a -t exec "$APP"

OUT="$WORK/out"
mkdir -p "$OUT"

step "ZIP 만들기"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/AppsPad.zip"
(cd "$OUT" && shasum -a 256 AppsPad.zip > AppsPad.zip.sha256)

step "DMG 만들기·서명·공증"
mkdir -p "$WORK/dmg-root"
ditto "$APP" "$WORK/dmg-root/AppsPad.app"
ln -s /Applications "$WORK/dmg-root/Applications"
hdiutil create -quiet -volname AppsPad -srcfolder "$WORK/dmg-root" -ov -format UDZO "$OUT/AppsPad.dmg"
codesign --timestamp --sign "$APP_ID" "$OUT/AppsPad.dmg"
notarize "$OUT/AppsPad.dmg" "$OUT/AppsPad.dmg"

step "PKG 만들기·서명·공증"
mkdir -p "$WORK/pkg-root/Applications"
ditto "$APP" "$WORK/pkg-root/Applications/AppsPad.app"
pkgbuild --quiet --analyze --root "$WORK/pkg-root" "$WORK/component.plist"
# 다른 위치에 있는 같은 앱을 찾아 덮어쓰지 않도록 재배치 끔
plutil -replace 0.BundleIsRelocatable -bool NO "$WORK/component.plist"
pkgbuild --quiet --root "$WORK/pkg-root" --component-plist "$WORK/component.plist" \
  --identifier local.appspad.pkg --version "$VERSION" --install-location / \
  --scripts packaging/pkg-scripts \
  --sign "$INSTALLER_ID" --timestamp "$OUT/AppsPad.pkg"
notarize "$OUT/AppsPad.pkg" "$OUT/AppsPad.pkg"
# 설치 전 종료·설치 뒤 다시 켜기 스크립트가 들어갔는지 확인
pkgutil --expand "$OUT/AppsPad.pkg" "$WORK/pkg-check"
[ -x "$WORK/pkg-check/Scripts/preinstall" ] && [ -x "$WORK/pkg-check/Scripts/postinstall" ] \
  || { echo "PKG에 설치 스크립트가 없습니다" >&2; exit 1; }

step "검증"
mkdir -p "$WORK/verify"
ditto -x -k "$OUT/AppsPad.zip" "$WORK/verify"
spctl -a -t exec "$WORK/verify/AppsPad.app"
spctl -a -t open --context context:primary-signature "$OUT/AppsPad.dmg"
spctl -a -t install "$OUT/AppsPad.pkg"
echo "Gatekeeper: 앱·DMG·PKG 모두 공증된 Developer ID로 허용"
(cd "$OUT" && shasum -a 256 AppsPad.zip AppsPad.dmg AppsPad.pkg)

if [ "$UPLOAD" = 0 ]; then
  KEEP="$REPO_DIR/build/signed-$VERSION"
  rm -rf "$KEEP"; mkdir -p "$KEEP"
  cp "$OUT"/* "$KEEP"/
  echo; echo "✅ 업로드 안 함(--no-upload). 결과물: $KEEP"
  exit 0
fi

step "GitHub Actions의 $TAG 릴리스 작업이 끝나기를 기다림"
RUN_ID=""
for _ in $(seq 1 30); do
  RUN_ID="$(gh run list -R "$REPO" --workflow release.yml --branch "$TAG" -L 1 \
            --json databaseId -q '.[0].databaseId' 2>/dev/null || true)"
  [ -n "$RUN_ID" ] && break
  sleep 10
done
if [ -n "$RUN_ID" ]; then
  gh run watch "$RUN_ID" -R "$REPO" --exit-status >/dev/null || echo "⚠️  Actions 작업이 실패했지만 서명본 업로드는 계속합니다."
else
  echo "⚠️  $TAG 에 대한 Actions 작업을 찾지 못했습니다. 그대로 진행합니다."
fi

step "릴리스 $TAG 파일 교체"
FILES=("$OUT/AppsPad.zip" "$OUT/AppsPad.zip.sha256" "$OUT/AppsPad.dmg" "$OUT/AppsPad.pkg")
if gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
  gh release upload "$TAG" -R "$REPO" "${FILES[@]}" --clobber
else
  gh release create "$TAG" -R "$REPO" "${FILES[@]}" --title "AppsPad $VERSION" \
    --notes-file "$WORK/src/RELEASE_NOTES.md" --verify-tag
fi

step "올라간 파일 다시 받아 확인"
mkdir -p "$WORK/dl"
gh release download "$TAG" -R "$REPO" -D "$WORK/dl" -p "AppsPad.*"
for f in AppsPad.zip AppsPad.dmg AppsPad.pkg; do
  cmp -s "$WORK/dl/$f" "$OUT/$f" || fail "올라간 $f 가 만든 파일과 다릅니다."
done
(cd "$WORK/dl" && shasum -a 256 -c AppsPad.zip.sha256)

echo; echo "✅ $TAG 릴리스를 서명·공증본으로 교체했습니다: https://github.com/$REPO/releases/tag/$TAG"
