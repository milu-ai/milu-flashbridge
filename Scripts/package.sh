#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="dist/麋鹿闪桥.app"
if [[ "${1:-}" != --skip-build ]]; then Scripts/build.sh; fi
VERSION=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
CHANNEL=$(/usr/bin/plutil -extract MiluPrerelease raw "$APP/Contents/Info.plist" 2>/dev/null || true)
NAME="MiluFlashBridge-$VERSION${CHANNEL:+-$CHANNEL}"
ZIP="$PWD/dist/$NAME-universal.zip"
SOURCE="$PWD/dist/$NAME-source.zip"
STAGING=$(/usr/bin/mktemp -d "$PWD/.build/package.XXXXXXXX")
trap '/bin/rm -rf -- "$STAGING"' EXIT
for BINARY in FlashBridge BridgeRoute; do
    ARCHS="$(/usr/bin/lipo -archs "$APP/Contents/MacOS/$BINARY")"
    [[ " $ARCHS " == *" arm64 "* && " $ARCHS " == *" x86_64 "* ]]
done
/usr/bin/codesign --verify --deep --strict "$APP"
mkdir "$STAGING/$NAME"
/usr/bin/ditto "$APP" "$STAGING/$NAME/麋鹿闪桥.app"
/bin/cp Docs/快速开始.html LICENSE PRIVACY.md "$STAGING/$NAME/"
# Mark UTF-8 explicitly so ZIP readers outside macOS preserve the Chinese
# app name and guide. Keep executable bits, omit Finder and local metadata.
make_archive() {
    COPYFILE_DISABLE=1 /usr/bin/tar --format zip --options zip:hdrcharset=UTF-8 \
        --no-xattrs --no-acls --exclude .DS_Store -cf "$STAGING/$1.zip" -C "$STAGING" "$2"
}
make_archive app "$NAME"
mkdir "$STAGING/milu-flashbridge"
/bin/cp -R Package.swift README.md README.en.md LICENSE CHANGELOG.md CONTRIBUTING.md SECURITY.md PRIVACY.md .github Sources Resources Tests Scripts Docs .gitignore "$STAGING/milu-flashbridge/"
make_archive source milu-flashbridge
/usr/bin/ditto -x -k "$STAGING/app.zip" "$STAGING/roundtrip"
EXTRACTED="$STAGING/roundtrip/$NAME/麋鹿闪桥.app"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$EXTRACTED"
/usr/bin/cmp "$APP/Contents/MacOS/BridgeRoute" "$EXTRACTED/Contents/MacOS/BridgeRoute"
/usr/bin/cmp "$APP/Contents/MacOS/FlashBridge" "$EXTRACTED/Contents/MacOS/FlashBridge"
test -x "$EXTRACTED/Contents/MacOS/FlashBridge"
test -x "$EXTRACTED/Contents/MacOS/BridgeRoute"
/bin/mv -f "$STAGING/app.zip" "$ZIP"
/bin/mv -f "$STAGING/source.zip" "$SOURCE"
cd dist
/usr/bin/shasum -a 256 "$NAME-universal.zip" "$NAME-source.zip" > SHA256SUMS.txt
/usr/bin/shasum -a 256 -c SHA256SUMS.txt
