# Changelog

## 1.3.5 - 2026-12-24

To replace the build on the phone: `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

### Fixed

- A thread that hits a breakpoint stops right there. When several threads hit breakpoints at
  the same moment, one could run on before it stopped. eDBG then reported a place the thread
  had already left, and missed the breakpoints it passed. This also explains the missed stops
  that 1.3.4 described as a limit of thread filters.

### Changed

- The phone binary is now `bin/eDBG_v2.3.0-local7`. Update `EDBG_BIN` if you set it to
  the old path.

## 1.3.4 - 2026-12-24

Documentation only. The scripts and the phone binary have not changed.

### Added

- [Advanced walkthrough](docs/advanced-walkthrough.md): find a function without a name, read
  a structure, catch a return value, change memory and trace calls from a script.
- `examples/walkthrough/`: the small app and the tracing script that the walkthrough uses.

### Changed

- The guides now say that the instruction at a breakpoint has already run when the app
  stops, so a memory change affects only the instructions after it.
- The guides now say to keep the screen on and the app in front. Android suspends background
  apps, and then no breakpoint is reached.
- Thread filters: what survives a restart, and that a stop can occasionally be missed.
- The note on OpenCode's older configuration format was checked again with v2.6.7.

## 1.3.3 - 2026-12-23

To replace the build on the phone: `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

### Fixed

- `list` shows the virtual offset of a branch target when the library is inside the APK.
  It showed the file offset, which `break` refuses or takes for another place. The
  interactive command line had the same problem next to register values.
- `TBZ` and `TBNZ` instructions are readable in `list`. Their text was garbled.
- Calls to imported functions show the function's name in `list`. It was missing for
  libraries whose virtual and file offsets differ. On the interactive command line, names
  could also appear on the wrong function.
- Addresses in every part of a library inside the APK get the right offset. Constants, for
  example, could get one that belongs to another part of the library.

### Changed

- The phone binary is now `bin/eDBG_v2.3.0-local6`. Update `EDBG_BIN` if you set it to
  the old path.

## 1.3.2 - 2026-12-23

To replace the build on the phone: `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

### Fixed

- eDBG no longer mixes up apps whose names start the same way. While
  `com.example.app.beta` was running, `attach` and `run` could fail for `com.example.app`.
- `examine`, `list`, `dump`, `write_memory` and `set_symbol` accept library offsets. They
  could fail, or read the start of the library without an error.
- eDBG keeps the libraries it copies out of an APK in `/data/local/tmp/edbg-libs/`. It
  used to write them to `/data/local/tmp/`, over any file of the same name.

### Changed

- The phone binary is now `bin/eDBG_v2.3.0-local4`. Update `EDBG_BIN` if you set it to
  the old path.

## 1.3.1 - 2026-12-23

To replace the build on the phone: `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

### Fixed

- eDBG no longer reports wrong offsets, or leaves out the breakpoint number, after an
  app restart. It kept using library addresses from the earlier run. Names given with
  `set_symbol` now also end with the app process they were set in.

### Changed

- The phone binary is now `bin/eDBG_v2.3.0-local3`. Update `EDBG_BIN` if you set it to
  the old path.

### Added

- Beginner guides in `docs/`: getting started, a first debugging session, and how it works.

## 1.3.0 - 2026-12-22

Run `./install-units.sh` to update the systemd units.

### Added

- The watchdog restarts an eDBG that answers but whose tools have been blocked for
  200 seconds (`EDBG_STUCK_AFTER`), and one that is frozen. Normal waits are left alone.

### Fixed

- `restart --force` and `stop --force` kill an eDBG that ignores SIGTERM. They used to
  give up.

## 1.2.1 - 2026-12-22

To replace the build on the phone: `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

### Fixed

- eDBG no longer exits after `cancel_run` or `quit` when several threads hit a
  breakpoint at the same time. The 1.2.0 build does.

### Changed

- The phone binary is built with Go 1.27.5 instead of 1.24.4, which had known
  vulnerabilities, and is now `bin/eDBG_v2.3.0-local2`. Update `EDBG_BIN` if you set
  it to the old path.
- `build.sh` downloads the Go version it needs, so any Go from 1.21 on works.

## 1.2.0 - 2026-12-22

### Security

- The bundled binary listens on the phone's loopback only. It used to be
  reachable, without authentication and as root, on every IPv4 and IPv6 address.
  To replace the old build: `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

### Fixed

- `cancel_run` or `quit` while stopped at a breakpoint no longer leaves eDBG unable to
  report later hits. Upstream's v2.3.0 needs a restart after that.
- The systemd units no longer kill an adb server they started, which dropped every
  adb forward on the host.
- A phone that stops answering is not mistaken for one without a running daemon.
  `stop` could report success, and a repair could start a second daemon.
- A daemon that was just started gets a few seconds to begin listening.
- Failed pushes and forwards say what went wrong.
- `restore.sh` reports a broken or hung adb as a failure. It used to print
  `[skip] no adb device attached` and exit 0, so the watchdog looked healthy.
- An invalid `ADB_TIMEOUT` falls back to 20 seconds, and a missing `timeout`
  command is an error. Both looked like a missing phone since v1.1.0.
- Runs of `restore.sh` take turns, so two at once no longer start two daemons.
- A push is checked before it replaces the phone's binary, and the installed file
  belongs to root.

### Added

- `restore.sh status`, `restart` and `stop`.
- `install-units.sh`, which keeps the serial and port when units are updated.
- `build.sh` and `patches/`: a reproducible build of the phone binary.
- Script tests, run in CI together with ShellCheck.

### Changed

- The bundled binary refuses breakpoints in shared system libraries. The probe
  stops every process that reaches the address, so one in `libc.so` froze a whole
  phone.
- The bundled binary is `bin/eDBG_v2.3.0-local1`, built with `build.sh`. It replaces
  `bin/eDBG_v2.3.0`.
- The README is shorter; details are only in `usage.md`.

## 1.1.1 - 2026-12-21

See the [release notes](https://github.com/FlyPhantomFly/android-edbg-mcp/releases/tag/v1.1.1),
which cover everything since 1.0.0.

## 1.0.0

First release.
