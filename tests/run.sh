#!/usr/bin/env bash
# Tests for restore.sh and edbg-bridge-check.sh. No phone or real adb is used:
# tests/bin/adb is a stub and tests/mock_mcp.py stands in for the MCP server.
#   tests/run.sh            run everything
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "${WORK}"' EXIT

echo "local build" >"${WORK}/build"
unset ANDROID_SERIAL EDBG_FORCE_PUSH EDBG_WAIT EDBG_LOCK_WAIT
export PATH="${HERE}/bin:${PATH}" EDBG_BIN="${WORK}/build" ADB_TIMEOUT=2

start_mock() {   # start_mock STATUS -> sets PORT
  python3 "${HERE}/mock_mcp.py" "$1" "${WORK}/http.$1" >"${WORK}/port.$1" &
  for _ in $(seq 50); do [ -s "${WORK}/port.$1" ] && break; sleep 0.1; done
  PORT="$(cat "${WORK}/port.$1")"
  [ -n "${PORT}" ] || { echo "mock server did not start" >&2; exit 1; }
}
TOP="${WORK}"
start_mock 200; OK_PORT="${PORT}"
start_mock 404; BAD_PORT="${PORT}"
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
restore() { run "${WORK}/repo/restore.sh"; }
bad() { echo "    $*"; BAD=1; }
rc() { [ "${RC}" -eq "$1" ] || bad "exit ${RC}, expected $1"; }
has() { case "${OUT}" in *"$1"*) ;; *) bad "output lacks: $1" ;; esac; }
called() { grep -q -- "$1" "${ST}/log" || bad "adb was not called with: $1"; }
not_called() { ! grep -q -- "$1" "${ST}/log" || bad "adb was called with: $1"; }
starts() { [ "$(wc -l <"${ST}/starts")" -eq "$1" ] || bad "$(wc -l <"${ST}/starts") daemon starts, expected $1"; }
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
echo other >"${ST}/bin"; EDBG_FORCE_PUSH=1 restore; rc 0; called " push "; end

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
: >"${TOP}/http.200"; run "${WORK}/repo/edbg-bridge-check.sh"; rc 0
[ -z "${OUT}" ] || bad "expected no output"
grep -q "DELETE abc" "${TOP}/http.200" || bad "probe session not deleted"
[ -s "${ST}/log" ] && bad "adb was called"
end

begin "watchdog: 404 triggers a repair" normal
EDBG_PORT="${BAD_PORT}" run "${WORK}/repo/edbg-bridge-check.sh"; has "running restore.sh"; called "forward tcp:"; end

}

# The groups share nothing but the mock servers, so they run side by side.
GROUPS_ALL="device_tests selection_tests adb_tests hang_tests lock_tests endpoint_tests"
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
