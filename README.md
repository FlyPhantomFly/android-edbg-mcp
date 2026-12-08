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
   uprobes; eDBG's README covers the kernel side.
2. Run `./restore.sh`. It should print `[ok] MCP endpoint reachable`.
3. Add the server to your client. For OpenCode V2, the CLI is the least
   error-prone way:

   ```bash
   opencode mcp add edbg --global --url http://127.0.0.1:19810/mcp
   ```

   By hand, the entry lives under `mcp.servers` in
   `~/.config/opencode/opencode.json`:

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

4. Run `/mcps` in OpenCode to check the connection. `opencode reload` forces a
   full config refresh. Day-to-day use and the full troubleshooting table are
   in [usage.md](usage.md).

## What's in the repo

| Path | What it is |
|---|---|
| `restore.sh` | Bring-up and repair: push the binary when the device lost it, start the daemon, set the forward, check the endpoint |
| `edbg-bridge-check.sh` | Watchdog probe used by the systemd timer; exits 0 while the endpoint returns HTTP 200 |
| `unfreeze.sh` | Device-side recovery: SIGCONT processes stuck in T state after the kprobe/SIGSTOP bug |
| `bin/eDBG_v2.3.0` | Device binary (aarch64), rebuilt from the v2.3.0 commit (`00063c9`) with a corrected embedded BTF pairing |
| `bin/edbg-mcp-install_linux_arm64` | Upstream host installer (Linux aarch64, byte-identical to the v2.3.0 release asset). On x86-64 use the matching build unless aarch64 binfmt emulation is configured. For OpenCode V2 use `opencode mcp add`; the installer's OpenCode template writes the older flat `mcp.<name>` shape |
| `docs/README_mcp_en.md` | Upstream MCP documentation, kept for reference; local notes at the top flag version differences |
| `systemd/edbg-mcp-restore.service` | Optional: run `restore.sh` at login |
| `systemd/edbg-mcp-watch.{service,timer}` | Optional: probe every two minutes and repair a dropped forward |

## Keeping it up

The systemd units are optional. They assume the repo is at
`~/github/android-edbg-mcp`; edit `ExecStart` if it lives somewhere else.

```bash
mkdir -p ~/.config/systemd/user
cp systemd/edbg-mcp-restore.service systemd/edbg-mcp-watch.service \
   systemd/edbg-mcp-watch.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now edbg-mcp-restore.service edbg-mcp-watch.timer
```

The timer covers the case that actually bites: the adb server restarts or the
phone is replugged, the forward disappears, and every client call fails until
someone runs `restore.sh`. The probe notices within two minutes. It does not
restart a daemon that is running but wedged; if that happens, run
`pkill eDBG` on the device and then `./restore.sh`.

## Security

eDBG's MCP server has no authentication. In v2.3.0 it binds `0.0.0.0` on the
MCP port (19810 by default), so any host that can reach the phone's IP address
can use the debugger as root. The adb forward keeps the host side on loopback,
but it does nothing for the phone side.

Keep the phone on a network you trust, turn Wi-Fi off when you are debugging
over USB, or drop inbound traffic on that port:

```bash
adb shell "su -c 'iptables -I INPUT -p tcp --dport 19810 ! -i lo -j DROP'"
```

Substitute your `EDBG_PORT` if you changed it. That rule lasts until reboot or
a firewall reset. The adb forward still works because adbd connects over
loopback.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `ECONNREFUSED` | `./restore.sh` |
| `adb shell` hangs at exit | run `unfreeze.sh` as root, then `pkill eDBG` and `./restore.sh` (the script starts the daemon with `--prefer uprobe`) |
| probes fail with `invalid func unknown#195896080` | deploy the rebuilt binary: `EDBG_FORCE_PUSH=1 ./restore.sh` |

The full table, including the SIGSTOP explanation and the port/binary
recovery steps, is in [usage.md](usage.md#troubleshooting).

## Upstream

eDBG is by ShinoLeah and MIT-licensed; see `LICENSE`. The doc under `docs/` is
upstream's. The device binary in `bin/` is rebuilt from tag `v2.3.0` because
upstream's release binary pairs its embedded `ebpf_module.o` with a stale
`min_core_btf`; probes fail on kernels without `CONFIG_DEBUG_INFO_BTF`. This
repo adds the restore and watchdog scripts, the systemd units, the rebuilt
binary, and the local docs.
