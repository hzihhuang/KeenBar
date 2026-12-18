#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-flags.sh
xcrun swiftc -O -whole-module-optimization -swift-version 5 -parse-as-library \
  "${swift_flags[@]}" native/Storage/*.swift native/Features/Clipboard/ClipboardHistory.swift \
  native/Features/Screenshot/{ScreenshotSettings,ScreenshotHistory}.swift native/Features/Calculator/*.swift \
  native/Features/OCR/OCR.swift tests/Regression.swift -lsqlite3 -o build/QilanRegression
build/QilanRegression
