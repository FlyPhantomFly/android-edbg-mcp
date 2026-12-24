# Usage

This is the reference for the scripts, the debugger tools and the settings. If you are
new here, start with [Getting started](docs/getting-started.md), then
[Your first debugging session](docs/debugging-guide.md). The
[advanced walkthrough](docs/advanced-walkthrough.md) shows the tools working together.

## Bringing the bridge up

After a reboot, a phone reconnect, an adb restart, or an unexplained
`ECONNREFUSED`:

```bash
./restore.sh
```

It is idempotent. It picks the attached device, confirms root, and then does four
things in order:

1. pushes the local eDBG build when `/data/local/tmp/eDBG` is missing. A
   differing device copy is kept unless `EDBG_FORCE_PUSH=1` is set.
2. starts `eDBG --mcp --prefer uprobe` when no eDBG process is running.
3. sets `adb forward tcp:19810 tcp:19810`.
4. POSTs an MCP `initialize` and requires HTTP 200.

With one device attached the scripts use it. With several (an emulator counts)
`restore.sh` stops and lists them; pin the phone with adb's own variable:

```bash
ANDROID_SERIAL=<serial> ./restore.sh
```

Other commands:

| Command | What it does |
|---|---|
| `./restore.sh status` | Shows the device, daemon, listening address, forward, endpoint and debug session. Changes nothing; exits 1 when the endpoint is down |
| `./restore.sh restart` | Stops the daemon, then brings the bridge up |
| `./restore.sh stop` | Stops the daemon and removes the forward. The watchdog timer, if installed, starts it again |

`restart` and `stop` refuse while a client is attached to an app, or when the
daemon does not answer. `--force` skips that check. Stopping eDBG resumes an app
held at a breakpoint.

Reading the output:

- `[skip] no adb device attached` — the phone is not plugged in, is `unauthorized`
  or `offline` (the next line says so), or `ANDROID_SERIAL` names a device that is
  absent. Fix that and re-run.
- `[FAIL] 'adb devices' ...` — adb itself failed or hung, so the script cannot tell
  whether a phone is attached. It exits 1, which turns the watchdog unit red.
- `[..] another restore.sh is running` — runs take turns; this one continues when
  the other finishes.
- `[ok] eDBG binary ...`, `[ok] eDBG daemon ...`, `[ok] adb forward ...` —
  the three pieces being checked or repaired.
- `[ok] MCP endpoint reachable` — the final check; a JSON-RPC initialize got
  a 200 through the whole chain.

If the daemon line fails, the script prints the on-device log
(`/data/local/tmp/edbg_mcp.log`), which is where the real error lives.

To probe the endpoint by hand:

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
| `attach` | Select the target `package` + `library`; does not launch the app. Attach again to switch targets. Refused while the target is stopped at a breakpoint |

After `attach` (some tools also depend on the run state):

| Tool | What it does |
|---|---|
| `break` | Set a breakpoint at a virtual offset, or `lib.so+0xOFFSET` for another library; maps to `vbreak` internally. Avoid absolute addresses (see below). At most 20 can be enabled at once |
| `info_break` | List breakpoints |
| `enable_breakpoint` / `disable_breakpoint` / `delete_breakpoint` | Manage breakpoints by id |
| `info_file` | Info about the target library file |
| `run` | **Force-stops the app**, arms the probes, relaunches it with `am start` (optional `activity`), then waits for the first hit. Needs at least one enabled breakpoint |
| `continue` | Resume and block until the next hit. Not available before the first `run` |
| `wait_stop` | Keep waiting on the current run without sending another `continue`; use it after a `run`/`continue` timeout |
| `cancel_run` | At a hit or after a wait has timed out: stop the probes, resume the app, stay attached with breakpoints intact |
| `quit` | Clear the debug context and return to idle; can be called anytime after `attach`; does not stop the server |

Only while stopped at a breakpoint hit:

| Tool | What it does |
|---|---|
| `examine` | Read memory (length expression, or `ptr`/`str`/`int`). 16 bytes by default, 1 MiB at most |
| `dump` | Dump memory to a file **on the phone**, written as root and overwriting any existing file. Use an absolute path, then `adb pull` it. Memory that cannot be read is written as zeros without a warning |
| `list` | Disassemble at the current or a given address |
| `backtrace` | Call stack (`unwind` or `fp` mode) |
| `info_register` / `info_thread` | Registers, threads |
| `set_symbol` | Name an address. `list` shows the name at branches to it, until the app restarts |
| `write_memory` | Write hex bytes into memory |
| `thread` | Thread filters: `list` them, `add` by thread index, add by `name`, `del` by filter index, or clear them with `all`. `info_thread` shows both kinds of index |

There are no stepping tools (`step`, `next`, `finish`, `until`) or memory watchpoints over
MCP; those exist only in eDBG's own command line.

Every wait (`run`, `continue`, `wait_stop`) is capped at 90000 ms on the
server; `timeout_ms` is both the default and the maximum. A client with a
shorter per-tool timeout can still cut the call off, so raise it if needed.
The authoritative workflow text is the `edbg://guide/mcp` resource.

Tool calls run one at a time across all clients. While a wait is pending, every
other tool call, including `status` and `cancel_run`, blocks until the wait
returns. Use a short `timeout_ms` and repeat `wait_stop` to stay responsive. To
look at the state during a wait, read the `edbg://runtime/status` resource,
which does not queue. All clients also share one debug context, so one client's
`attach` or `quit` affects the others.

**Only set breakpoints in the app's own libraries.** The probe stops every process
that reaches the address. eDBG resumes the ones that are not the target, but it runs
commands such as `ps` to tell them apart, and those stop too. A breakpoint on a
common function in a shared system library such as `libc.so` therefore freezes the
whole phone, including `su` and `adb shell`, and `run` then never returns. This
was observed with `open` in `libc.so`, and only a reboot helped. The bundled build
refuses breakpoints in libraries under `/system`, `/apex`, `/vendor` and similar
paths; other builds do not.

When the app stops, the instruction at the breakpoint has already run. `info_register`
shows the values from just before it. A `write_memory` therefore affects the instructions
after it: to change what an instruction reads, break on an earlier one.

Android suspends an app when the screen turns off or another app is in front. It then
reaches no breakpoints, and waits run out although `status` says `running`. Wake the phone
and bring the app to the front.

Thread filters survive `cancel_run`. One added by index belongs to a thread of that process
and matches nothing after a restart; one added by name keeps working.

Addresses can be given in these forms:

- `break` takes a virtual offset. It accepts an absolute address but converts it to a
  file offset twice, which can fail with `not found in any loadable segment`, or land in
  the wrong place.
- `examine`, `list`, `dump`, `write_memory` and `set_symbol` take an absolute address, a
  register expression such as `x0`, `sp+0x10` or `pc`, or a virtual offset: `0x1234` in
  the attached library, or `lib.so+0x1234`. An offset that is not in the library is used
  as an absolute address, so check the `address` field in the reply before you write.

At a branch, `list` shows the target's absolute address and its virtual offset, as in
`CBZ X0, 7100fa67c0<libfoo.so+0x47c0>`. If the target is an exported or imported function,
its name is shown instead of the offset, as in `BL 7100fa6cb0<usleep>`.

These display bugs are fixed in the bundled build and present in upstream v2.3.0:

- **Wrong offset after a branch target** (patch 0011). For a library inside the APK, the
  number in `<...>` is a file offset. Do not pass it to `break`: it can be refused or be
  a different place. The absolute address before it is right: call `list` with it,
  prefixed with `0x`, and read `virtual_offset`. On the interactive command line, the
  offsets next to register values have the same bug.
- **Garbled `TBZ` and `TBNZ`** (patch 0012). These read like `TBZ 5730#0%!(EXTRA
  uint64=485347628992, ...)`, where `uint64` is the target address in decimal.
- **Missing or wrong function names** (patch 0013). Calls to imported functions can show
  an offset, and on the interactive command line a name can appear on a different
  function. Only libraries whose virtual and file offsets differ are affected. Go by the
  address when a name looks out of place.
- **Wrong offsets in part of a library inside the APK** (patch 0014). Addresses in one
  segment, such as constants, can get offsets that belong to another.

Builds without this repo's patch 0015 can report a stop where the app no longer is. When
several threads hit breakpoints at the same moment, the one you are told about can run on
for a moment before it stops. The registers are from the breakpoint, but memory may have
changed since, and breakpoints the thread passed meanwhile are missed. In a test with two
threads this affected about one stop in eight. Deploy the bundled build.

Builds without this repo's patch 0009 do not resolve offsets reliably in `examine`,
`list`, `dump`, `write_memory` and `set_symbol`: they can fail, or read the start of the
library without an error. Use an absolute address or a register there.

When a library is inside the APK, eDBG works with a copy in
`/data/local/tmp/edbg-libs/<package>/`. You can delete that folder while eDBG is idle.
Builds without patch 0010 write the copy to `/data/local/tmp/<library>`, over any file of
that name.

Builds without patch 0008 mix up apps whose names start the same way, such as
`com.example.app` and `com.example.app.beta`. While the second one runs, `attach` to the
first can fail with `find 2 libs with the same name`, and `run` with `still running after
force-stop`. Close the other app, or deploy the bundled build.

Builds without this repo's patch 0007 cache library addresses until they exit. When an
app restarts and its library loads at another address, `virtual_offset`, `file_offset`
and `Location` at a hit, and the offsets in `list` and the `fp` backtrace, can be wrong,
and `breakpoint_id` can be missing. The breakpoint itself is in the right place. Absolute
addresses, registers and the default `unwind` backtrace are correct. Deploy the bundled
build with `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

In builds without this repo's patch 0005, `cancel_run` or `quit` while the app is
stopped at a breakpoint leaves eDBG unable to report any later hit, even after a new
`attach`. Run `./restore.sh restart` to recover.

The 1.2.0 build (`eDBG_v2.3.0-local1`) can exit after `cancel_run` or `quit` when
several threads hit a breakpoint at once; the log then ends with `Quiting eDBG...`.
Deploy the bundled build with `EDBG_FORCE_PUSH=1 ./restore.sh restart`.

Breakpoint numbers are not reused after `delete_breakpoint`, and only about two
dozen are usable. If new breakpoints stop loading in a long session, `quit` and
attach again.

In v2.3.0, the first release with `--mcp`, that flag always selects uprobes and
overrides whatever `--prefer` says. `restore.sh` still passes `--prefer uprobe`
in case a later build changes that. Without uprobe preference eDBG can arm a
kernel-wide kprobe that stops unrelated processes; see
[The SIGSTOP bug](#the-sigstop-bug).

To use another port, set `EDBG_PORT` for both `restore.sh` and the watchdog.
`restore.sh` starts a fresh daemon with `--mcp-port "$EDBG_PORT"` (`19810` by
default). A daemon that is already running keeps its old port, so use
`EDBG_PORT=<port> ./restore.sh restart --force` when you change it (`--force`
because the check cannot reach the old port). For the systemd units, run
`EDBG_PORT=<port> ./install-units.sh`.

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

To keep it configured but off, add `"disabled": true` to the server entry. Run
`/mcps` to check the connection. After a config change, `opencode reload` forces
a refresh.

Claude Code:

```bash
claude mcp add --transport http edbg http://127.0.0.1:19810/mcp
```

Add `--scope user` to make it available in every project. To load it for one
session only, put the entry in a file and pass it with `--mcp-config`:

```json
{
  "mcpServers": {
    "edbg": { "type": "http", "url": "http://127.0.0.1:19810/mcp" }
  }
}
```

For other clients, the upstream installer writes each client's native format
(JSON or TOML; Codex lands in `~/.codex/config.toml`). The copy in `bin/` is
the Linux aarch64 build: on an x86-64 host it runs when aarch64 binfmt
emulation is registered, and fails with `Exec format error` when it is not. In
that case, download the matching
`edbg-mcp-install_<os>_<arch>` from the upstream release instead.

The installer's OpenCode template writes the older flat `mcp.<name>` shape.
V2 documents and writes `mcp.servers.<name>`. The flat form still loaded in
v2.6.7, but it may not in later versions, so use `opencode mcp add` or
the JSON above rather than relying on the fallback.

```bash
INSTALLER=./bin/edbg-mcp-install_linux_arm64   # or the build for your host
"$INSTALLER" --list-clients
"$INSTALLER" --install --clients codex,cursor,claude
"$INSTALLER" --uninstall --clients codex,cursor
```

## Automation

The units are optional. The installer points them at this checkout, wherever it
is, and enables them:

```bash
ANDROID_SERIAL=<serial> ./install-units.sh
```

`ANDROID_SERIAL` is only needed when more than one device can be attached (an
emulator counts). It and `EDBG_PORT` are kept in a drop-in,
`<unit>.d/local.conf`, so you can run `./install-units.sh` again after pulling
changes without repeating them. `--dry-run` shows what would change, and replaced
files are saved as `.bak`. Other `Environment=` lines added to a unit file by hand
are not carried over; the installer names them.

To forget a saved serial or port, delete both `local.conf` files and run the
installer again. To remove everything:

```bash
systemctl --user disable --now edbg-mcp-restore.service edbg-mcp-watch.timer
rm -r ~/.config/systemd/user/edbg-mcp-*
systemctl --user daemon-reload
```

`edbg-mcp-restore.service` runs `restore.sh` once when the user manager
starts. It sets `EDBG_WAIT=10`, so it gives the phone ten seconds to
enumerate. With no device attached it exits 0 with a `[skip]` note rather than
going red.

`edbg-mcp-watch.timer` first fires 90 seconds after boot (or immediately if
the user manager starts later) and every two minutes after that. It runs
`edbg-bridge-check.sh`, which does nothing while eDBG answers and its tools work.
When the endpoint is down it calls `restore.sh`, which repairs the forward after an
adb-server restart or a replug.

Logs:

```bash
systemctl --user status edbg-mcp-watch.service
journalctl --user -u edbg-mcp-watch.service
```

The watchdog restarts eDBG by itself in two cases where it still runs:

- **Frozen:** it listens on the port but answers none of three probes.
- **Stuck:** it answers, but the read-only `status` tool gets no turn for 200 seconds
  (`EDBG_STUCK_AFTER`). Tools share one lock, and one `run`, `continue` or `wait_stop`
  holds it for up to 90 seconds, so a normal wait is left alone. The watchdog unit
  shows `activating` while it waits.

A restart ends the debug session. An app held at a breakpoint is resumed, unless
eDBG had to be killed; then use `unfreeze.sh` (see below).

## Environment variables

| Variable | Default | Used by |
|---|---|---|
| `EDBG_PORT` | `19810` | `restore.sh`, `edbg-bridge-check.sh`, `install-units.sh` |
| `EDBG_BIN` | `bin/eDBG_v2.3.0-local7` | `restore.sh` — local build to deploy |
| `EDBG_FORCE_PUSH` | `0` | `restore.sh` — replace a differing device binary; use with `restart` so that it takes effect |
| `EDBG_WAIT` | `0` | `restore.sh` — seconds to wait for a device |
| `ADB_TIMEOUT` | `20` | `restore.sh` — seconds allowed per adb call; pushes always get 120 |
| `EDBG_LOCK_WAIT` | `120` | `restore.sh` — seconds to wait for another run to finish |
| `EDBG_STUCK_AFTER` | `200` | `edbg-bridge-check.sh` — seconds the tools may be blocked before eDBG is restarted; keep it well above 90 |
| `ANDROID_SERIAL` | unset | `restore.sh`, `install-units.sh` and adb itself — required when several devices are attached |

Shell exports do not reach the systemd user manager. `install-units.sh` stores
`EDBG_PORT` and `ANDROID_SERIAL` for the units; add any other variable with
`systemctl --user edit <unit>`.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `ECONNREFUSED` in the client | `./restore.sh` |
| restore says `[skip] no adb device` | plug the phone in; check `adb devices` for `unauthorized` |
| `'adb devices' did not answer` or `failed` | `adb kill-server`, then re-run; this drops every adb forward |
| `timeout not found` | install GNU coreutils; the script bounds every adb call with it |
| `cannot tell whether eDBG is running` | adb or `su` stopped answering: check that `adb shell` works, then re-run |
| every adb forward disappears after the watchdog runs | an old unit without `KillMode=process`; systemd kills the adb server it started: run `./install-units.sh` |
| `several adb devices attached` | `ANDROID_SERIAL=<serial> ./restore.sh`; for the units, `ANDROID_SERIAL=<serial> ./install-units.sh` |
| `no root on <serial>` | grant `su` to the adb shell in the root manager; if it is granted, adb is hanging, so try `adb reconnect` |
| `could not read /data/local/tmp/eDBG` | adb dropped or timed out mid-run: check `adb devices`, then re-run |
| watchdog unit in `activating` for more than 7 minutes | an old unit without `TimeoutStartSec`: stop it, then run `./install-units.sh` |
| the whole phone froze after `run`; `adb shell` and `su` hang | a breakpoint in a shared system library stopped every process that uses it: reboot it with `adb reboot`, or by holding the power key if adb is dead too. See [Talking to the debugger](#talking-to-the-debugger) |
| `run` never reports a hit, though it did earlier | a build without patch 0005, after `cancel_run` or `quit` at a stop: `./restore.sh restart`, or deploy the bundled build |
| hits stop coming, or never start, while the app is still running | the screen is off or the app is in the background, so Android suspended it: wake the phone, open the app, then `wait_stop` |
| a single stop is missing in an app with several threads | a build without patch 0015: deploy the bundled build with `EDBG_FORCE_PUSH=1 ./restore.sh restart` |
| the connection drops during `cancel_run`, `quit` or the next `run` | the 1.2.0 build exited (log ends with `Quiting eDBG...`): deploy the bundled build |
| `attach` says `find 2 libs with the same name` | give the full path of the one you want as `library`. In builds without patch 0008, another app with a similar name can cause it: close that app |
| `status` or `cancel_run` hangs | another call is waiting for a breakpoint; it returns within 90 s |
| daemon won't start | read the device log shown by the script; usually a kernel without eBPF/uprobes, or SELinux state changed after an update |
| port already in use, or `restore.sh` says the endpoint is unreachable while a daemon exists | a stale daemon on the wrong port or started without `--mcp`: `./restore.sh restart --force` |
| probes fail to load: `invalid func unknown#195896080` | the official v2.3.0 release build has a stale `ebpf_module.o`/`min_core_btf` pair. Deploy the rebuilt binary from `bin/`: `EDBG_FORCE_PUSH=1 ./restore.sh restart` |
| device binary is outdated | `EDBG_BIN=/path/to/new EDBG_FORCE_PUSH=1 ./restore.sh restart` |
| the debug session ended by itself | the watchdog restarted a frozen or stuck eDBG: check `journalctl --user -u edbg-mcp-watch.service` |
| watchdog ran but the endpoint is still down | read its journal; then `./restore.sh restart --force` |
| `adb shell` freezes at exit | see below |

### The SIGSTOP bug

When eDBG has to use a hardware/perf breakpoint — `PREFER_PERF` falls back to
one for addresses it considers unsafe, and `--prefer hardware` selects them
for every breakpoint — it attaches a kernel-wide kprobe on
`perf_output_sample`. Its eBPF handler calls `bpf_send_signal(19)` without a
process filter, so any process that generates perf events gets SIGSTOPped.
ColorOS profiles shell activity, which is why `adb shell` prints its output
and then hangs at exit.

The v2.3.0 MCP server never uses hardware breakpoints, so the bridge should not
trigger this. An interactive `eDBG` session started without `--prefer uprobe`
can. Stop eDBG first, or processes freeze again as soon as they are resumed:

```bash
./restore.sh stop --force
```

Then resume the processes already stuck in `T` state by running the helper as
root, and bring the bridge back:

```bash
adb push unfreeze.sh /data/local/tmp/
adb shell "su -c 'sh /data/local/tmp/unfreeze.sh'"
./restore.sh
```

A non-root shell can only signal its own processes, so `su` matters here. The
helper resumes **every** stopped process, including an app held at a breakpoint;
do not run it during a live debug session.

## Security

The MCP server has no authentication, and whoever reaches it drives the debugger
as root. The bundled `eDBG_v2.3.0-local7` listens on the phone's loopback only, so
the network cannot reach it. Any app on the phone with network permission still
can, so stop the daemon when you do not need it.

Upstream's v2.3.0 builds, and this repo's before 1.2.0, listen on every interface
over IPv4 and IPv6, including global IPv6 addresses. `./restore.sh status` shows
which kind is running. `restore.sh` never replaces a differing binary by itself,
so an existing phone needs:

```bash
EDBG_FORCE_PUSH=1 ./restore.sh restart
```

If you must run such a build, block the port for both protocols. The rules are
lost on reboot, and the adb forward still works because adbd connects over
loopback:

```bash
for t in iptables ip6tables; do
  adb shell "su -c '$t -I INPUT -p tcp --dport 19810 ! -i lo -j DROP'"
done
```

## Building the phone binary

`build.sh` builds it from an upstream checkout; its header lists what is needed.
The same source and toolchain give the same file, so you can check the bundled
one against `SHA256SUMS`.
