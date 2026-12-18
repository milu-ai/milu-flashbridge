#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/swiftpm.sh --product FlashBridge
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
files=()
for file in Sources/FlashBridge/*.swift; do
    if [[ "$file" != "Sources/FlashBridge/main.swift" ]]; then files+=("$file"); fi
done
if [[ -e .build/debug/BridgeCore.o ]]; then
    core=(-I .build/debug .build/debug/BridgeCore.o)
else
    core=(-I .build/debug/Modules .build/debug/BridgeCore.build/*.swift.o)
fi
/usr/bin/swiftc -swift-version 5 -D DEBUG -parse-as-library -module-name AccessAppChecks \
    "${core[@]}" "${files[@]}" Tests/AccessAppChecks.swift -o .build/AccessAppChecks
.build/AccessAppChecks
