#!/usr/bin/env bash
# Install the pinned claude-agent-acp adapter where dashy looks for it.
set -euo pipefail

version="${DASHY_ADAPTER_VERSION:-0.94.0}"
dest="$HOME/Library/Application Support/dashy/adapter"

mkdir -p "$dest"
cd "$dest"
[ -f package.json ] || echo '{"name":"dashy-adapter","private":true}' > package.json
npm install --no-fund --no-audit --save-exact "@agentclientprotocol/claude-agent-acp@$version"

bin="$dest/node_modules/.bin/claude-agent-acp"
test -x "$bin"
echo "installed $("$bin" --version 2>/dev/null || echo "$version") at $bin"
