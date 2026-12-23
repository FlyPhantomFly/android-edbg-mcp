# Getting started

This guide takes you from a fresh clone to a working connection between your AI
client and a debugger running on your phone. You don't need to have used eDBG or
MCP before. You should be comfortable running commands in a terminal.

If you'd rather know what all the pieces are first, read
[How it works](how-it-works.md) and come back.

## What you need

**A phone** that has:

- a 64-bit ARM processor (arm64)
- root access, for example through KernelSU
- kernel 5.10 or newer, with eBPF and uprobes enabled
- USB debugging turned on

**A computer** with `adb`, `curl`, `git`, Bash and the GNU core utilities. Most Linux
distributions include all of these except `adb`, which is part of Android's platform
tools. The scripts are developed and tested on Linux.

**An MCP client**, such as Claude Code, OpenCode or Codex. This is the program you
will talk to.

Only debug apps you wrote or have permission to examine.

## Step 1: Check the phone

Plug the phone in and run:

```bash
adb devices
```

You should see one line ending in `device`. If it says `unauthorized`, unlock the
phone and accept the USB debugging prompt.

If more than one device is listed, choose the phone by its serial number (the first
column). Emulators count as devices too.

```bash
export ANDROID_SERIAL=<serial>
```

This lasts until you close the terminal, and `adb` and the scripts in this repo both
respect it.

Now check root and the kernel version:

```bash
adb shell "su -c 'id -u'"
adb shell uname -r
```

The first command should print `0`. If it doesn't, open your root manager on the phone
and allow root for the shell. The second should start with `5.10` or something higher.

## Step 2: Start the bridge

```bash
git clone https://github.com/FlyPhantomFly/android-edbg-mcp.git
cd android-edbg-mcp
./restore.sh
```

The script copies eDBG to the phone if it isn't there, starts it, connects a port on
your computer to it, and checks that it answers. When it has worked, you will see this
near the end:

```text
[ok] MCP endpoint reachable at http://127.0.0.1:19810/mcp
```

You can run `./restore.sh` as often as you like. It only repairs what is broken. If you
see `[FAIL]` instead, look the message up in
[Troubleshooting](../usage.md#troubleshooting).

To see the state of everything without changing anything:

```bash
./restore.sh status
```

A healthy, unused bridge looks like this (your serial and pid will differ):

```text
device:   <serial> (root ok)
daemon:   running, pid 16123
command:  /data/local/tmp/eDBG --mcp --prefer uprobe --mcp-port 19810
listens:  phone loopback only
forward:  tcp:19810
endpoint: HTTP 200
session:  idle
```

If `listens` says `every phone interface`, the phone has an older or different build
that other machines on the network can reach. Replace it with the bundled one:

```bash
EDBG_FORCE_PUSH=1 ./restore.sh restart
```

## Step 3: Connect your client

Claude Code:

```bash
claude mcp add --transport http edbg http://127.0.0.1:19810/mcp
```

This adds eDBG for the folder you are in. Put `--scope user` after `add` to have it in
every project.

OpenCode:

```bash
opencode mcp add edbg --global --url http://127.0.0.1:19810/mcp
```

For anything else, see [Client configuration](../usage.md#client-configuration).

Restart the client if it was already open. Then ask it:

> Use the edbg tools to check the debugger status.

It should call the `status` tool and tell you that no target is selected. That is the
right answer at this point: everything is connected, and you haven't picked an app yet.

## Step 4: Keep it running (optional)

The connection drops when you unplug or reboot the phone. Running `./restore.sh` again
fixes it. If you use Linux with systemd, a watchdog can do that for you:

```bash
./install-units.sh
```

It checks the bridge every two minutes and repairs it when needed. If you chose a phone
with `ANDROID_SERIAL` in step 1, the installer remembers it. To remove the watchdog
later, see [Automation](../usage.md#automation).

The watchdog runs from this folder, so run the installer again if you move it.

## Turning it off

```bash
./restore.sh stop
```

If the watchdog is installed, it will start eDBG again within about two minutes. Stop
the watchdog first if you want eDBG to stay off:

```bash
systemctl --user stop edbg-mcp-watch.timer
```

The timer comes back at your next login. To turn it off for good, use
`systemctl --user disable --now edbg-mcp-watch.timer` and
`systemctl --user disable edbg-mcp-restore.service`.

## Next

[Your first debugging session](debugging-guide.md) shows how to stop an app at a
function and look at what it is doing.
