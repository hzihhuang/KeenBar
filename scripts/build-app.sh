#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/signing.sh
if [[ "$identity" != - ]] && ! /usr/bin/security find-identity -p codesigning | /usr/bin/awk -v sha="$identity" '$2 == sha {found=1} END {exit !found}'; then
  printf '%s\n' 'The fixed signing identity or its private key is missing from the Keychain. The current build was not replaced.' >&2
  exit 1
fi
source scripts/swift-flags.sh
stage=$(mktemp -d "$PWD/build/.stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
dest="build/启览.app"
bundle="$stage/启览.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp native/Info.plist "$bundle/Contents/"
/usr/bin/plutil -convert binary1 -o "$bundle/Contents/Resources/English.strings" native/Resources/English.strings
minimum_macos=$(/usr/bin/plutil -extract LSMinimumSystemVersion raw "$bundle/Contents/Info.plist")
sdk=${QILAN_SDK:-macosx}
sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
sdk_version=$(xcrun --sdk "$sdk" --show-sdk-version)
sdk_flags=(-sdk "$sdk_path")
if (( ${sdk_version%%.*} >= 26 )); then
  sdk_flags+=(-D QILAN_HAS_MACOS26_CAPTURE_API)
fi
app_icon=$(/usr/bin/plutil -extract CFBundleIconFile raw "$bundle/Contents/Info.plist")
xcrun swift "${swift_flags[@]}" scripts/build-icons.swift \
  "$bundle/Contents/Resources/$app_icon" "$bundle/Contents/Resources/StatusIcon.png"
xcrun --sdk "$sdk" swiftc -O -whole-module-optimization -swift-version 5 "${sdk_flags[@]}" -parse-as-library -D QILAN_OCR_WORKER \
  -target "$(uname -m)-apple-macosx${minimum_macos}" "${swift_flags[@]}" \
  native/Features/OCR/OCR.swift -o "$bundle/Contents/MacOS/QilanOCR"
/usr/bin/codesign --force --sign "$identity" --timestamp=none --identifier local.study.qilan.ocr "$bundle/Contents/MacOS/QilanOCR"
extension="$bundle/Contents/PlugIns/FinderTools.appex"
mkdir -p "$extension/Contents/MacOS" "$extension/Contents/Resources"
cp "$bundle/Contents/Resources/English.strings" "$extension/Contents/Resources/"
cp native/FinderTools/Info.plist "$extension/Contents/"
xcrun --sdk "$sdk" swiftc -O -whole-module-optimization -swift-version 5 "${sdk_flags[@]}" -parse-as-library -application-extension \
  -target "$(uname -m)-apple-macosx${minimum_macos}" "${swift_flags[@]}" \
  native/Shared/Localization.swift native/FinderMenu.swift native/FinderTools/FinderSync.swift -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$extension/Contents/MacOS/FinderTools"
/usr/bin/codesign --force --sign "$identity" --timestamp=none --entitlements native/FinderTools/Entitlements.plist "$extension"
# The macOS 26 screenshot branch references Objective-C classes absent on macOS 15.
xcrun --sdk "$sdk" swiftc -O -whole-module-optimization -swift-version 5 "${sdk_flags[@]}" \
  -target "$(uname -m)-apple-macosx${minimum_macos}" \
  "${swift_flags[@]}" \
  native/App/*.swift native/Core/*.swift native/Storage/*.swift native/Shared/*.swift \
  native/Features/*/*.swift native/FinderMenu.swift native/FinderActions.swift \
  -o "$bundle/Contents/MacOS/Qilan" \
  -framework AppKit -lsqlite3 -framework SwiftUI -framework Carbon -framework AVFoundation -framework ApplicationServices \
  -framework ServiceManagement -framework CoreImage -framework ImageIO \
  -Xlinker -weak_framework -Xlinker ScreenCaptureKit
if (( ${sdk_version%%.*} >= 26 )); then
  if ! xcrun dyld_info -imports "$bundle/Contents/MacOS/Qilan" |
    /usr/bin/grep -F 'SCScreenshotConfiguration [weak-import]' >/dev/null; then
    printf '%s\n' 'The macOS 26 screenshot class must be weakly linked.' >&2
    exit 1
  fi
fi
app_id=$(/usr/bin/plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")
if [[ "$app_id" != "local.study.qilan" ]]; then
  printf '%s\n' 'The application identifier changed; refusing to replace the existing build.' >&2
  exit 1
fi
if [[ "$identity" == - ]]; then
  /usr/bin/codesign --force --sign - --timestamp=none "$bundle"
else
  /usr/bin/codesign --force --sign "$identity" --timestamp=none --requirements "=designated => $requirement" "$bundle"
fi
/usr/bin/codesign --verify --deep --strict -R="$requirement" "$bundle"
if [[ -e "$dest" ]]; then mv "$dest" "$stage/previous.app"; fi
if ! mv "$bundle" "$dest"; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$dest"; fi
  exit 1
fi
printf 'Built %s\n' "$dest"
