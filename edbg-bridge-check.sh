#!/usr/bin/env bash
# edbg-bridge-check.sh — watchdog probe for the eDBG MCP bridge.
#
# Designed for a systemd user timer: exit 0 silently while the endpoint
# answers, and only call restore.sh when it is actually down. Repair output
# goes to the journal of the calling unit.
#
# The probe is a JSON-RPC initialize POST (a plain GET opens a long-lived SSE
# stream that never completes). HTTP 200 means healthy; a 4xx/5xx, a timeout,
# or a refused connection triggers a repair.
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT="${EDBG_PORT:-19810}"
URL="http://127.0.0.1:${PORT}/mcp"

command -v curl >/dev/null 2>&1 || { echo "[FAIL] curl not found (needed for the endpoint probe)" >&2; exit 1; }

HDRS="$(mktemp)" || exit 1
trap 'rm -f "${HDRS}"' EXIT
code="$(curl -sS -m 5 -D "${HDRS}" -o /dev/null -w '%{http_code}' -X POST \
    -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"watchdog","version":"0"}}}' \
    "${URL}" 2>/dev/null)" || code=000

# The server never expires sessions, so drop the one the probe created.
sid="$(tr -d '\r' <"${HDRS}" | awk 'tolower($1)=="mcp-session-id:"{print $2}')"
if [ -n "${sid}" ]; then
  curl -s -m 5 -o /dev/null -X DELETE -H "Mcp-Session-Id: ${sid}" "${URL}" || true
fi

if [ "${code}" = "200" ]; then
  exit 0
fi

echo "[..] ${URL} returned HTTP ${code} — running restore.sh"
rm -f "${HDRS}"
exec "${REPO_DIR}/restore.sh"
