# Changelog

## Unreleased

### Security

- The bundled binary listens on the phone's loopback only. It used to be
  reachable, without authentication and as root, on every IPv4 and IPv6 address.
  To replace the old build: `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

### Fixed

- `restore.sh` reports a broken or hung adb as a failure. It used to print
  `[skip] no adb device attached` and exit 0, so the watchdog looked healthy.
- An invalid `ADB_TIMEOUT` falls back to 20 seconds, and a missing `timeout`
  command is an error. Both looked like a missing phone since v1.1.0.
- Runs of `restore.sh` take turns, so two at once no longer start two daemons.
- A push is checked before it replaces the phone's binary, and the installed file
  belongs to root.

### Documentation

- Warn that a breakpoint in a shared system library freezes the whole phone.

### Added

- `restore.sh status`, `restart` and `stop`.
- `install-units.sh`, which keeps the serial and port when units are updated.
- `build.sh` and `patches/`: a reproducible build of the phone binary.
- Script tests, run in CI together with ShellCheck.

### Changed

- The bundled binary is `bin/eDBG_v2.3.0-local1`, built with `build.sh`. It replaces
  `bin/eDBG_v2.3.0`.
- The README is shorter; details are only in `usage.md`.

## 1.1.1 - 2026-12-21

See the [release notes](https://github.com/FlyPhantomFly/android-edbg-mcp/releases/tag/v1.1.1),
which cover everything since 1.0.0.

## 1.0.0

First release.
