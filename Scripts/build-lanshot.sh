#!/bin/bash
set -euo pipefail
export LC_ALL=en_US.UTF-8
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="$ROOT/dist"
mkdir -p "$OUT"
BUILD=$(mktemp -d "${TMPDIR:-/tmp}/lanshot-build.XXXXXX")
trap 'rm -rf "$BUILD"' EXIT
APP="$BUILD/staging/岚截图.app"
CONTENTS="$APP/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$ROOT/LanShot-Info.plist" "$CONTENTS/Info.plist"
plutil -lint "$CONTENTS/Info.plist"

ARCH=${ARCH:-$(uname -m)}
case "$ARCH" in arm64|x86_64) ;; *) printf 'Unsupported architecture: %s\n' "$ARCH" >&2; exit 1;; esac
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun --sdk macosx swiftc -target "$ARCH-apple-macos14.0" -module-name LanShot -O -warnings-as-errors \
    "$ROOT"/Sources/*.swift -o "$CONTENTS/MacOS/LanShot"
xcrun --sdk macosx swift "$ROOT/Scripts/GenerateLanShotIcon.swift" "$BUILD/LanShot.iconset"
iconutil -c icns "$BUILD/LanShot.iconset" -o "$CONTENTS/Resources/LanShot.icns"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict --verbose=2 "$APP"
if [[ $ARCH == "$(uname -m)" ]]; then
    "$CONTENTS/MacOS/LanShot" --self-test
fi
ln -s /Applications "$BUILD/staging/Applications"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CONTENTS/Info.plist")
NAME="LanShot-$VERSION-macOS-$ARCH.dmg"
hdiutil create -ov -quiet -fs APFS -format UDZO -imagekey zlib-level=9 -volname '岚截图' \
    -srcfolder "$BUILD/staging" "$BUILD/$NAME"
hdiutil verify "$BUILD/$NAME"
mv -f "$BUILD/$NAME" "$OUT/$NAME"
(cd "$OUT"; shasum -a 256 "$NAME" > "$NAME.sha256")
printf '\n%s\n' "$OUT/$NAME"
