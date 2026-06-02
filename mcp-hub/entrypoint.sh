#!/usr/bin/env bash
set -Eeuo pipefail

export MCP_ROOT="${MCP_ROOT:-/data}"
export PIP_CACHE_DIR="${PIP_CACHE_DIR:-$MCP_ROOT/cache/pip}"
export UV_CACHE_DIR="${UV_CACHE_DIR:-$MCP_ROOT/cache/uv}"
export NPM_CONFIG_CACHE="${NPM_CONFIG_CACHE:-$MCP_ROOT/cache/npm}"

mcp-hub ensure-dirs
mcp-hub render-config

server_count="$(
  python3 - "$MCP_ROOT/config/servers.json" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)
print(len((data or {}).get("mcpServers", {})))
PY
)"

if [[ "${MCP_HUB_EXPOSE:-true}" == "true" && "$server_count" -gt 0 ]]; then
  exec mcp-proxy \
    --pass-environment \
    --port="${MCP_HUB_INTERNAL_PORT:-8080}" \
    --host=0.0.0.0 \
    --named-server-config "$MCP_ROOT/config/servers.json"
fi

exec mcp-hub serve-idle --port "${MCP_HUB_INTERNAL_PORT:-8080}"
