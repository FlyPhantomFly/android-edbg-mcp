---
name: edbg-bridge-ops
description: Bring up, repair, or drive the eDBG MCP bridge in this repo. Use when the MCP endpoint is down or returns ECONNREFUSED, when adb shell hangs at exit, when the daemon or adb forward needs checking, or when a debug session must go through attach/break/run/continue correctly.
---

# eDBG bridge operations

The repo runs eDBG's MCP server on an Android phone and exposes it to the
host through `adb forward`. The phone side needs root. `restore.sh` talks to
adb's default device, so keep a single phone attached; when using adb by hand
in an environment with several devices, pass `-s <serial>`.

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

- `[skip] no adb device attached` means the phone is unplugged or
  `unauthorized`; fix adb first.
- A failure on the daemon line prints `/data/local/tmp/edbg_mcp.log`.
- A failure on the endpoint line with a daemon still running usually means a
  stale daemon on the wrong port or started without `--mcp`. Stop it with
  `adb shell "su -c 'pkill eDBG'"`, then re-run.

Knobs: `EDBG_BIN` selects another local build, `EDBG_FORCE_PUSH=1` replaces a
differing device copy, `EDBG_PORT` changes the MCP port, and `EDBG_WAIT`
waits for a device to appear.

`restore.sh` deliberately leaves an already-running daemon alone. Do not treat
it as a restart command while a debug session is live.

## When adb shell hangs at exit

That is the eBPF SIGSTOP bug: when a breakpoint falls back to a hardware/perf
breakpoint, eDBG attaches a kernel-wide kprobe on `perf_output_sample` and its
handler calls `bpf_send_signal(19)` without a process filter. Output still
arrives, but the shell never closes.

```bash
adb push unfreeze.sh /data/local/tmp/
adb shell "su -c 'sh /data/local/tmp/unfreeze.sh'"
adb shell "su -c 'pkill eDBG'"
./restore.sh
```

`su` is required; a shell user cannot signal system or app processes. The
daemon that `restore.sh` starts uses `--prefer uprobe`, which attaches only to
the target library and avoids the kernel-wide kprobe. v2.3.0's `--mcp` already
selects uprobe; the explicit flag keeps older builds out of `PREFER_PERF` too.

## Drive the MCP server

Workflow:

1. `status` — confirm connectivity and inspect state.
2. `attach` with `package` and `library` — selects the target, does not launch
   the app. Call it again to switch targets.
3. `break` — virtual offset, absolute address, or `lib.so+0xOFFSET`. It maps
   to `vbreak`.
4. `run` — needs at least one enabled breakpoint; launches the app with
   `am start` and waits for the first hit.
5. `continue` — only after the first `run`; waits for the next hit.

After a timeout the target may still be running under eDBG. Do not call `run`
again; use `wait_stop` to keep waiting, or `cancel_run` to stop waiting and
return to attach standby with the target and breakpoints intact.

`quit` requires an attach and clears the context; it does not stop the server.
Stopped-only tools (`info_register`, `info_thread`, `examine`, `list`,
`backtrace`, `thread`, `set_symbol`, `write_memory`, `dump`) work only after a
breakpoint hit. Every wait is capped at 90000 ms server-side.

## Verify quickly

```bash
adb -s f982678d shell "su -c 'pidof eDBG'"
adb -s f982678d shell "su -c 'tr \"\\0\" \" \" < /proc/<pid>/cmdline; echo'"
```

The command line must contain `--mcp --prefer uprobe`. A healthy endpoint
answers HTTP 200 to an MCP `initialize` POST; `edbg-bridge-check.sh` does that
probe.

## Guardrails

- The MCP server has no authentication and binds `0.0.0.0` on the phone's MCP
  port (19810 by default). Keep the device on a trusted network, or block
  inbound traffic on that port. The adb forward only protects the host side.
- Do not run `pkill eDBG` during a live session unless the daemon is actually
  wedged.
- Do not call `quit` just to test connectivity; it clears the shared attach
  state for other clients.
- Record root/SELinux state and the binary hash when reporting a failure.
