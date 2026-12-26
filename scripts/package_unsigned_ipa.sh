#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DERIVED="${DERIVED_DATA:-$ROOT/DerivedData}"
OUT_DIR="${1:-$ROOT/outputs}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
APP_PATH="$DERIVED/Build/Products/Release-iphoneos/LocalReader.app"

xcodebuild \
  -project LocalReader.xcodeproj \
  -scheme LocalReader \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath "$DERIVED" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

if [[ ! -d "$APP_PATH" ]]; then
  echo "未找到构建产物：$APP_PATH" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
ditto "$APP_PATH" "$STAGE/Payload/LocalReader.app"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_PATH/Info.plist")"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ && "$BUILD" =~ ^[0-9]+$ ]] || exit 1
IPA="$OUT_DIR/BookIsle-$VERSION-build$BUILD-unsigned.ipa"
rm -f "$IPA" "$IPA.sha256"
(
  cd "$STAGE"
  ditto -c -k --sequesterRsrc --keepParent Payload "$IPA"
)
(
  cd "$OUT_DIR"
  shasum -a 256 "$(basename "$IPA")" > "$(basename "$IPA").sha256"
)

echo "已生成无签名 IPA：$IPA"
cat "$IPA.sha256"
