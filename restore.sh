#!/usr/bin/env bash
# restore.sh — bring the eDBG MCP bridge back up. Idempotent, safe to re-run.
#
# The MCP HTTP server runs ON the Android device (root); the host only sees it
# through an adb port-forward. This script fixes both halves, in order:
#   0. pick the one attached device (or ANDROID_SERIAL) and confirm root
#   1. push the local eDBG build when /data/local/tmp/eDBG is missing
#      (EDBG_FORCE_PUSH=1 also replaces a differing device copy)
#   2. start `eDBG --mcp --prefer uprobe` on the device if it is not running
#   3. adb forward tcp:$PORT -> tcp:$PORT
#   4. verify the endpoint with a JSON-RPC initialize (POST — a plain GET opens
#      a long-lived SSE stream that never completes)
#
# With no phone attached it exits 0 after a [skip] note, so a systemd oneshot
# stays green when the device is unplugged. An adb that fails or hangs is an
# error (exit 1), not a missing phone. Set EDBG_WAIT=<seconds> to wait for the
# phone to appear (the restore unit sets EDBG_WAIT=10).
#
# Only one copy runs at a time: a second one waits for the first to finish.
#
# Environment:
#   EDBG_PORT        MCP port on both sides (default 19810)
#   EDBG_BIN         local binary to deploy (default bin/eDBG_v2.3.0)
#   EDBG_FORCE_PUSH  1 = overwrite a differing device binary
#   EDBG_WAIT        seconds to wait for a device (default 0)
#   ANDROID_SERIAL   device to use; required when several are attached
#   ADB_TIMEOUT      seconds allowed per adb call (default 20; pushes get 120)
#   EDBG_LOCK_WAIT   seconds to wait for another restore.sh (default 120)
set -euo pipefail

PORT="${EDBG_PORT:-19810}"
DEVICE_BIN=/data/local/tmp/eDBG
URL="http://127.0.0.1:${PORT}/mcp"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_BIN="${EDBG_BIN:-${REPO_DIR}/bin/eDBG_v2.3.0}"
EDBG_WAIT="${EDBG_WAIT:-0}"
ADB_TIMEOUT="${ADB_TIMEOUT:-20}"
EDBG_LOCK_WAIT="${EDBG_LOCK_WAIT:-120}"

ADB="$(command -v adb || true)"
[ -n "${ADB}" ] || ADB="${HOME}/Android/Sdk/platform-tools/adb"
[ -x "${ADB}" ] || { echo "[FAIL] adb not found (looked in PATH and ~/Android/Sdk/platform-tools)" >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "[FAIL] curl not found (needed for the endpoint check)" >&2; exit 1; }
command -v timeout >/dev/null 2>&1 || { echo "[FAIL] timeout not found (GNU coreutils; needed to bound adb calls)" >&2; exit 1; }
[ -f "${LOCAL_BIN}" ] || { echo "[FAIL] ${LOCAL_BIN} missing (set EDBG_BIN to another build)" >&2; exit 1; }

case "${EDBG_WAIT}" in
  ''|*[!0-9]*) echo "[warn] EDBG_WAIT='${EDBG_WAIT}' is not a whole number; using 0" >&2; EDBG_WAIT=0 ;;
esac
case "${EDBG_LOCK_WAIT}" in
  ''|*[!0-9]*) echo "[warn] EDBG_LOCK_WAIT='${EDBG_LOCK_WAIT}' is not a whole number; using 120" >&2; EDBG_LOCK_WAIT=120 ;;
esac
# 0 is rejected too: `timeout 0` means no limit at all.
case "${ADB_TIMEOUT}" in
  *[!0-9]*|0*) echo "[warn] ADB_TIMEOUT='${ADB_TIMEOUT}' is not a positive whole number; using 20" >&2; ADB_TIMEOUT=20 ;;
esac

case "${PORT}" in
  ''|*[!0-9]*) echo "[FAIL] EDBG_PORT must be a number, got '${PORT}'" >&2; exit 1 ;;
esac
if [ "${#PORT}" -gt 5 ] || [ "${PORT}" -lt 1 ] || [ "${PORT}" -gt 65535 ]; then
  echo "[FAIL] EDBG_PORT must be between 1 and 65535, got ${PORT}" >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

# One run at a time: the watchdog and a manual run could otherwise both see no
# daemon and both start one. The lock is on the repo directory, so it needs no
# lock file and disappears with the process.
if command -v flock >/dev/null 2>&1; then
  exec 9<"${REPO_DIR}"
  if ! flock -n 9; then
    echo "[..] another restore.sh is running; waiting up to ${EDBG_LOCK_WAIT}s"
    flock -w "${EDBG_LOCK_WAIT}" 9 || { echo "[FAIL] the other restore.sh did not finish" >&2; exit 1; }
  fi
else
  echo "[warn] flock not found; do not run two copies of restore.sh at once" >&2
fi

# Every adb call is bounded: a frozen adb shell must not hang the watchdog.
# 9>&- keeps the lock out of the adb server, which adb may start in the
# background and which would otherwise hold the lock for as long as it lives.
adb_t() { timeout "${ADB_TIMEOUT}" "${ADB}" "$@" 9>&-; }

# Serials in state "device"; only the pinned one when ANDROID_SERIAL is set.
ready_serials() {
  awk -v want="${ANDROID_SERIAL:-}" '$2=="device" && (want=="" || $1==want){print $1}' "${TMP}/devices"
}

# 0) wait a little for the phone, then bail out cleanly if there is none ------
deadline=$((SECONDS + EDBG_WAIT))
while :; do
  adb_rc=0
  adb_t devices >"${TMP}/devices" 2>"${TMP}/adb.err" || adb_rc=$?
  SERIALS=""
  if [ "${adb_rc}" -eq 0 ]; then SERIALS="$(ready_serials)"; fi
  if [ -n "${SERIALS}" ] || [ "${SECONDS}" -ge "${deadline}" ]; then break; fi
  sleep 2
done
if [ "${adb_rc}" -ne 0 ]; then
  if [ "${adb_rc}" -eq 124 ]; then
    echo "[FAIL] 'adb devices' did not answer within ${ADB_TIMEOUT}s; try: adb kill-server" >&2
  else
    echo "[FAIL] 'adb devices' failed (exit ${adb_rc}):" >&2
    sed 's/^/       /' "${TMP}/adb.err" >&2
  fi
  exit 1
fi
if [ -z "${SERIALS}" ]; then
  if [ -n "${ANDROID_SERIAL:-}" ]; then
    echo "[skip] no adb device attached as ANDROID_SERIAL=${ANDROID_SERIAL} — nothing to do"
  else
    echo "[skip] no adb device attached — nothing to do"
  fi
  # Name devices adb can see but not use (unauthorized, offline, no permissions).
  awk -v want="${ANDROID_SERIAL:-}" \
    'NR>1 && NF>1 && $1!="*" && $2!="device" && (want=="" || $1==want){print "       adb sees: " $0}' "${TMP}/devices"
  exit 0
fi
if [ "$(printf '%s\n' "${SERIALS}" | wc -l)" -ne 1 ]; then
  echo "[FAIL] several adb devices attached; set ANDROID_SERIAL to one of:" >&2
  printf '%s\n' "${SERIALS}" | sed 's/^/         /' >&2
  exit 1
fi
SERIAL="${SERIALS}"
export ANDROID_SERIAL="${SERIAL}"

# Without this check a denied su looks like "binary missing" and the push below
# would overwrite a deliberately deployed device build.
if [ "$(adb_t shell "su -c 'id -u'" 2>/dev/null | tr -d '\r')" != "0" ]; then
  echo "[FAIL] no root on ${SERIAL} (su denied or timed out)" >&2
  exit 1
fi

# 1) device-side binary -------------------------------------------------------
# A differing device binary is left alone by default: it may have been deployed
# on purpose. EDBG_FORCE_PUSH=1 replaces it; EDBG_BIN selects another local build.
# "missing" is reported explicitly so a failed or timed-out read is not mistaken
# for an absent file.
remote_md5="$(adb_t shell "su -c '[ -e ${DEVICE_BIN} ] && md5sum ${DEVICE_BIN} || echo missing'" 2>/dev/null | tr -d '\r' | awk 'NR==1{print $1}' || true)"
local_md5="$(md5sum "${LOCAL_BIN}" 2>/dev/null | awk '{print $1}')"
if [ -z "${remote_md5}" ]; then
  echo "[FAIL] could not read ${DEVICE_BIN} on ${SERIAL} (adb failed or timed out)" >&2
  exit 1
elif [ "${remote_md5}" = "missing" ]; then
  echo "[..] pushing ${LOCAL_BIN##*/} to ${DEVICE_BIN} (missing on device)"
  ADB_TIMEOUT=120 adb_t push "${LOCAL_BIN}" "${DEVICE_BIN}" >/dev/null
  adb_t shell "su -c 'chmod 755 ${DEVICE_BIN}'" >/dev/null
elif [ "${remote_md5}" != "${local_md5}" ]; then
  if [ "${EDBG_FORCE_PUSH:-0}" = "1" ]; then
    echo "[..] pushing ${LOCAL_BIN##*/} (EDBG_FORCE_PUSH=1)"
    ADB_TIMEOUT=120 adb_t push "${LOCAL_BIN}" "${DEVICE_BIN}" >/dev/null
    adb_t shell "su -c 'chmod 755 ${DEVICE_BIN}'" >/dev/null
  else
    echo "[warn] device eDBG binary differs from ${LOCAL_BIN##*/}; keeping the device copy"
    echo "       (set EDBG_FORCE_PUSH=1 to overwrite)"
  fi
else
  echo "[ok] eDBG binary on device matches ${LOCAL_BIN##*/}"
fi

# 2) device-side daemon -------------------------------------------------------
# pidof avoids parsing `ps` output, which can hang or short-circuit under
# pipefail (ps ... | grep -q exits early and may SIGPIPE the writer).
device_pid() {
  adb_t shell "su -c 'pidof eDBG'" 2>/dev/null | tr -d '\r' | awk 'NR==1{print $1}'
}

pid="$(device_pid || true)"
if [ -n "${pid}" ]; then
  echo "[ok] eDBG daemon already running on device (${SERIAL}, pid ${pid})"
else
  echo "[..] starting eDBG --mcp --prefer uprobe on device (root, detached)"
  # --prefer uprobe is explicit on purpose. v2.3.0's --mcp already forces
  # ALL_UPROBE (main.go), but a later build might not; without uprobe preference
  # eDBG can arm a kernel-wide kprobe on perf_output_sample whose
  # bpf_send_signal(19) SIGSTOPs ANY process generating perf events (ColorOS
  # perf framework profiles shell activity) — every adb shell freezes at exit.
  adb_t shell "su -c 'nohup ${DEVICE_BIN} --mcp --prefer uprobe --mcp-port ${PORT} </dev/null >/data/local/tmp/edbg_mcp.log 2>&1 &'"
  pid=""
  for _ in 1 2 3 4 5; do
    sleep 1
    pid="$(device_pid || true)"
    if [ -n "${pid}" ]; then break; fi
  done
  if [ -n "${pid}" ]; then
    echo "[ok] eDBG daemon started on device (pid ${pid})"
  else
    echo "[FAIL] daemon did not start; device log:" >&2
    adb_t shell "su -c 'cat /data/local/tmp/edbg_mcp.log'" >&2 || true
    exit 1
  fi
fi

# 3) host-side adb forward ----------------------------------------------------
adb_t forward "tcp:${PORT}" "tcp:${PORT}" >/dev/null
echo "[ok] adb forward tcp:${PORT} -> tcp:${PORT} (${SERIAL})"

# 4) verify -------------------------------------------------------------------
HDRS="${TMP}/headers"
: >"${HDRS}"
code="$(curl -sS -m 5 -D "${HDRS}" -o /dev/null -w '%{http_code}' -X POST \
  -H 'Content-Type: application/json' -H 'Accept: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"edbg-restore","version":"0"}}}' \
  "${URL}")" || code=000
# The server never expires sessions, so drop the one the probe created.
sid="$(tr -d '\r' <"${HDRS}" | awk 'tolower($1)=="mcp-session-id:"{print $2}')"
if [ -n "${sid}" ]; then
  curl -s -m 5 -o /dev/null -X DELETE -H "Mcp-Session-Id: ${sid}" "${URL}" || true
fi
if [ "${code}" = "200" ]; then
  echo "[ok] MCP endpoint reachable at ${URL}"
  echo "     reconnect the client: /mcps to check, opencode reload (or restart) to retry"
else
  echo "[FAIL] ${URL} not reachable from host (HTTP ${code})" >&2
  if [ -n "${pid:-}" ]; then
    echo "       eDBG is running (pid ${pid}); if it was started with other flags or another port, stop it:" >&2
    echo "       adb shell \"su -c 'pkill eDBG'\"" >&2
  fi
  exit 1
fi
