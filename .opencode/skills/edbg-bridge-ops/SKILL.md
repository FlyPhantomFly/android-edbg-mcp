---
name: edbg-bridge-ops
description: Bring up, check, or repair the eDBG MCP bridge in this repo. Use when the MCP endpoint is down or returns ECONNREFUSED, when restore.sh reports several devices, when adb shell hangs at exit, when the daemon, adb forward or systemd watchdog needs checking, or when deploying another eDBG build. For setting breakpoints and inspecting an app, use edbg-debug-session.
---

# eDBG bridge operations

The repo runs eDBG's MCP server on an Android phone and exposes it to the
host through `adb forward`. The phone side needs root.

Run `adb devices` first. If more than one entry is listed (an emulator counts),
`export ANDROID_SERIAL=<serial>` before anything below: adb reads it, so it
applies to the scripts and to manual `adb` commands.

Read the repo's `usage.md` for the full tool tables. This skill is the
short-path playbook.

## Bring it up or repair it

Run:

```bash
./restore.sh
```

It pushes the binary only if the device copy is missing, starts the daemon
with `--mcp --prefer uprobe`, sets `adb forward tcp:19810 tcp:19810`, and
requires HTTP 200 from an MCP initialize.

- `[skip] no adb device attached` means the phone is unplugged, `unauthorized`,
  or not the one named in `ANDROID_SERIAL`; fix adb first.
- `'adb devices' failed` or `did not answer` means adb is broken, not that the
  phone is missing. `adb kill-server` usually fixes it but drops every forward,
  so ask first if other tools are using adb.
- `several adb devices attached` lists the serials; pick one with
  `ANDROID_SERIAL`.
- `cannot tell whether eDBG is running` means the phone stopped answering, not that
  the daemon is down.
- `no root` means `su` was denied or adb hung. Nothing has been changed yet.
- A failure on the daemon line prints `/data/local/tmp/edbg_mcp.log`.
- A failure on the endpoint line with a daemon still running usually means a
  stale daemon on the wrong port or started without `--mcp`. Use
  `./restore.sh restart --force`.

`./restore.sh status` shows all of this without changing anything. Start there.
`restart` and `stop` refuse while a client is attached; do not add `--force`
unless the user agrees or the daemon is wedged.

To deploy another build, run `EDBG_FORCE_PUSH=1 ./restore.sh restart`. Without
`restart` the file is replaced but the old process keeps running.

Knobs: `EDBG_BIN` selects another local build, `EDBG_FORCE_PUSH=1` replaces a
differing device copy, `EDBG_PORT` changes the MCP port, `EDBG_WAIT`
waits for a device to appear, and `ADB_TIMEOUT` bounds each adb call.

`restore.sh` deliberately leaves an already-running daemon alone. Do not treat
it as a restart command while a debug session is live.

## When adb shell hangs at exit

That is the eBPF SIGSTOP bug: when a breakpoint falls back to a hardware/perf
breakpoint, eDBG attaches a kernel-wide kprobe on `perf_output_sample` and its
handler calls `bpf_send_signal(19)` without a process filter. Output still
arrives, but the shell never closes.

Stop eDBG first, or processes freeze again as soon as they are resumed:

```bash
./restore.sh stop --force
adb push unfreeze.sh /data/local/tmp/
adb shell "su -c 'sh /data/local/tmp/unfreeze.sh'"
./restore.sh
```

`unfreeze.sh` resumes every stopped process, including an app held at a
breakpoint, so never run it during a live session.

`su` is required; a shell user cannot signal system or app processes. The
v2.3.0 MCP server never uses hardware breakpoints, so look for an interactive
`eDBG` started without `--prefer uprobe`.

## Verify quickly

```bash
./restore.sh status
```

The command line must contain `--mcp --prefer uprobe`. A healthy endpoint
answers HTTP 200 to an MCP `initialize` POST; `edbg-bridge-check.sh` does that
probe, and runs `restore.sh` if it fails. It then calls the `status` tool, which
waits behind a running `run` or `wait_stop`, so it can take 90 seconds. After 200
seconds without an answer it restarts eDBG, which ends the session.

Watchdog state:

```bash
systemctl --user list-timers edbg-mcp-watch.timer
journalctl --user -u edbg-mcp-watch.service -n 30 --no-pager
./install-units.sh --dry-run
```

Installed units are copies. `./install-units.sh` updates them and keeps the
serial and port. `activating` is normal while a tool call is waiting; for more than
7 minutes it means the installed copy predates `TimeoutStartSec`: stop it and update
it.

## Guardrails

- The MCP server has no authentication. The build in `bin/` listens on the phone's
  loopback only; others listen on every address. If `./restore.sh status` says
  "every phone interface", tell the user and offer to deploy the bundled build.
  Ask before changing firewall rules on the device.
- Do not run `pkill eDBG` directly; `./restore.sh stop` checks for a live session.
- Do not call `quit` just to test connectivity; it clears the shared attach
  state for other clients.
- Record root/SELinux state and the binary hash when reporting a failure.
