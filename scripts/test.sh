#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-flags.sh
app="$PWD/build/启览.app"
out=$(mktemp -d "$PWD/build/.test.XXXXXX")
trap 'rm -rf "$out"' EXIT
codesign --verify --strict "$app"
target="$out/Toggle Target.app"
mkdir -p "$target/Contents/MacOS"
suffix="${out##*.}"
/usr/libexec/PlistBuddy -c 'Add :CFBundleName string Toggle Target' \
  -c "Add :CFBundleIdentifier string local.study.qilan.fixture.${suffix}" \
  -c 'Add :CFBundleExecutable string ToggleTarget' -c 'Add :CFBundlePackageType string APPL' "$target/Contents/Info.plist" >/dev/null
xcrun swiftc -swift-version 5 "${swift_flags[@]}" native/fixtures/ToggleTarget.swift \
  -o "$target/Contents/MacOS/ToggleTarget"
codesign --force --sign - "$target" 2>/dev/null
if [[ "${1:-}" != --metrics ]]; then
  export QILAN_TEST_SNAPSHOTS="$PWD/build/snapshots"
  mkdir -p "$QILAN_TEST_SNAPSHOTS"
fi
"$app/Contents/MacOS/Qilan" --ui-test "$@" "$target" > "$out/out" 2> "$out/err" || { cat "$out/out" "$out/err"; exit 1; }
cat "$out/out" "$out/err"
grep -q '^PASS:' "$out/out"
