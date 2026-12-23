#!/usr/bin/env bash
# edbg-bridge-check.sh — watchdog probe for the eDBG MCP bridge.
#
# Designed for a systemd user timer: exit 0 silently while the endpoint
# answers, and only call restore.sh when it is actually down. Repair output
# goes to the journal of the calling unit.
#
# The probe is a JSON-RPC initialize POST (a plain GET opens a long-lived SSE
# stream that never completes). A 4xx/5xx, a timeout, or a refused connection
# triggers a repair.
#
# eDBG can also answer that while its tools hang, because they share one lock. So
# the probe then calls the read-only status tool, which waits for that lock. A run,
# continue or wait_stop holds it for up to 90 seconds; only when status gets no turn
# for EDBG_STUCK_AFTER seconds (default 200) is eDBG restarted. During a wait this
# script therefore takes as long as the wait does.
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT="${EDBG_PORT:-19810}"
URL="http://127.0.0.1:${PORT}/mcp"
STUCK_AFTER="${EDBG_STUCK_AFTER:-200}"
case "${STUCK_AFTER}" in
  *[!0-9]*|0*) echo "[warn] EDBG_STUCK_AFTER='${STUCK_AFTER}' is not a positive whole number; using 200" >&2; STUCK_AFTER=200 ;;
esac

command -v curl >/dev/null 2>&1 || { echo "[FAIL] curl not found (needed for the endpoint probe)" >&2; exit 1; }

HDRS="$(mktemp)" || exit 1
trap 'rm -f "${HDRS}"' EXIT
# post SECONDS BODY [SESSION]: one MCP POST; prints the HTTP code.
post() {
  curl -sS -m "$1" -D "${HDRS}" -o /dev/null -w '%{http_code}' -X POST \
    -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    ${3:+-H "Mcp-Session-Id: $3"} -d "$2" "${URL}" 2>/dev/null
}
code="$(post 5 '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"watchdog","version":"0"}}}')" || code=000
sid="$(tr -d '\r' <"${HDRS}" | awk 'tolower($1)=="mcp-session-id:"{print $2}')"

stuck=0
if [ "${code}" = 200 ]; then
  post 5 '{"jsonrpc":"2.0","method":"notifications/initialized"}' "${sid}" >/dev/null
  rc=0
  code="$(post "${STUCK_AFTER}" '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"status","arguments":{}}}' "${sid}")" || rc=$?
  # 28 is curl's timeout: connected, but no answer. Other failures mean the
  # connection broke, for example because eDBG was restarted meanwhile.
  if [ "${rc}" -eq 28 ]; then stuck=1; fi
fi

# The server never expires sessions, so drop the one the probe created.
if [ -n "${sid}" ]; then
  curl -s -m 5 -o /dev/null -X DELETE -H "Mcp-Session-Id: ${sid}" "${URL}" || true
fi

if [ "${stuck}" -eq 0 ] && [ "${code}" = 200 ]; then
  exit 0
fi

rm -f "${HDRS}"
if [ "${stuck}" -eq 1 ]; then
  echo "[..] eDBG answers, but its tools have been blocked for ${STUCK_AFTER}s — restarting it"
  exec "${REPO_DIR}/restore.sh" restart --force
fi
echo "[..] ${URL} returned HTTP ${code} — running restore.sh"
exec "${REPO_DIR}/restore.sh"
