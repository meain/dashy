#!/usr/bin/env bash
# Poor man's live reload for Dashy Debug: on every change under Sources/, rebuild the debug binary, swap it into
# build/Dashy Debug.app and relaunch only that instance (detached). Never touches the primary Dashy.
# Usage: make dev   (Ctrl-C stops the watcher; the last instance keeps running)
set -uo pipefail
cd "$(dirname "$0")/.."

# Own scratch dir so make test/build with other flags never invalidate this cache.
scratch=(--scratch-path .build-dev)
app="build/Dashy Debug.app"
bin_in_app="$app/Contents/MacOS/dashy"
proc_pattern='Dashy Debug.app/Contents/MacOS/dashy$'

command -v entr >/dev/null || { echo "entr not found (add it to flake.nix or the nix profile)" >&2; exit 1; }

reload() {
  start=$(date +%s)
  if ! swift build --build-system native "${scratch[@]}" -c debug --product dashy >/tmp/dashy-dev-build.log 2>&1; then
    grep -E 'error:' /tmp/dashy-dev-build.log | head -n 15
    echo "build failed; keeping the running instance"; return 0
  fi
  src="$(swift build --build-system native "${scratch[@]}" -c debug --show-bin-path)/dashy"
  cp "$src" "$bin_in_app.new" && mv "$bin_in_app.new" "$bin_in_app"
  codesign --force --sign - "$app" >/dev/null 2>&1
  pkill -f "$proc_pattern" 2>/dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$proc_pattern" >/dev/null || break; sleep 0.3; done
  (nohup "$bin_in_app" >/dev/null 2>&1 &)
  echo "reloaded in $(( $(date +%s) - start ))s ($(date +%H:%M:%S))"
}

if [ ! -d "$app" ]; then
  echo "no $app yet, bundling once"
  make debug-app >/dev/null || exit 1
fi

if [ "${1:-}" = "--once" ]; then reload; exit 0; fi

reload
# entr -d exits (status 2) when a file is added to a watched directory; loop to pick up the new file list.
while true; do
  { fd -e swift . Sources; echo Package.swift; } | entr -dn "$0" --once
  [ $? -eq 2 ] || break
done
