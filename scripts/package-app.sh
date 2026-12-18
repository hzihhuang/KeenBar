#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/signing.sh
bundle="$PWD/build/启览.app"
/usr/bin/codesign --verify --deep --strict -R="$requirement" "$bundle"
arch=$(/usr/bin/lipo -archs "$bundle/Contents/MacOS/Qilan")
if [[ "$arch" == *" "* ]]; then arch=universal; fi
stage=$(/usr/bin/mktemp -d "$PWD/build/.zip.XXXXXX")
trap '/bin/rm -rf "$stage"' EXIT
file="启览-macOS-$arch.zip"
if [[ "$identity" == - ]]; then file="启览-macOS-$arch-local.zip"; fi
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$bundle" "$stage/$file"
/bin/mv -f "$stage/$file" "$PWD/build/$file"
printf 'Packaged build/%s\n' "$file"
