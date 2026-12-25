# android-edbg-mcp

MCP bridge for [eDBG](https://github.com/ShinoLeah/eDBG), an eBPF-based
dynamic debugger for Android. It lets an MCP client attach to an app, set
breakpoints, and follow execution. OpenCode, Claude, Codex, and anything else
that speaks MCP over HTTP will work.

The MCP server runs on the phone. The host reaches it through an adb forward:

```text
MCP client (host)
  └─ http://127.0.0.1:19810/mcp
       └─ adb forward tcp:19810 tcp:19810
            └─ eDBG --mcp (phone, root: /data/local/tmp/eDBG)
                 └─ eBPF uprobes on the target app
```

The forward is the fragile part. Nothing listens on the host's port 19810
until `restore.sh` sets it up, and a reboot, an unplug, or an adb-server
restart drops it. In practice, `ECONNREFUSED` almost always means one command:

```bash
./restore.sh
```

## Quick start

New to this? [Getting started](docs/getting-started.md) goes through the same steps
in more detail.

1. Connect the phone over adb. It must be arm64 and rooted, with kernel 5.10 or
   newer and eBPF and uprobes enabled. If another device or an emulator is
   attached, `export ANDROID_SERIAL=<serial>` first.
2. Run `./restore.sh`. It should print `[ok] MCP endpoint reachable`.
3. Add the server to your client. For OpenCode V2, the CLI is the least
   error-prone way:

   ```bash
   opencode mcp add edbg --global --url http://127.0.0.1:19810/mcp
   ```

   For Claude Code:

   ```bash
   claude mcp add --transport http edbg http://127.0.0.1:19810/mcp
   ```

   Other clients and hand-written config are in
   [client configuration](usage.md#client-configuration).

## Documentation

| Read this | For |
|---|---|
| [Getting started](docs/getting-started.md) | Setting up the phone, the bridge and your client, step by step |
| [Your first debugging session](docs/debugging-guide.md) | Finding a function, stopping there and looking around |
| [Advanced walkthrough](docs/advanced-walkthrough.md) | Unnamed functions, structures, return values, changing memory and scripting, with an example app to build |
| [How it works](docs/how-it-works.md) | The parts, what happens at a breakpoint, and a glossary |
| [Usage](usage.md) | Reference: commands, all debugger tools, settings, [troubleshooting](usage.md#troubleshooting) |
| [Changelog](CHANGELOG.md) | What changed in each version |

## What's in the repo

| Path | What it is |
|---|---|
| `restore.sh` | Bring-up and repair: push the binary when the device lost it, start the daemon, set the forward, check the endpoint. Also `status`, `restart` and `stop` |
| `edbg-bridge-check.sh` | Watchdog probe used by the systemd timer; silent while eDBG answers, repairs it when it is down, frozen or stuck |
| `install-units.sh` | Installs or updates the systemd user units for this checkout |
| `build.sh`, `patches/` | Reproducible build of eDBG from upstream source with this repo's patches |
| `unfreeze.sh` | Device-side recovery: SIGCONT every process stuck in T state after eDBG stopped it |
| `bin/eDBG_v2.3.0-local7` | Device binary (aarch64), built by `build.sh` from the v2.3.0 commit (`00063c9`): listens on loopback only, with a corrected embedded BTF pairing and fuller eBPF verifier logging. Checksum in `SHA256SUMS` |
| `bin/edbg-mcp-install_linux_arm64` | Upstream host installer (Linux aarch64, byte-identical to the v2.3.0 release asset). On x86-64 use the matching build unless aarch64 binfmt emulation is configured. For OpenCode V2 use `opencode mcp add`; the installer's OpenCode template writes the older flat `mcp.<name>` shape |
| `docs/` | The guides listed above |
| `examples/walkthrough/` | Source of the example app and the tracing script used in the advanced walkthrough |
| `docs/README_mcp_en.md` | Upstream MCP documentation, kept for reference; local notes at the top flag version differences |
| `.opencode/skills/` | Agent skills: bridge operations, debug sessions, repo review. `.claude/skills/` symlinks to the same files, so OpenCode and Claude Code share one copy |
| `tests/run.sh` | Script tests against a stub adb and a mock endpoint; no phone needed. CI runs them with ShellCheck |
| `systemd/edbg-mcp-restore.service` | Optional: run `restore.sh` at login |
| `systemd/edbg-mcp-watch.{service,timer}` | Optional: probe every two minutes, repair a dropped forward, and restart a frozen or stuck eDBG |

## Keeping it up

`./restore.sh status` shows each link of the chain without changing anything;
`restart` and `stop` control the daemon. The optional systemd user units
check the bridge every two minutes, repair a dropped forward, and restart an eDBG
that is frozen or stuck:

```bash
./install-units.sh        # add ANDROID_SERIAL=<serial> in front to pin a phone
```

See [Automation](usage.md#automation).

## Security

eDBG's MCP server has no authentication and runs as root. The bundled build
listens on the phone's loopback only, so it is not reachable from the network.
Apps on the phone can still connect to it. **Upstream's builds, and this repo's
before 1.2.0, listen on every interface over IPv4 and IPv6**; a phone that already
has one keeps it until you run `EDBG_FORCE_PUSH=1 ./restore.sh restart`. See
[usage.md](usage.md#security).

## Community

<p align="center">
  <a href="https://t.me/+WeB9czfzI54zNWY5">
    <img src="https://img.shields.io/badge/Telegram-Reverse%20Engineering%20Discussion-2CA5E0?style=for-the-badge&logo=telegram&logoColor=white" alt="Telegram: Reverse Engineering Discussion" />
  </a><br />
  <a href="https://t.me/Fly_Phantom_Fly">
    <img src="https://img.shields.io/badge/Telegram-%40Fly__Phantom__Fly-26A5E4?style=for-the-badge&logo=telegram&logoColor=white" alt="Telegram: @Fly_Phantom_Fly" />
  </a>
</p>

## Upstream

eDBG is by ShinoLeah and MIT-licensed; see `LICENSE`. `docs/README_mcp_en.md` is
upstream's. The device binary in `bin/` is rebuilt from tag `v2.3.0` because
upstream's release binary pairs its embedded `ebpf_module.o` with a stale
`min_core_btf`; probes fail on kernels without `CONFIG_DEBUG_INFO_BTF`
([upstream issue #40](https://github.com/ShinoLeah/eDBG/issues/40)). The
rebuild also listens on loopback only and prints the full eBPF verifier log when
a probe fails to load, refuses breakpoints in shared system libraries, keeps
working after `cancel_run` or `quit` at a stop, and reports correct offsets after
an app restart. It also reads memory by library offset, tells apps with similar
names apart, keeps its library copies in a folder of their own, and shows correct
offsets and function names in a disassembly. A thread that hits a breakpoint stops right
there, even when several threads hit at once. The changes are
in `patches/`. This repo adds the restore and watchdog scripts, the
systemd units, the rebuilt binary, the guides, and the agent skills.
