#!/usr/bin/env bash
# restore.sh — bring the eDBG MCP bridge back up. Idempotent, safe to re-run.
#
#   restore.sh            repair whatever is down (the watchdog runs this)
#   restore.sh status     show device, daemon, forward and session; changes nothing
#   restore.sh restart    stop the daemon, then bring the bridge up
#   restore.sh stop       stop the daemon and remove the forward
#
# restart and stop refuse while a client has a target attached; add --force to
# override. Stopping resumes an app that is held at a breakpoint.
#
# The MCP HTTP server runs ON the Android device (root); the host only sees it
# through an adb port-forward. This script fixes both halves, in order:
#   0. pick the one attached device (or ANDROID_SERIAL) and confirm root
#   1. push the local eDBG build when /data/local/tmp/eDBG is missing
#      (EDBG_FORCE_PUSH=1 also replaces a differing device copy)
#   2. start `eDBG --mcp --prefer uprobe` on the device if it is not running
#   3. adb forward tcp:$PORT -> tcp:$PORT
#   4. verify the endpoint with a JSON-RPC initialize (POST — a plain GET opens
#      a long-lived SSE stream that never completes); a daemon that listens but
#      does not answer three times is restarted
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
#   EDBG_BIN         local binary to deploy (default bin/eDBG_v2.3.0-local2)
#   EDBG_FORCE_PUSH  1 = overwrite a differing device binary
#   EDBG_WAIT        seconds to wait for a device (default 0)
#   ANDROID_SERIAL   device to use; required when several are attached
#   ADB_TIMEOUT      seconds allowed per adb call (default 20; pushes get 120)
#   EDBG_LOCK_WAIT   seconds to wait for another restore.sh (default 120)
set -euo pipefail

usage() { echo "usage: ${0##*/} [status | restart [--force] | stop [--force]]" >&2; exit 2; }
CMD="${1:-up}" FORCE=0
case "${CMD}" in
  up|status) [ $# -le 1 ] || usage ;;
  restart|stop)
    if [ $# -eq 2 ] && [ "$2" = "--force" ]; then FORCE=1; elif [ $# -ne 1 ]; then usage; fi ;;
  *) usage ;;
esac

PORT="${EDBG_PORT:-19810}"
DEVICE_BIN=/data/local/tmp/eDBG
URL="http://127.0.0.1:${PORT}/mcp"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_BIN="${EDBG_BIN:-${REPO_DIR}/bin/eDBG_v2.3.0-local2}"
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
if [ "${CMD}" = status ]; then
  :   # read-only, so it need not wait
elif command -v flock >/dev/null 2>&1; then
  exec 9<"${REPO_DIR}"
  if ! flock -n 9; then
    echo "[..] another restore.sh is running; waiting up to ${EDBG_LOCK_WAIT}s"
    flock -w "${EDBG_LOCK_WAIT}" 9 || { echo "[FAIL] the other restore.sh did not finish" >&2; exit 1; }
  fi
else
  echo "[warn] flock not found; do not run two copies of restore.sh at once" >&2
fi

# One MCP POST: mcp_post BODY [SESSION]. Sets HTTP_CODE; body in $TMP/body.
mcp_post() {
  : >"${TMP}/headers"
  HTTP_CODE="$(curl -sS -m 5 -D "${TMP}/headers" -o "${TMP}/body" -w '%{http_code}' -X POST \
    -H 'Content-Type: application/json' -H 'Accept: application/json' \
    ${2:+-H "Mcp-Session-Id: $2"} -d "$1" "${URL}" 2>"${TMP}/curl.err")" || HTTP_CODE=000
}

# Initialize, optionally read edbg://runtime/status into $TMP/status, and drop
# the session again, because the server never expires them. That resource does
# not queue behind a pending wait, unlike the status tool.
probe() {   # probe [status]
  local sid code
  rm -f "${TMP}/status"
  mcp_post '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"edbg-restore","version":"0"}}}'
  code="${HTTP_CODE}"
  sid="$(tr -d '\r' <"${TMP}/headers" | awk 'tolower($1)=="mcp-session-id:"{print $2}')"
  if [ "${1:-}" = status ] && [ "${code}" = 200 ]; then
    mcp_post '{"jsonrpc":"2.0","method":"notifications/initialized"}' "${sid}"
    mcp_post '{"jsonrpc":"2.0","id":2,"method":"resources/read","params":{"uri":"edbg://runtime/status"}}' "${sid}"
    # The text is one JSON string; turn its \n escapes into lines.
    if [ "${HTTP_CODE}" = 200 ] && grep -q 'Target Selected' "${TMP}/body"; then
      awk '{gsub(/\\n/,"\n"); print}' "${TMP}/body" >"${TMP}/status"
    fi
  fi
  if [ -n "${sid}" ]; then
    curl -s -m 5 -o /dev/null -X DELETE -H "Mcp-Session-Id: ${sid}" "${URL}" || true
  fi
  HTTP_CODE="${code}"
}
session_field() { sed -n "s/^$1: //p" "${TMP}/status" | head -n 1; }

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
  # Only the unattended repair treats a missing phone as success.
  [ "${CMD}" = up ] || exit 1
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

# pidof avoids parsing `ps` output, which can hang or short-circuit under
# pipefail (ps ... | grep -q exits early and may SIGPIPE the writer).
# Prints a pid, "none", or nothing when the phone did not answer.
device_pid() {
  adb_t shell "su -c 'pidof eDBG || echo none'" 2>/dev/null | tr -d '\r' | awk 'NR==1{print $1}' || true
}
# Sets pid, empty when eDBG is not running. No answer is an error: taking it for
# "not running" would start a second daemon, or report a stop that never happened.
find_daemon() {
  pid="$(device_pid)"
  case "${pid}" in
    none) pid="" ;;
    '') echo "[FAIL] cannot tell whether eDBG is running on ${SERIAL} (adb failed or timed out)" >&2; exit 1 ;;
  esac
}
# Local addresses, in hex, that listen on PORT on the phone. Ports are hex in /proc.
listeners() {
  adb_t shell "su -c 'cat /proc/net/tcp /proc/net/tcp6'" 2>/dev/null \
    | awk -v p=":$(printf '%04X' "${PORT}")" '$4=="0A" && substr($2,length($2)-4)==p{print $2}' || true
}
wait_gone() {   # wait_gone SECONDS; leaves the last answer in pid
  for _ in $(seq "$1"); do
    pid="$(device_pid)"
    if [ "${pid}" = none ]; then return 0; fi
    sleep 1
  done
  return 1
}
# stop_daemon KILL: SIGTERM first, because eDBG then resumes the target app before
# it exits. KILL=1 ends a daemon that ignores that; an app it held stays stopped.
stop_daemon() {
  echo "[..] stopping eDBG on ${SERIAL}"
  adb_t shell "su -c 'pkill eDBG'" >/dev/null || true
  if ! wait_gone 10; then
    if [ "$1" -eq 1 ] && [ -n "${pid}" ]; then
      echo "[..] eDBG ignores SIGTERM; killing it"
      adb_t shell "su -c 'pkill -KILL eDBG'" >/dev/null || true
      if wait_gone 5; then
        echo "[warn] if an app is still frozen, resume it with unfreeze.sh (see usage.md)" >&2
      fi
    fi
  fi
  if [ "${pid}" != none ]; then
    echo "[FAIL] eDBG is still running (pid ${pid:-unknown})" >&2
    exit 1
  fi
  echo "[ok] eDBG stopped"
}
set_forward() {
  adb_t forward "tcp:${PORT}" "tcp:${PORT}" >/dev/null \
    || { echo "[FAIL] adb forward failed or timed out; is host port ${PORT} in use?" >&2; exit 1; }
}

if [ "${CMD}" = status ]; then
  find_daemon
  echo "device:   ${SERIAL} (root ok)"
  echo "daemon:   ${pid:+running, pid }${pid:-not running}"
  if [ -n "${pid}" ]; then
    echo "command:  $(adb_t shell "su -c 'cat /proc/${pid}/cmdline'" 2>/dev/null | tr '\0\r' '  ' || true)"
    # Loopback only, or reachable from the network?
    listen="$(listeners)"
    case "${listen}" in
      '') echo "listens:  not on port ${PORT}" ;;
      0100007F:*) echo "listens:  phone loopback only" ;;
      *) echo "listens:  every phone interface, without authentication (see Security in usage.md)" ;;
    esac
  fi
  if adb_t forward --list 2>/dev/null | tr -d '\r' \
      | awk -v s="${SERIAL}" -v p="tcp:${PORT}" '$1==s && $2==p && $3==p{f=1} END{exit !f}'; then
    echo "forward:  tcp:${PORT}"
  else
    echo "forward:  missing"
  fi
  probe status
  echo "endpoint: HTTP ${HTTP_CODE}"
  if [ -s "${TMP}/status" ]; then
    if [ "$(session_field 'Target Selected')" = true ]; then
      echo "session:  attached to $(session_field Package) / $(session_field Library), stopped: $(session_field 'Target Stopped')"
    else
      echo "session:  idle"
    fi
  fi
  [ "${HTTP_CODE}" = 200 ] || exit 1
  exit 0
fi

if [ "${CMD}" = restart ] || [ "${CMD}" = stop ]; then
  find_daemon
  if [ -n "${pid}" ]; then
    if [ "${FORCE}" -ne 1 ]; then
      # The forward may be down while a session is live, so set it before asking.
      set_forward
      probe status
      if [ ! -s "${TMP}/status" ]; then
        echo "[FAIL] cannot tell whether a debug session is live (HTTP ${HTTP_CODE}); use --force to stop anyway" >&2
        exit 1
      elif [ "$(session_field 'Target Selected')" != false ]; then
        echo "[FAIL] a client is attached to $(session_field Package); use --force to stop anyway" >&2
        exit 1
      fi
    fi
    stop_daemon "${FORCE}"
  else
    echo "[ok] eDBG was not running"
  fi
  if [ "${CMD}" = stop ]; then
    adb_t forward --remove "tcp:${PORT}" >/dev/null 2>&1 || true
    echo "[ok] adb forward removed"
    if command -v systemctl >/dev/null 2>&1 && systemctl --user is-active -q edbg-mcp-watch.timer 2>/dev/null; then
      echo "[warn] the watchdog will start it again within 2 minutes; to keep it down:"
      echo "       systemctl --user stop edbg-mcp-watch.timer"
    fi
    exit 0
  fi
fi

# 1) device-side binary -------------------------------------------------------
# A differing device binary is left alone by default: it may have been deployed
# on purpose. EDBG_FORCE_PUSH=1 replaces it; EDBG_BIN selects another local build.
# "missing" is reported explicitly so a failed or timed-out read is not mistaken
# for an absent file.
#
# The push goes to a temporary name and is checked before it replaces anything,
# so an interrupted push cannot leave a broken binary. The result belongs to
# root: it runs as root, so the adb shell user should not be able to edit it.
push_bin() {
  ADB_TIMEOUT=120 adb_t push "${LOCAL_BIN}" "${DEVICE_BIN}.new" >/dev/null \
    || { echo "[FAIL] push failed or timed out; ${DEVICE_BIN} was not changed" >&2; exit 1; }
  if [ "$(adb_t shell "su -c 'md5sum ${DEVICE_BIN}.new'" 2>/dev/null | tr -d '\r' | awk 'NR==1{print $1}')" != "${local_md5}" ]; then
    adb_t shell "su -c 'rm -f ${DEVICE_BIN}.new'" >/dev/null 2>&1 || true
    echo "[FAIL] the pushed copy does not match ${LOCAL_BIN##*/}; ${DEVICE_BIN} was not changed" >&2
    exit 1
  fi
  adb_t shell "su -c 'chown root:root ${DEVICE_BIN}.new && chmod 755 ${DEVICE_BIN}.new && mv -f ${DEVICE_BIN}.new ${DEVICE_BIN}'" >/dev/null \
    || { echo "[FAIL] could not install ${DEVICE_BIN}" >&2; exit 1; }
}
remote_md5="$(adb_t shell "su -c '[ -e ${DEVICE_BIN} ] && md5sum ${DEVICE_BIN} || echo missing'" 2>/dev/null | tr -d '\r' | awk 'NR==1{print $1}' || true)"
local_md5="$(md5sum "${LOCAL_BIN}" 2>/dev/null | awk '{print $1}')"
if [ -z "${remote_md5}" ]; then
  echo "[FAIL] could not read ${DEVICE_BIN} on ${SERIAL} (adb failed or timed out)" >&2
  exit 1
elif [ "${remote_md5}" = "missing" ]; then
  echo "[..] pushing ${LOCAL_BIN##*/} to ${DEVICE_BIN} (missing on device)"
  push_bin
elif [ "${remote_md5}" != "${local_md5}" ]; then
  if [ "${EDBG_FORCE_PUSH:-0}" = "1" ]; then
    echo "[..] pushing ${LOCAL_BIN##*/} (EDBG_FORCE_PUSH=1)"
    push_bin
    find_daemon
    if [ -n "${pid}" ]; then
      echo "[warn] the running daemon still uses the old build; run: ${0##*/} restart"
    fi
  else
    echo "[warn] device eDBG binary differs from ${LOCAL_BIN##*/}; keeping the device copy"
    echo "       (set EDBG_FORCE_PUSH=1 to overwrite)"
  fi
else
  echo "[ok] eDBG binary on device matches ${LOCAL_BIN##*/}"
fi

# 2) device-side daemon -------------------------------------------------------
started=0
start_daemon() {
  echo "[..] starting eDBG --mcp --prefer uprobe on device (root, detached)"
  # --prefer uprobe is explicit on purpose. v2.3.0's --mcp already forces
  # ALL_UPROBE (main.go), but a later build might not; without uprobe preference
  # eDBG can arm a kernel-wide kprobe on perf_output_sample whose
  # bpf_send_signal(19) SIGSTOPs ANY process generating perf events (ColorOS
  # perf framework profiles shell activity) — every adb shell freezes at exit.
  adb_t shell "su -c 'nohup ${DEVICE_BIN} --mcp --prefer uprobe --mcp-port ${PORT} </dev/null >/data/local/tmp/edbg_mcp.log 2>&1 &'" \
    || echo "[warn] the start command failed or timed out; checking for the daemon anyway" >&2
  for _ in 1 2 3 4 5; do
    sleep 1
    pid="$(device_pid)"
    if [ -n "${pid}" ] && [ "${pid}" != none ]; then break; fi
  done
  if [ -n "${pid}" ] && [ "${pid}" != none ]; then
    started=1
    echo "[ok] eDBG daemon started on device (pid ${pid})"
  else
    echo "[FAIL] daemon did not start; device log:" >&2
    adb_t shell "su -c 'cat /data/local/tmp/edbg_mcp.log'" >&2 || true
    exit 1
  fi
}
find_daemon
if [ -n "${pid}" ]; then
  echo "[ok] eDBG daemon already running on device (${SERIAL}, pid ${pid})"
else
  start_daemon
fi

# 3) host-side adb forward ----------------------------------------------------
set_forward
echo "[ok] adb forward tcp:${PORT} -> tcp:${PORT} (${SERIAL})"

# 4) verify -------------------------------------------------------------------
# A daemon that was just started may need a moment before it listens.
probe_until() {   # probe_until TRIES
  probe
  for _ in $(seq 2 "$1"); do
    if [ "${HTTP_CODE}" = 200 ]; then break; fi
    sleep 1
    probe
  done
}
if [ "${started}" -eq 1 ]; then probe_until 9; else probe; fi
# No answer although our port is open on the phone: eDBG may be frozen. Any other
# HTTP code means something did answer, and a closed port means other flags.
if [ "${HTTP_CODE}" = 000 ] && [ "${started}" -eq 0 ] && [ -n "$(listeners)" ]; then
  probe_until 2
  if [ "${HTTP_CODE}" = 000 ]; then
    echo "[warn] eDBG (pid ${pid}) listens but does not answer; restarting it" >&2
    stop_daemon 1
    start_daemon
    probe_until 9
  fi
fi
if [ "${HTTP_CODE}" = "200" ]; then
  echo "[ok] MCP endpoint reachable at ${URL}"
  echo "     reconnect the client: /mcps to check, opencode reload (or restart) to retry"
else
  echo "[FAIL] ${URL} not reachable from host (HTTP ${HTTP_CODE})" >&2
  sed 's/^/       /' "${TMP}/curl.err" >&2
  if [ -n "${pid:-}" ]; then
    echo "       eDBG is running (pid ${pid}); if it is stuck or was started with other flags or another port, run:" >&2
    echo "       ${0##*/} restart --force" >&2
  fi
  exit 1
fi
