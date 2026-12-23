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

1. Connect the phone over adb. It needs root plus a kernel with eBPF and
   uprobes; eDBG's README covers the kernel side. If another device or an
   emulator is attached, `export ANDROID_SERIAL=<serial>` first.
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

[usage.md](usage.md) has the debugger tools, the environment variables, and
[troubleshooting](usage.md#troubleshooting).

## What's in the repo

| Path | What it is |
|---|---|
| `restore.sh` | Bring-up and repair: push the binary when the device lost it, start the daemon, set the forward, check the endpoint. Also `status`, `restart` and `stop` |
| `edbg-bridge-check.sh` | Watchdog probe used by the systemd timer; silent while eDBG answers, repairs it when it is down, frozen or stuck |
| `install-units.sh` | Installs or updates the systemd user units for this checkout |
| `build.sh`, `patches/` | Reproducible build of eDBG from upstream source with this repo's patches |
| `unfreeze.sh` | Device-side recovery: SIGCONT every process stuck in T state after eDBG stopped it |
| `bin/eDBG_v2.3.0-local2` | Device binary (aarch64), built by `build.sh` from the v2.3.0 commit (`00063c9`): listens on loopback only, with a corrected embedded BTF pairing and fuller eBPF verifier logging. Checksum in `SHA256SUMS` |
| `bin/edbg-mcp-install_linux_arm64` | Upstream host installer (Linux aarch64, byte-identical to the v2.3.0 release asset). On x86-64 use the matching build unless aarch64 binfmt emulation is configured. For OpenCode V2 use `opencode mcp add`; the installer's OpenCode template writes the older flat `mcp.<name>` shape |
| `docs/README_mcp_en.md` | Upstream MCP documentation, kept for reference; local notes at the top flag version differences |
| `.opencode/skills/` | Agent skills: bridge operations, debug sessions, repo review. `.claude/skills/` symlinks to the same files, so OpenCode and Claude Code share one copy |
| `tests/run.sh` | Script tests against a stub adb and a mock endpoint; no phone needed. CI runs them with ShellCheck |
| `systemd/edbg-mcp-restore.service` | Optional: run `restore.sh` at login |
| `systemd/edbg-mcp-watch.{service,timer}` | Optional: probe every two minutes and repair a dropped forward |

## Keeping it up

`./restore.sh status` shows each link of the chain without changing anything;
`restart` and `stop` control the daemon. To have a dropped forward repaired
within two minutes, install the optional systemd user units:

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

## Upstream

eDBG is by ShinoLeah and MIT-licensed; see `LICENSE`. The doc under `docs/` is
upstream's. The device binary in `bin/` is rebuilt from tag `v2.3.0` because
upstream's release binary pairs its embedded `ebpf_module.o` with a stale
`min_core_btf`; probes fail on kernels without `CONFIG_DEBUG_INFO_BTF`
([upstream issue #40](https://github.com/ShinoLeah/eDBG/issues/40)). The
rebuild also listens on loopback only and prints the full eBPF verifier log when
a probe fails to load, refuses breakpoints in shared system libraries, and keeps
working after `cancel_run` or `quit` at a stop; the changes are in
`patches/`. This repo adds the restore and watchdog scripts, the
systemd units, the rebuilt binary, the local docs, and the agent skills.
