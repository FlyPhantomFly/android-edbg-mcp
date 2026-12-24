#!/usr/bin/env bash
# Tests for restore.sh, edbg-bridge-check.sh and install-units.sh. No phone or real adb is used:
# tests/bin/adb is a stub and tests/mock_mcp.py stands in for the MCP server.
#   tests/run.sh            run everything
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "${WORK}"' EXIT

echo "local build" >"${WORK}/build"
unset EDBG_STUCK_AFTER ANDROID_SERIAL EDBG_FORCE_PUSH EDBG_WAIT EDBG_LOCK_WAIT
export PATH="${HERE}/bin:${PATH}" EDBG_BIN="${WORK}/build" ADB_TIMEOUT=2

start_mock() {   # start_mock STATUS [TARGET] -> sets PORT
  local id="$1${2:-}"
  python3 "${HERE}/mock_mcp.py" "$1" "${WORK}/http.${id}" ${2:+"$2"} >"${WORK}/port.${id}" &
  for _ in $(seq 50); do [ -s "${WORK}/port.${id}" ] && break; sleep 0.1; done
  PORT="$(cat "${WORK}/port.${id}")"
  [ -n "${PORT}" ] || { echo "mock server did not start" >&2; exit 1; }
}
TOP="${WORK}"
start_mock 200; OK_PORT="${PORT}"
start_mock 200 idle; WATCH_PORT="${PORT}"   # only for the test that reads its log
start_mock 404; BAD_PORT="${PORT}"
start_mock 200 attached; BUSY_PORT="${PORT}"
start_mock 200 none; MUTE_PORT="${PORT}"
start_mock 200 stuck; STUCK_PORT="${PORT}"
start_mock 200 busy; SLOW_PORT="${PORT}"
start_mock 200 frozen; FROZEN_PORT="${PORT}"
export EDBG_PORT="${OK_PORT}"

n=0 failed=0
group() {   # group FUNCTION: run one group of tests in its own directory
  WORK="${WORK}/$1"
  # Run copies, so the lock is not shared with other groups or with a watchdog
  # using this checkout.
  mkdir -p "${WORK}/repo"
  cp "${HERE}/../restore.sh" "${HERE}/../edbg-bridge-check.sh" "${WORK}/repo/"
  "$1"
  echo "${n} ${failed}" >"${WORK}/result"
}
begin() {   # begin NAME MODE [fresh]: healthy device state, or an empty device
  NAME="$1"; export MODE="$2"; n=$((n + 1)); export ST="${WORK}/st.${n}"
  mkdir "${ST}"; : >"${ST}/log"; : >"${ST}/starts"; BAD=0
  if [ "${3:-}" != fresh ]; then cp "${EDBG_BIN}" "${ST}/bin"; touch "${ST}/pid"; fi
}
run() { OUT="$("$@" 2>&1)"; RC=$?; }
restore() { run "${WORK}/repo/restore.sh" "$@"; }
bad() { echo "    $*"; BAD=1; }
not_has() { case "${OUT}" in *"$1"*) bad "output has: $1" ;; esac; }
rc() { [ "${RC}" -eq "$1" ] || bad "exit ${RC}, expected $1"; }
has() { case "${OUT}" in *"$1"*) ;; *) bad "output lacks: $1" ;; esac; }
called() { grep -q -- "$1" "${ST}/log" || bad "adb was not called with: $1"; }
not_called() { ! grep -q -- "$1" "${ST}/log" || bad "adb was called with: $1"; }
starts() { [ "$(wc -l <"${ST}/starts")" -eq "$1" ] || bad "$(wc -l <"${ST}/starts") daemon starts, expected $1"; }
closed_session() {   # closed_session LOG: the first session opened there was also deleted
  local sid; sid="$(awk '$1=="SESSION"{print $2; exit}' "$1")"
  [ -n "${sid}" ] && grep -qx "DELETE ${sid}" "$1"
}
end() {
  if [ "${BAD}" -eq 0 ]; then echo "ok   ${NAME}"; else
    echo "FAIL ${NAME}"; printf '%s\n' "${OUT}" | sed 's/^/    | /'; failed=$((failed + 1)); fi
}

device_tests() {
begin "fresh phone: push, start, forward" normal fresh
restore; rc 0; called " push "; starts 1; called "forward tcp:"; has "MCP endpoint reachable"; end

begin "healthy phone: nothing pushed or started" normal
restore; rc 0; not_called " push "; starts 0; end

begin "differing device binary is kept" normal
echo other >"${ST}/bin"; restore; rc 0; not_called " push "; has "keeping the device copy"; end

begin "EDBG_FORCE_PUSH replaces it" normal
echo other >"${ST}/bin"; EDBG_FORCE_PUSH=1 restore; rc 0; called " push "
cmp -s "${EDBG_BIN}" "${ST}/bin" || bad "binary not replaced"
has "still uses the old build"; end

begin "a corrupted push leaves the old binary alone" push-corrupt
echo other >"${ST}/bin"; EDBG_FORCE_PUSH=1 restore; rc 1; has "does not match"
[ "$(cat "${ST}/bin")" = other ] || bad "binary was replaced"; end

}

selection_tests() {
begin "no phone: skip" none
restore; rc 0; has "[skip] no adb device"; end

begin "unauthorized phone is named" unauthorized
restore; rc 0; has "[skip]"; has "unauthorized"; end

begin "several devices: refuse" two
restore; rc 1; has "several adb devices"; has "emulator-5554"; not_called " shell "; end

begin "several devices: ANDROID_SERIAL picks one" two
ANDROID_SERIAL=phone1 restore; rc 0; called "\[phone1\] shell"; not_called "\[emulator"; end

begin "pinned phone absent: skip" two
ANDROID_SERIAL=gone restore; rc 0; has "ANDROID_SERIAL=gone"; not_called " shell "; end

}

adb_tests() {
begin "adb hang is a failure, not a missing phone" adb-hang
ADB_TIMEOUT=1 restore; rc 1; has "did not answer"; end

begin "broken adb is a failure and shows its error" adb-broken
restore; rc 1; has "cannot connect to daemon"; end

for v in abc 0 -5; do
  begin "ADB_TIMEOUT=${v} falls back to the default" normal
  ADB_TIMEOUT="${v}" restore; rc 0; has "ADB_TIMEOUT='${v}'"; has "MCP endpoint reachable"; end
done

begin "missing timeout command is a failure" normal
mkdir "${ST}/path"
for c in bash env dirname awk curl md5sum adb; do ln -s "$(command -v "$c")" "${ST}/path/$c"; done
PATH="${ST}/path" restore; rc 1; has "timeout not found"; end

}

hang_tests() {
begin "root denied: nothing pushed" no-root fresh
restore; rc 1; has "no root"; not_called " push "; end

begin "su hang: nothing pushed" su-hang fresh
restore; rc 1; has "no root"; not_called " push "; end

begin "checksum hang: nothing pushed" md5-hang fresh
restore; rc 1; has "could not read"; not_called " push "; end

begin "daemon does not start: device log shown" no-start fresh
restore; rc 1; has "device log here"; end


for c in up stop restart status; do
  begin "daemon check hang is not 'not running': ${c}" pid-hang
  ADB_TIMEOUT=1 restore "${c}"; rc 1; has "cannot tell whether eDBG is running"; starts 0; end
done
}

failure_tests() {
begin "forward hang is explained" forward-hang
ADB_TIMEOUT=1 restore; rc 1; has "adb forward failed"; end

begin "failed push is explained and leaves the old binary" push-fail
echo other >"${ST}/bin"; EDBG_FORCE_PUSH=1 restore; rc 1; has "push failed"
[ "$(cat "${ST}/bin")" = other ] || bad "binary was replaced"; end

begin "push hang is explained and leaves the old binary" push-hang
# Shorten only the 120 seconds that a push gets.
mkdir "${ST}/path"
# shellcheck disable=SC2016  # expanded by the stub, not here
printf '#!/bin/sh\n[ "$1" != 120 ] || { shift; set -- 1 "$@"; }\nexec %s "$@"\n' "$(command -v timeout)" >"${ST}/path/timeout"
chmod +x "${ST}/path/timeout"
echo other >"${ST}/bin"; PATH="${ST}/path:${PATH}" EDBG_FORCE_PUSH=1 restore; rc 1; has "push failed or timed out"
[ "$(cat "${ST}/bin")" = other ] || bad "binary was replaced"; end

begin "a corrupted push cleans up after itself" push-corrupt
EDBG_FORCE_PUSH=1; echo other >"${ST}/bin"; export EDBG_FORCE_PUSH; restore; unset EDBG_FORCE_PUSH
rc 1; [ ! -e "${ST}/bin.new" ] || bad "temporary file left on the phone"; end

begin "a daemon that listens late is waited for" normal fresh
# The port is free now; the mock takes it about two seconds after the run starts.
late="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
( sleep 3; exec python3 "${HERE}/mock_mcp.py" 200 "${ST}/http" idle "${late}" ) >/dev/null 2>&1 & late_pid=$!
EDBG_PORT="${late}" restore; rc 0; has "MCP endpoint reachable"; kill "${late_pid}" 2>/dev/null; end
}

lock_tests() {
begin "two runs at once start one daemon" normal fresh
"${WORK}/repo/restore.sh" >"${ST}/first" 2>&1 & first=$!
restore; rc 0; starts 1
wait "${first}" || bad "first run failed: $(cat "${ST}/first")"
end

begin "a busy lock times out with an error" normal fresh
( exec 9<"${WORK}/repo"; flock 9; touch "${ST}/locked"; exec sleep 4 ) & holder=$!
until [ -e "${ST}/locked" ]; do sleep 0.1; done
EDBG_LOCK_WAIT=1 restore; rc 1; has "did not finish"; starts 0; kill "${holder}" 2>/dev/null; end

begin "adb server started by a run does not keep the lock" server-start
"${WORK}/repo/restore.sh" >"${ST}/first" 2>&1
EDBG_LOCK_WAIT=1 restore; rc 0; kill "$(cat "${ST}/server")" 2>/dev/null; end

}

endpoint_tests() {
for p in abc 0 70000; do
  begin "EDBG_PORT=${p} is rejected" normal
  EDBG_PORT="${p}" restore; rc 1; has "EDBG_PORT must be"; not_called " shell "; end
done

begin "endpoint answers 404: failure" normal
EDBG_PORT="${BAD_PORT}" restore; rc 1; has "HTTP 404"; end

begin "watchdog: silent on 200, closes its session" normal
EDBG_PORT="${WATCH_PORT}" run "${WORK}/repo/edbg-bridge-check.sh"; rc 0
[ -z "${OUT}" ] || bad "expected no output"
closed_session "${TOP}/http.200idle" || bad "probe session not deleted"
[ -s "${ST}/log" ] && bad "adb was called"
end

begin "watchdog: 404 triggers a repair" normal
EDBG_PORT="${BAD_PORT}" run "${WORK}/repo/edbg-bridge-check.sh"; has "running restore.sh"; called "forward tcp:"; end

}

stuck_tests() {
begin "watchdog: blocked tools restart eDBG" normal
EDBG_STUCK_AFTER=1 EDBG_PORT="${STUCK_PORT}" run "${WORK}/repo/edbg-bridge-check.sh"; rc 0
has "blocked for 1s"; called pkill; starts 1
closed_session "${TOP}/http.200stuck" || bad "probe session not deleted"; end

begin "watchdog: a tool that is only busy is left alone" normal
EDBG_PORT="${SLOW_PORT}" run "${WORK}/repo/edbg-bridge-check.sh"; rc 0
[ -z "${OUT}" ] || bad "expected no output"
grep -q "tools/call" "${TOP}/http.200busy" || bad "status tool not called"
[ ! -s "${ST}/log" ] || bad "adb was called"; end

begin "watchdog: a bad EDBG_STUCK_AFTER falls back" normal
EDBG_STUCK_AFTER=0 run "${WORK}/repo/edbg-bridge-check.sh"; rc 0; has "using 200"; end

begin "nobody listens on our port: explained, not restarted" other-port
EDBG_PORT=1 restore; rc 1; has "other flags or another port"; not_called pkill; starts 0; end
}

frozen_tests() {
begin "a daemon that listens but never answers is restarted" normal
EDBG_PORT="${FROZEN_PORT}" restore; rc 0; has "listens but does not answer"; called pkill; starts 1
has "MCP endpoint reachable"; end
}

command_tests() {
begin "status: idle, loopback; changes nothing" normal
touch "${ST}/forward"; restore status; rc 0
has "running, pid 42"; has "phone loopback only"; has "forward:  tcp:"; has "session:  idle"
has "eDBG --mcp --prefer uprobe"
not_called "forward tcp:"; not_called pkill; starts 0; end

begin "status: warns when exposed, names the target" exposed
EDBG_PORT="${BUSY_PORT}" restore status; has "every phone interface"; has "forward:  missing"
has "attached to com.example.app / libx.so, stopped: true"; end

begin "status: daemon and endpoint down" normal fresh
EDBG_PORT=1 restore status; rc 1; has "not running"; has "HTTP 000"; starts 0; end

begin "status: no phone is an error" none
restore status; rc 1; has "[skip]"; end

begin "restart: stops, then starts" normal
restore restart; rc 0; called pkill; starts 1; has "MCP endpoint reachable"; end

begin "restart with EDBG_FORCE_PUSH deploys the build" normal
echo other >"${ST}/bin"; EDBG_FORCE_PUSH=1 restore restart; rc 0; starts 1
cmp -s "${EDBG_BIN}" "${ST}/bin" || bad "binary not replaced"; not_has "old build"; end

for c in restart stop; do
  begin "${c}: refused while a client is attached" normal
  EDBG_PORT="${BUSY_PORT}" restore "${c}"; rc 1; has "attached to com.example.app"; not_called pkill; end

  begin "${c}: refused when the session is unknown" normal
  EDBG_PORT="${MUTE_PORT}" restore "${c}"; rc 1; has "cannot tell"; not_called pkill; end
done

begin "stop --force overrides an attached client" normal
touch "${ST}/forward"; EDBG_PORT="${BUSY_PORT}" restore stop --force; rc 0; called pkill; starts 0
[ ! -e "${ST}/forward" ] || bad "forward still there"; end

begin "stop when nothing runs" normal fresh
restore stop; rc 0; has "was not running"; not_called " push "; starts 0; end

begin "unknown arguments are rejected" normal
restore bogus; rc 2; restore status extra; rc 2; restore stop --now; rc 2
[ ! -s "${ST}/log" ] || bad "adb was called"; end
}

slow_stop_tests() {
begin "a daemon that will not stop is a failure" wont-stop
restore restart; rc 1; has "still running (pid 42)"; not_called "pkill -KILL"; starts 0; end
}

kill_tests() {
begin "restart --force kills a daemon that ignores SIGTERM" wont-stop
restore restart --force; rc 0; called "pkill -KILL"; starts 1; has "unfreeze.sh"; end
}

wont_die_tests() {
begin "a daemon that survives SIGKILL is a failure" wont-die
restore restart --force; rc 1; has "still running (pid 42)"; starts 0; end
}

unit_tests() {
repo="${WORK}/my repo"   # a path with a space
mkdir "${repo}"; cp -R "${HERE}/../install-units.sh" "${HERE}/../systemd" "${repo}/"
# Stub systemctl: only record the calls.
mkdir "${WORK}/bin"
# shellcheck disable=SC2016  # expanded by the stub, not here
printf '#!/bin/sh\necho "$*" >>"$ST/systemctl"\n' >"${WORK}/bin/systemctl"
chmod +x "${WORK}/bin/systemctl"; PATH="${WORK}/bin:${PATH}"
unset EDBG_PORT
units() { XDG_CONFIG_HOME="${ST}/config" run "${repo}/install-units.sh" "$@"; D="${ST}/config/systemd/user"; }

begin "units: fresh install" normal
ANDROID_SERIAL=phone1 units; rc 0
grep -qF "ExecStart=\"${repo}/restore.sh\"" "${D}/edbg-mcp-restore.service" || bad "wrong ExecStart"
for u in restore watch; do
  grep -qx "Environment=ANDROID_SERIAL=phone1" "${D}/edbg-mcp-${u}.service.d/local.conf" || bad "${u}: no serial"
done
# Otherwise systemd kills an adb server started by the unit, and every forward with it.
for u in restore watch; do
  grep -qx "KillMode=process" "${D}/edbg-mcp-${u}.service" || bad "${u}: adb server would be killed"
done
grep -q "enable edbg-mcp-watch.timer" "${ST}/systemctl" || bad "timer not enabled"
if command -v systemd-analyze >/dev/null; then
  touch "${repo}/restore.sh" "${repo}/edbg-bridge-check.sh"; chmod +x "${repo}"/*.sh
  v="$(systemd-analyze --user verify "${D}"/*.service "${D}"/*.timer 2>&1 | grep edbg-mcp)" && bad "verify: ${v}"
fi
units; rc 0; not_has "wrote"; end

begin "units: settings in old hand-edited copies are kept" normal
mkdir -p "${ST}/config/systemd/user"
printf '[Service]\nEnvironment=ANDROID_SERIAL=old1\nEnvironment=EDBG_PORT=1234\nEnvironment=ADB_TIMEOUT=60\n' \
  >"${ST}/config/systemd/user/edbg-mcp-watch.service"
units; rc 0
grep -qx "Environment=ANDROID_SERIAL=old1" "${D}/edbg-mcp-restore.service.d/local.conf" || bad "serial lost"
grep -qx "Environment=EDBG_PORT=1234" "${D}/edbg-mcp-watch.service.d/local.conf" || bad "port lost"
grep -q old1 "${D}/edbg-mcp-watch.service.bak" || bad "no backup"
has "not carried over: Environment=ADB_TIMEOUT=60"; end

begin "units: a bad port is rejected before writing" normal
EDBG_PORT=70000 units; rc 1; has "EDBG_PORT must be"; [ ! -e "${D}" ] || bad "files written"; end

begin "units: --dry-run writes nothing" normal
units --dry-run; rc 0; has "would write"; [ ! -e "${D}" ] || bad "files written"
[ ! -e "${ST}/systemctl" ] || bad "systemctl was called"; end
}

# The groups share nothing but the mock servers, so they run side by side.
GROUPS_ALL="device_tests selection_tests adb_tests hang_tests failure_tests lock_tests endpoint_tests command_tests slow_stop_tests kill_tests wont_die_tests stuck_tests frozen_tests unit_tests"
pids=()
for g in ${GROUPS_ALL}; do
  ( trap - EXIT; group "$g" ) >"${TOP}/$g.out" 2>&1 &
  pids+=("$!")
done
wait "${pids[@]}"
for g in ${GROUPS_ALL}; do
  cat "${TOP}/$g.out"
  read -r a b <"${TOP}/$g/result" || { echo "FAIL $g did not finish"; a=1 b=1; }
  n=$((n + a)); failed=$((failed + b))
done
echo "${n} tests, ${failed} failed"
[ "${failed}" -eq 0 ]
