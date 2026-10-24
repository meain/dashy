#!/usr/bin/env bash
# Run unit tests. With only CommandLineTools installed (no Xcode), swift-testing lives
# outside the default search paths, so point the compiler and linker at it.
set -euo pipefail

cd "$(dirname "$0")/.."
dev="$(xcode-select -p)"
flags=()
if [ -d "$dev/Library/Developer/Frameworks/Testing.framework" ]; then
  fw="$dev/Library/Developer/Frameworks"
  lib="$dev/Library/Developer/usr/lib"
  flags=(-Xswiftc -F -Xswiftc "$fw" -Xlinker -F -Xlinker "$fw"
         -Xlinker -rpath -Xlinker "$fw" -Xlinker -rpath -Xlinker "$lib")
fi
exec swift test --build-system native ${flags[@]+"${flags[@]}"} "$@"
