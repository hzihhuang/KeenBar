#!/bin/bash
# Replace a local KeenBar installation without changing its signing identity.
set -euo pipefail
cd "$(dirname "$0")/.."
check=none
if [[ $# == 1 && ( "${1:-}" == --check-menu-movement || "${1:-}" == --check-menu-ui || "$1" == --check-menu-peer ) ]]; then
    check="$1"
    shift
elif [[ $# != 0 ]]; then
    echo "Usage: scripts/install-app.sh [--check-menu-movement|--check-menu-ui|--check-menu-peer]" >&2
    exit 1
fi
source scripts/signing.sh
source scripts/swift-flags.sh
dest="/Applications/启览.app"
src="$PWD/build/启览.app"
if [[ -L "$dest" || -L "$src" || ! -d "$src" || ! -w /Applications ]]; then
    echo "A local build and write access to /Applications are required. Symlinks are not supported." >&2
    exit 1
fi
if [[ -e "$dest" ]]; then
    /usr/bin/codesign --verify --deep --strict -R="$requirement" "$dest"
fi
stage=$(/usr/bin/mktemp -d "$PWD/build/.install.XXXXXX")
/usr/bin/ditto "$src" "$stage/启览.app"
/usr/bin/codesign --verify --deep --strict -R="$requirement" "$stage/启览.app"

xcrun swift "${swift_flags[@]}" -e '
import AppKit
let url = URL(fileURLWithPath: "/Applications/启览.app", isDirectory: true)
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "local.study.qilan")
guard apps.allSatisfy({ $0.bundleURL?.standardizedFileURL.path == url.path }) else { print("Another copy of KeenBar is running"); exit(2) }
for app in apps where !app.isTerminated {
    guard app.terminate() else {print("Could not request quit"); exit(3)}
}
let deadline = Date().addingTimeInterval(15)
while apps.contains(where: { !$0.isTerminated }) && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
guard apps.allSatisfy({ $0.isTerminated }) else {print("Quit pending"); exit(4)}
print("Prior copy closed")
'

# Keep the previous bundle available for recovery, outside Launch Services.
if [[ -e "$dest" ]]; then
    /bin/mv "$dest" "$stage/old.app.bak"
fi
if ! /bin/mv "$stage/启览.app" "$dest" || ! /usr/bin/codesign --verify --deep --strict -R="$requirement" "$dest"; then
    if [[ -e "$dest" ]]; then /bin/mv "$dest" "$stage/failed.app.bak"; fi
    if [[ -e "$stage/old.app.bak" ]]; then
        /bin/mv "$stage/old.app.bak" "$dest"
        /usr/bin/open "$dest"
    fi
    exit 5
fi
/usr/bin/codesign -d -r- "$dest"
/usr/bin/plutil -extract CFBundleShortVersionString raw "$dest/Contents/Info.plist"
/usr/bin/plutil -extract CFBundleVersion raw "$dest/Contents/Info.plist"
if [[ "$check" == --check-menu-peer ]]; then
    /usr/bin/open "$dest" --args --check-menu-movement --check-menu-peer
elif [[ "$check" == --check-menu-ui ]]; then
    /usr/bin/open "$dest" --args --check-menu-movement --check-menu-ui
elif [[ "$check" == --check-menu-movement ]]; then
    /usr/bin/open "$dest" --args --check-menu-movement
else
    /usr/bin/open "$dest"
fi
printf 'Installed %s\n' "$dest"
if [[ -d "$stage/old.app.bak" ]]; then printf 'Backup %s/old.app.bak\n' "$stage"; fi
