---
name: edbg-bridge-review
description: Review or audit this repo before trusting a change or a release. Use when asked to code-review the scripts, systemd units, binaries, or docs; to check for stale claims; to verify the bridge end to end; or to find regressions in restore.sh, edbg-bridge-check.sh, unfreeze.sh, or usage.md.
---

# eDBG bridge review

Review the repo as it ships: the shell scripts, three systemd units, two
binaries, the patches for the phone binary, the docs, and the skills. Read the
newest file in `reports/` first, if any, and say which of its findings are still
open. The goal is evidence, not a style pass.

Stay read-only unless the user asks for fixes. A live debug session belongs to
another client: safe MCP calls are `status`, `tools/list`, and
`resources/read`. Do not call `attach`, `run`, `continue`, `quit`, `break`, or
the stopped-only tools during a review.

## Ground truth

- `restore.sh` is the bring-up contract: exactly one device, root confirmed,
  push only when missing, start with `--mcp --prefer uprobe`, forward, require
  HTTP 200.
- `usage.md` tool tables must match `tools/list`. The server's
  `edbg://guide/mcp` resource is authoritative for tool policy.
- The device binary loads on the test device; the host installer is a separate
  program and does not need to run there.
- The installer's OpenCode template writes the older flat `mcp.<name>` shape.
  OpenCode V2 documents `mcp.servers.<name>`; v2.6.7 still loaded the flat form
  here, so test rather than assuming it is ignored.
- Upstream is ShinoLeah/eDBG. The release asset is a bare ELF, not a zip.
  Tag `v2.3.0` is commit `00063c9`.
- A uprobe stops every process that reaches the address. Never use a system library
  for a live test; `open` in `libc.so` froze the whole phone. Use an app whose
  library nothing else maps, ideally a throwaway one.
- After changing the phone binary, test on one daemon without restarting it: run to a
  hit, `quit` while stopped, attach and run again. A single session misses bugs in
  the state that is left behind.
  Repeat it with an app that hits the breakpoint from several threads at once.
  Keep the screen on and the app in front: Android freezes background apps, which looks like
  eDBG losing hits (`wchan` of the threads is `do_freezer_trap`).
- The known local bugs are BTF pairing (release build) and the kernel-wide
  perf kprobe that SIGSTOPs unrelated processes when a hardware/perf
  breakpoint is used. v2.3.0's MCP mode never creates one; interactive eDBG can.
- The upstream clone used for source checks is `~/github/eDBG`; the server is
  `mcp/server.go`.
- `bin/eDBG_v2.3.0-local7` is the tag plus `patches/`, built by `build.sh`. A
  rebuild with the same toolchain must match `SHA256SUMS`.

## Static checks

```bash
for f in restore.sh edbg-bridge-check.sh install-units.sh build.sh examples/walkthrough/build.sh; do bash -n "$f"; done   # bash -n checks one file
sh -n unfreeze.sh
tests/run.sh                                                      # stub adb, no phone
systemd-analyze --user verify systemd/*.service systemd/*.timer
git ls-files -s
file bin/*
sha256sum -c SHA256SUMS
go version -m bin/eDBG_v2.3.0-local7
```

`bin/edbg-mcp-install_linux_arm64` must be mode `100755`; a `644` file makes
any direct `./bin/...` invocation fail with "permission denied". Scripts must
be `100755`. The eDBG binary may stay `644` because `restore.sh` pushes and
chmods it on the device.

CI runs ShellCheck and `tests/run.sh` on every push (`gh run list`). Add a test
for each script bug you find, and confirm it fails on the old script. ShellCheck
misses these traps, so check them by hand:

- `set -o pipefail` plus `grep -q` can invert a successful match: grep exits
  early, the writer gets SIGPIPE, and the pipeline fails. Prefer `pidof` or
  capture the output before matching.
- `code="$(curl ... -w '%{http_code}' || echo 000)"` prints two codes
  (`000000`) on a refused connection. Use `code="$(curl ...)" || code=000`.
- A watchdog that tests only curl's exit status treats HTTP 404/500 as
  healthy. Require 200.
- HTTP 200 to `initialize` does not prove that the tools work: they share a lock
  that `initialize` does not take. Call the `status` tool too, and allow for a normal
  90-second wait.
- Device selection: test with two devices attached and with `ANDROID_SERIAL`
  naming an absent one. A failed adb or `su` call must not read as "binary
  missing". A stub `adb` earlier in `PATH` reproduces these without a phone.
- Every adb call in an unattended path needs a timeout. `Type=oneshot` units
  have none by default (`systemctl --user show -p TimeoutStartUSec`).
- `EDBG_PORT` must be honored by both the watchdog and `restore.sh`, and
  `restore.sh` must pass `--mcp-port` when it starts a daemon. Reject a
  non-numeric or out-of-range port before running adb or curl.
- A `while read` loop fed by a pipe runs in a subshell; counters updated
  inside it are lost.
- An empty answer from adb is not a negative one. `pidof` that timed out must not
  read as "not running".
- systemd kills what a finished oneshot unit leaves behind, including an adb server
  started by it. The units need `KillMode=process`.
- `set -e` does not exit on a failed command inside an `if`/`||` context, but
  it does inside a bare pipeline. Check every ambiguous command substitution.
- Quoting through `adb shell "su -c '...'"` needs attention: the host shell
  expands the outer string, the device shell parses the inner one.

## Runtime checks that do not disturb a session

With several devices attached, `export ANDROID_SERIAL=<serial>` first.

```bash
adb devices
adb shell "su -c 'pidof eDBG'"
adb shell "su -c 'md5sum /data/local/tmp/eDBG'"
md5sum bin/eDBG_v2.3.0-local7
./install-units.sh --dry-run
./restore.sh status
adb shell "su -c 'tr \"\\0\" \" \" < /proc/<pid>/cmdline; echo'"
adb forward --list
```

The command line must contain `--mcp --prefer uprobe` and the requested port.
`md5sum` should match unless a deliberate different build is deployed.

Endpoint probe (safe; it creates an MCP session but changes no debug state).
The server never expires sessions, so finish with a `DELETE` carrying the
returned `Mcp-Session-Id`:

```bash
curl -sS -m 5 -D /tmp/edbg.h -o /dev/null -w '%{http_code}\n' -X POST \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"review","version":"0"}}}' \
  http://127.0.0.1:19810/mcp
```

Use the returned `Mcp-Session-Id` for `notifications/initialized`, then
`tools/list` and `resources/read`. Compare the tool names, `timeout_ms`
descriptions, and `quit`/`continue` restrictions with `usage.md`.

Watchdog repair test. This drops connected clients, so skip it if a session is
live:

```bash
adb forward --remove tcp:19810
./edbg-bridge-check.sh    # runs restore.sh
./edbg-bridge-check.sh    # silent, exit 0
```

`edbg-bridge-check.sh` should exit silently on 200 and run `restore.sh` only
when the probe is down. A 404 from a mock server must trigger a repair, not a
silent exit.

Frozen and stuck daemons, with the timer stopped and a throwaway app:

```bash
adb shell "su -c 'pkill -STOP eDBG'"; ./edbg-bridge-check.sh   # kills and restarts it
EDBG_STUCK_AFTER=5 ./edbg-bridge-check.sh   # during a long run: restarts eDBG
```

To check that OpenCode sees the skills (the list may need a second try to fill):

```bash
opencode api GET "/api/skill?location%5Bdirectory%5D=$PWD"
```

## Doc checks

- OpenCode V2's documented config is `mcp.servers.<name>`, and `opencode mcp
  add` writes that shape. The flat `mcp.<name>` + `enabled` form is older and
  still loaded on v2.6.7 here, but it is not the current recommendation.
- In v2.3.0, `--mcp` sets `prefer = "uprobe"` in `main.go`; upstream's claim
  is correct for that tag, and any `--prefer` value is overridden.
  `restore.sh` should still pass `--prefer uprobe` explicitly. Do not repeat the
  old “upstream is wrong” claim, which came from reading `EnableMCPMode` and
  missing the assignment in `main.go`.
- `quit` requires `attach`; it is not "always available". `run` requires an
  enabled breakpoint. `continue` is unavailable before the first `run`.
- Waits are capped at 90000 ms, default and max. Tool calls are serialized, so
  `cancel_run` cannot interrupt a pending wait.
- `run` force-stops the app before launching it.
- `break` mishandles absolute addresses (`ParseUserAddress`). Upstream's memory tools
  also mishandle library offsets; patch 0009 fixes that. Recheck when the bundled build
  changes, with a library whose virtual and file offsets differ.
- Check the operands in `list` as well as the address fields, against `llvm-objdump` and
  with a library inside the APK. Patches 0011 to 0014 fix wrong offsets, names and
  `TBZ`/`TBNZ` text. Use a library whose segments have different gaps between virtual and
  file offsets, and one with branch protection (24-byte PLT entries). Test the interactive
  register view too: looking up a data address first used to shift every name.
- A thread must stop at the breakpoint it reports, also when two threads hit together (patch
  0015). Compare the last field of `/proc/<pid>/task/<tid>/syscall`, the real position, with
  the instruction after the breakpoint. Upstream v2.3.0 failed this at 14 of 98 stops with
  two threads in lockstep; the bundled build at 0 of 232.
- `docs/advanced-walkthrough.md` quotes offsets and output from `examples/walkthrough/`, built
  with NDK 27.2.12479018. After changing the app or the phone binary, go through the steps
  again and run `trace.py`.
- The `edbg-mcp-count-sync` skill compares the stated number of tools with the
  running server, and covers the GitHub description.
- The GitHub release notes repeat security and usage advice; check them too
  (`gh release view`).
- Skills live in `.opencode/skills/`; each needs a matching symlink in
  `.claude/skills/`.
- The checked-in installer is Linux aarch64 and is the upstream v2.3.0 asset.
  The docs must not imply it runs on a plain x86-64 host; this host works only
  because aarch64 binfmt emulation is configured.
- The installer's OpenCode template writes flat `mcp.<name>`. The docs must
  recommend `opencode mcp add` or `mcp.servers` for OpenCode V2 rather than
  relying on the installer template.
- The release asset is a binary, not a zip.
- Every fenced command should be runnable as written from the repo root.
  Check paths, executable bits, and systemd `ExecStart` paths.
- No claim should outlive its build: hashes, tag/commit, device model, and
  kernel config are all build-specific.

## Security checks

- The bundled build must listen on loopback only (`./restore.sh status`). Confirm
  from the host that the phone's LAN, global IPv6 and link-local addresses refuse
  port 19810. Upstream builds listen on all of them; the docs must say so.
- `govulncheck` on the source shows which known Go vulnerabilities are reachable.
  Ignore paths through `doUpdate`: its flags are commented out in v2.3.0.
- `adb forward` is loopback on the host (`ss -ltnp | grep 19810` should show
  `127.0.0.1`) and does not restrict the device.
- Binaries are large executable blobs: compare hashes with the release asset
  when provenance matters, and never add secrets or tokens to config examples.
- A firewall mitigation must not break the adb path. Test loopback, LAN
  IPv4 and IPv6 separately, then remove the test rules.

## Report

Write the report to `reports/<date>-review.md` (gitignored). Lead with findings,
each with severity, file and line, and the command/output that proves it. Separate confirmed bugs, stale docs, and risks. Say explicitly
which checks were observed on the device and which were only static. If you
fixed something, re-run the full static plus runtime list and include the
results; do not describe a fix as verified without the output.
