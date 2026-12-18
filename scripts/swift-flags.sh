#!/bin/bash
# Some Command Line Tools upgrades leave two definitions of SwiftBridging.
# Give Swift a project-local resource tree with just the current module map.
mkdir -p "$PWD/build/swift-cache"
swift_flags=(-module-cache-path "$PWD/build/swift-cache")
usr=$(dirname "$(dirname "$(xcrun --find swiftc)")")
if [[ -f "$usr/include/swift/module.modulemap" && -f "$usr/include/swift/bridging.modulemap" ]] &&
   grep -q 'module SwiftBridging' "$usr/include/swift/module.modulemap" &&
   grep -q 'extern module SwiftBridging' "$usr/include/module.modulemap"; then
  local_usr="$PWD/build/toolchain/usr"
  mkdir -p "$local_usr/lib/swift" "$local_usr/include/swift"
  for resource in "$usr/lib/swift/"*; do
    ln -sfn "$resource" "$local_usr/lib/swift/${resource##*/}"
  done
  cp -p "$usr/include/module.modulemap" "$local_usr/include/"
  cp -p "$usr/include/swift/bridging"{,.modulemap} "$local_usr/include/swift/"
  swift_flags+=(-resource-dir "$local_usr/lib/swift")
fi
