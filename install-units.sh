#!/usr/bin/env bash
# install-units.sh — install or update the systemd user units for this checkout.
#
#   ANDROID_SERIAL=<serial> EDBG_PORT=<port> ./install-units.sh [--dry-run]
#
# The units run the scripts from wherever this repo is cloned. The serial and
# port go into a drop-in (<unit>.d/local.conf), so updating the units later does
# not lose them. When a variable is not given, the value already installed is
# kept. Replaced unit files that differ are saved as <unit>.bak.
set -euo pipefail

DRY=0
case "${1:-}" in
  '') ;;
  --dry-run) DRY=1 ;;
  *) echo "usage: ${0##*/} [--dry-run]" >&2; exit 2 ;;
esac

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user"
SERVICES="edbg-mcp-restore.service edbg-mcp-watch.service"

# Last value of an Environment= setting in the installed unit or its drop-in.
installed() {   # installed VARIABLE
  local s
  for s in ${SERVICES}; do
    cat "${DEST}/${s}" "${DEST}/${s}.d/local.conf" 2>/dev/null || true
  done | sed -n "s/^Environment=\"\{0,1\}$1=\([^\"]*\)\"\{0,1\}\$/\1/p" | tail -n 1
}
serial="${ANDROID_SERIAL:-$(installed ANDROID_SERIAL)}"
port="${EDBG_PORT:-$(installed EDBG_PORT)}"
case "${serial}" in *[!A-Za-z0-9._:-]*) echo "[FAIL] unexpected characters in ANDROID_SERIAL" >&2; exit 1 ;; esac
case "${port}" in
  '') ;;
  *[!0-9]*|0*|??????*) echo "[FAIL] EDBG_PORT must be between 1 and 65535, got ${port}" >&2; exit 1 ;;
  *) [ "${port}" -le 65535 ] || { echo "[FAIL] EDBG_PORT must be between 1 and 65535, got ${port}" >&2; exit 1; } ;;
esac
if [ "${DRY}" -eq 0 ] && ! command -v systemctl >/dev/null 2>&1; then
  echo "[FAIL] systemctl not found; these units need systemd" >&2; exit 1
fi
case "${REPO_DIR}" in *[\"\\\$]*) echo "[FAIL] the repo path contains a quote, backslash or dollar sign" >&2; exit 1 ;; esac

NEW="$(mktemp -d)"
trap 'rm -rf "${NEW}"' EXIT
unit_path="${REPO_DIR//%/%%}"   # % starts a specifier in unit files
for s in ${SERVICES}; do
  while IFS= read -r line; do
    case "${line}" in
      ExecStart=*) printf 'ExecStart="%s/%s"\n' "${unit_path}" "${line##*/}" ;;
      '# Assumes the repo is cloned'*) ;;
      *) printf '%s\n' "${line}" ;;
    esac
  done <"${REPO_DIR}/systemd/${s}" >"${NEW}/${s}"
  mkdir "${NEW}/${s}.d"
  {
    echo "# Written by install-units.sh"
    echo "[Service]"
    if [ -n "${serial}" ]; then echo "Environment=ANDROID_SERIAL=${serial}"; fi
    if [ -n "${port}" ]; then echo "Environment=EDBG_PORT=${port}"; fi
  } >"${NEW}/${s}.d/local.conf"
done
cp "${REPO_DIR}/systemd/edbg-mcp-watch.timer" "${NEW}/"

echo "repo:   ${REPO_DIR}"
echo "serial: ${serial:-(none: any single device)}"
echo "port:   ${port:-(default)}"
# Settings someone added to a unit file by hand would vanish with the update.
for s in ${SERVICES}; do
  { grep '^Environment=' "${DEST}/${s}" 2>/dev/null || true; } \
    | grep -vE '^Environment="?(ANDROID_SERIAL|EDBG_PORT|EDBG_WAIT)=' \
    | sed "s/^/[warn] ${s}: not carried over: /" || true
done
(cd "${NEW}" && find . -type f | sed 's|^\./||' | sort) | while IFS= read -r f; do
  if cmp -s "${NEW}/${f}" "${DEST}/${f}"; then echo "[ok] ${f} is current"; continue; fi
  if [ "${DRY}" -eq 1 ]; then
    echo "[dry-run] would write ${DEST}/${f}"
    diff -u "${DEST}/${f}" "${NEW}/${f}" 2>/dev/null || true
    continue
  fi
  mkdir -p "$(dirname "${DEST}/${f}")"
  if [ -e "${DEST}/${f}" ]; then cp -p "${DEST}/${f}" "${DEST}/${f}.bak"; fi
  cp "${NEW}/${f}" "${DEST}/${f}"
  echo "[ok] wrote ${DEST}/${f}"
done
[ "${DRY}" -eq 0 ] || exit 0

systemctl --user daemon-reload
systemctl --user enable edbg-mcp-restore.service
systemctl --user enable edbg-mcp-watch.timer
systemctl --user restart edbg-mcp-watch.timer
echo "[ok] units enabled; the watchdog runs every 2 minutes"
