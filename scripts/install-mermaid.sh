#!/usr/bin/env bash
# Install the pinned mermaid.js where dashy looks for it, so ```mermaid blocks render as diagrams.
# Without it they stay plain code blocks.
set -euo pipefail

version="${DASHY_MERMAID_VERSION:-12.3.0}"
dest="$HOME/Library/Application Support/dashy/mermaid"

mkdir -p "$dest"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
(cd "$tmp" && npm pack --silent --no-fund --no-audit "mermaid@$version" >/dev/null && tar xzf ./*.tgz package/dist/mermaid.min.js)
cp "$tmp/package/dist/mermaid.min.js" "$dest/mermaid.min.js"

cat > "$dest/page.html" <<'HTML'
<!doctype html>
<html><head><meta charset="utf-8">
<style>html,body{margin:0;background:#fff}body{display:inline-block;padding:12px}</style>
<script src="mermaid.min.js"></script>
<script>mermaid.initialize({ startOnLoad: false, theme: "default", securityLevel: "strict" });</script>
</head><body></body></html>
HTML
echo "installed mermaid $version at $dest (restart Dashy to pick it up)"
