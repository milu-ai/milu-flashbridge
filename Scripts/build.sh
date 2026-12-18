#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache dist
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
if [[ ! -e Resources/AppIcon.icns || Scripts/MakeIcon.swift -nt Resources/AppIcon.icns ]]; then
    /usr/bin/swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Scripts/MakeIcon.swift -o .build/MakeIcon
    .build/MakeIcon .build/AppIcon.iconset Resources/AppIcon.icns
fi
APP="$PWD/dist/麋鹿闪桥.app"
if [[ "${1:-}" = "--review" ]]; then
    APP="$PWD/.build/麋鹿闪桥预览.app"
fi
BIN="$APP/Contents/MacOS"
mkdir -p "$BIN" "$APP/Contents/Resources"
/bin/cp LICENSE "$APP/Contents/Resources/LICENSE"
/bin/cp Resources/AppIcon.icns "$APP/Contents/Resources/"
/bin/cp Docs/快速开始.html "$APP/Contents/Resources/FlashBridgeGuide.html"
/bin/cp Resources/Info.plist "$APP/Contents/"
if [[ "${1:-}" = "--review" ]]; then
    Scripts/swiftpm.sh --product FlashBridge
    Scripts/swiftpm.sh --product BridgeRoute
    /bin/cp .build/debug/FlashBridge .build/debug/BridgeRoute "$BIN/"
    /usr/bin/plutil -replace CFBundleIdentifier -string cn.flashbridge.review "$APP/Contents/Info.plist"
else
    SDK="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
    for ARCH in arm64 x86_64; do
        OUT="$PWD/.build/Universal/$ARCH"
        mkdir -p "$OUT"
        echo "Compiling $ARCH"
        FLAGS=(-swift-version 5 -O -whole-module-optimization -sdk "$SDK" -target "$ARCH-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH")
        /usr/bin/swiftc "${FLAGS[@]}" -parse-as-library -module-name BridgeCore -emit-library -static -emit-module -emit-module-path "$OUT/BridgeCore.swiftmodule" Sources/BridgeCore/*.swift -o "$OUT/libBridgeCore.a"
        /usr/bin/swiftc "${FLAGS[@]}" -module-name BridgeRoute -I "$OUT" -L "$OUT" -lBridgeCore Sources/BridgeRoute/*.swift -o "$OUT/BridgeRoute"
    done
    /usr/bin/lipo -create .build/Universal/{arm64,x86_64}/BridgeRoute -output "$BIN/BridgeRoute"
fi
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none --options runtime --identifier cn.flashbridge.route "$BIN/BridgeRoute"
if [[ "${1:-}" != "--review" ]]; then
    SEAL=$(/usr/bin/shasum -a 256 "$BIN/BridgeRoute" | /usr/bin/cut -d ' ' -f1)
    printf 'enum NetworkHelperSeal { static let sha256 = "%s" }\n' "$SEAL" > .build/Universal/NetworkHelperSeal.swift
    for ARCH in arm64 x86_64; do
        OUT="$PWD/.build/Universal/$ARCH"
        echo "Compiling app for $ARCH"
        /usr/bin/swiftc -swift-version 5 -O -whole-module-optimization -sdk "$SDK" -target "$ARCH-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH" -D SEALED_ROUTE -module-name FlashBridge -I "$OUT" -L "$OUT" -lBridgeCore Sources/FlashBridge/*.swift .build/Universal/NetworkHelperSeal.swift -o "$OUT/FlashBridge"
    done
    /usr/bin/lipo -create .build/Universal/{arm64,x86_64}/FlashBridge -output "$BIN/FlashBridge"
fi
/usr/bin/codesign --force --sign - --timestamp=none --options runtime "$APP"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP"
/usr/bin/file "$BIN/"*
if [[ -n "${SEAL:-}" ]]; then
    test "$SEAL" = "$(/usr/bin/shasum -a 256 "$BIN/BridgeRoute" | /usr/bin/cut -d ' ' -f1)"
    /usr/bin/grep -a -F -q "$SEAL" "$BIN/FlashBridge"
fi
echo "Built $APP"
