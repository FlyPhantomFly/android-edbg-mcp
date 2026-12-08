# Usage

## Bringing the bridge up

After a reboot, a phone reconnect, an adb restart, or an unexplained
`ECONNREFUSED`:

```bash
./restore.sh
```

It is idempotent and does four things, in order:

1. pushes the local eDBG build when `/data/local/tmp/eDBG` is missing. A
   differing device copy is kept unless `EDBG_FORCE_PUSH=1` is set.
2. starts `eDBG --mcp --prefer uprobe` when no eDBG process is running.
3. sets `adb forward tcp:19810 tcp:19810`.
4. POSTs an MCP `initialize` and requires HTTP 200.

The scripts use adb's default device, so keep one phone attached; they do not
take a serial argument.

Reading the output:

- `[skip] no adb device attached` — the phone is not plugged in, or
  `adb devices` shows it as `unauthorized`. Fix that and re-run.
- `[ok] eDBG binary ...`, `[ok] eDBG daemon ...`, `[ok] adb forward ...` —
  the three pieces being checked or repaired.
- `[ok] MCP endpoint reachable` — the final check; a JSON-RPC initialize got
  a 200 through the whole chain.

If the daemon line fails, the script prints the on-device log
(`/data/local/tmp/edbg_mcp.log`), which is where the real error lives.

To probe the endpoint without changing anything:

```bash
curl -s -m 5 -X POST -H 'Content-Type: application/json' -H 'Accept: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"check","version":"0"}}}' \
  http://127.0.0.1:19810/mcp
```

HTTP 200 with a JSON-RPC response means the endpoint is alive. `adb forward
--list` shows the current forwards.

## Talking to the debugger

The server starts idle. It installs no startup breakpoint and does not launch
anything by itself. Call `status` first, then `attach`. Before `attach`, every
other tool refuses with a `requires_attach` message and a suggestion instead
of executing.

Always available:

| Tool | What it does |
|---|---|
| `status` | Connectivity, attach state, run state, next-step suggestion |
| `attach` | Select the target `package` + `library`; does not launch the app. Re-attach to switch targets |

After `attach` (some tools also depend on the run state):

| Tool | What it does |
|---|---|
| `break` | Set a breakpoint: virtual offset, absolute address, or `lib.so+0xOFFSET`; maps to `vbreak` internally |
| `info_break` | List breakpoints |
| `enable_breakpoint` / `disable_breakpoint` / `delete_breakpoint` | Manage breakpoints by id |
| `info_file` | Info about the target library file |
| `run` | Enter the waiting state (an implicit `continue`), launch the attached app with `am start`, then wait for the first hit. Refuses to run without at least one enabled breakpoint |
| `continue` | Resume and block until the next hit. Not available before the first `run` |
| `wait_stop` | Keep waiting on the current run without sending another `continue`; use it after a `run`/`continue` timeout |
| `cancel_run` | Cancel the pending wait, stop the probes, stay attached with breakpoints intact |
| `quit` | Clear the debug context and return to idle; can be called anytime after `attach`; does not stop the server |

Only while stopped at a breakpoint hit:

| Tool | What it does |
|---|---|
| `examine` | Read memory (length expression, or `ptr`/`str`/`int`) |
| `dump` | Dump memory to a file |
| `list` | Disassemble at the current or a given address |
| `backtrace` | Call stack (`unwind` or `fp` mode) |
| `info_register` / `info_thread` | Registers, threads |
| `set_symbol` | Name an address |
| `write_memory` | Write hex bytes into memory |
| `thread` | Thread filters (`list`/`add`/`name`/`del`/`all`) |

Every wait (`run`, `continue`, `wait_stop`) is capped at 90000 ms on the
server; `timeout_ms` is both the default and the maximum. A client with a
shorter per-tool timeout can still cut the call off, so raise it if needed.
The authoritative workflow text is the `edbg://guide/mcp` resource.

In v2.3.0, `--mcp` sets `prefer = "uprobe"` in `main.go` before the preference
is applied, so upstream's README is correct for that tag. `restore.sh` still
passes `--prefer uprobe` explicitly, so the bridge does not depend on that
code path or on which build is deployed. Without uprobe preference the daemon
can arm a kernel-wide kprobe that stops unrelated processes; see
[The SIGSTOP bug](#the-sigstop-bug).

To use another port, set `EDBG_PORT` for both `restore.sh` and the watchdog.
`restore.sh` starts a fresh daemon with `--mcp-port "$EDBG_PORT"` (`19810` by
default). A daemon that is already running keeps its old port, so stop it
first (`adb shell "su -c 'pkill eDBG'"`, then wait until `pidof eDBG` prints
nothing) if you change the setting. For the systemd units, add
`Environment=EDBG_PORT=<port>` to both service files as well.

## Client configuration

OpenCode V2, either from the CLI:

```bash
opencode mcp add edbg --global --url http://127.0.0.1:19810/mcp
```

or by hand in `~/.config/opencode/opencode.json`:

```json
{
  "mcp": {
    "servers": {
      "edbg": {
        "type": "remote",
        "url": "http://127.0.0.1:19810/mcp"
      }
    }
  }
}
```

Run `/mcps` to check the connection. After a config change, `opencode reload`
forces a refresh.

For other clients, the upstream installer writes each client's native format
(JSON or TOML; Codex lands in `~/.codex/config.toml`). The copy in `bin/` is
the Linux aarch64 build: on an x86-64 host it runs when aarch64 binfmt
emulation is registered (it is on this host), and fails with `Exec format
error` when it is not. On such a host, download the matching
`edbg-mcp-install_<os>_<arch>` from the upstream release instead.

The installer's OpenCode template writes the older flat `mcp.<name>` shape.
V2 documents and writes `mcp.servers.<name>`; the flat form still loaded in
v2.4.5 here, but use `opencode mcp add` or the JSON above rather than relying
on the fallback.

```bash
INSTALLER=./bin/edbg-mcp-install_linux_arm64   # or the build for your host
"$INSTALLER" --list-clients
"$INSTALLER" --install --clients codex,cursor,claude
"$INSTALLER" --uninstall --clients codex,cursor
```

## Automation

The units are optional. They assume the repo is at
`~/github/android-edbg-mcp`; edit `ExecStart` if it is cloned elsewhere.

```bash
mkdir -p ~/.config/systemd/user
cp systemd/edbg-mcp-restore.service systemd/edbg-mcp-watch.service \
   systemd/edbg-mcp-watch.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now edbg-mcp-restore.service edbg-mcp-watch.timer
```

`edbg-mcp-restore.service` runs `restore.sh` once when the user manager
starts. It sets `EDBG_WAIT=10`, so it gives the phone ten seconds to
enumerate. With no device attached it exits 0 with a `[skip]` note rather than
going red.

`edbg-mcp-watch.timer` first fires 90 seconds after boot (or immediately if
the user manager starts later) and every two minutes after that. It calls
`restore.sh` only when the probe is not HTTP 200. This is what repairs the
forward after an adb-server restart or a replug. It does not restart a daemon
that is running but wedged; do that by hand.

Logs:

```bash
systemctl --user status edbg-mcp-watch.service
journalctl --user -u edbg-mcp-watch.service
```

## Environment variables

| Variable | Default | Used by |
|---|---|---|
| `EDBG_PORT` | `19810` | `restore.sh`, `edbg-bridge-check.sh` |
| `EDBG_BIN` | `bin/eDBG_v2.3.0` | `restore.sh` — local build to deploy |
| `EDBG_FORCE_PUSH` | `0` | `restore.sh` — replace a differing device binary |
| `EDBG_WAIT` | `0` | `restore.sh` — seconds to wait for a device |

Shell exports do not reach the systemd user manager. If you use the units, set
`EDBG_PORT` (and any other knob) with `Environment=` in the unit files.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `ECONNREFUSED` in the client | `./restore.sh` |
| restore says `[skip] no adb device` | plug the phone in; check `adb devices` for `unauthorized` |
| daemon won't start | read the device log shown by the script; usually a kernel without eBPF/uprobes, or SELinux state changed after an update |
| port already in use, or `restore.sh` says the endpoint is unreachable while a daemon exists | a stale daemon on the wrong port or started without `--mcp`: run `adb shell "su -c 'pkill eDBG'"`, wait until `pidof eDBG` is empty, then re-run `restore.sh` |
| probes fail to load: `invalid func unknown#195896080` | the official v2.3.0 release build has a stale `ebpf_module.o`/`min_core_btf` pair. `EDBG_FORCE_PUSH=1 ./restore.sh` deploys the rebuilt binary from `bin/`, or use `EDBG_BIN=/path/to/binary ./restore.sh` |
| device binary is outdated | drop the new build into `bin/` (keep the filename), then `EDBG_FORCE_PUSH=1 ./restore.sh` |
| watchdog ran but the endpoint is still down | the daemon may be wedged or stopped; `pkill eDBG` on the device, then `./restore.sh` |
| `adb shell` freezes at exit | see below |

### The SIGSTOP bug

When eDBG has to use a hardware/perf breakpoint — `PREFER_PERF` falls back to
one for addresses it considers unsafe, and `--prefer hardware` selects them
for every breakpoint — it attaches a kernel-wide kprobe on
`perf_output_sample`. Its eBPF handler calls `bpf_send_signal(19)` without a
process filter, so any process that generates perf events gets SIGSTOPped.
ColorOS profiles shell activity, which is why `adb shell` prints its output
and then hangs at exit.

`restore.sh` starts the daemon with `--prefer uprobe` to keep it out of that
mode. v2.3.0's `--mcp` already selects uprobe; the explicit flag makes the
same guarantee for older builds. If you already have a daemon running in the
bad mode, stop it and restart:

```bash
adb shell "su -c 'pkill eDBG'"
until ! adb shell "su -c 'pidof eDBG'" >/dev/null 2>&1; do sleep 1; done
./restore.sh
```

To resume processes that are already stuck in `T` state, push and run the
helper as root:

```bash
adb push unfreeze.sh /data/local/tmp/
adb shell "su -c 'sh /data/local/tmp/unfreeze.sh'"
```

A non-root shell can only signal its own processes, so `su` matters here.

## Security

The MCP server has no authentication and binds `0.0.0.0` on the MCP port
(19810 by default) on the phone. Anyone who can reach the phone's IP address
can drive the debugger as root. The adb forward protects the host side only.

Keep the phone on a trusted network, turn Wi-Fi off for USB-only work, or
block inbound traffic on that port:

```bash
adb shell "su -c 'iptables -I INPUT -p tcp --dport 19810 ! -i lo -j DROP'"
```

Substitute your `EDBG_PORT` if you changed it. The rule is lost on reboot. The
adb forward continues to work because adbd connects over loopback.
