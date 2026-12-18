#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/swiftpm.sh --product BridgeChecks
.build/debug/BridgeChecks "$@"
