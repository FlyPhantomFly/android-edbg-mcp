# How it works

android-edbg-mcp lets an AI client debug the native code of an Android app. You ask for
something in plain language, such as "stop when this function runs and show me its
arguments", and the client carries it out on your phone.

The debugger itself is [eDBG](https://github.com/ShinoLeah/eDBG), a separate project by
ShinoLeah. This repo supplies a patched build of it, and the scripts that get it onto
the phone, connect it to your computer and keep it running.

## The pieces

```text
Your computer                              Your phone
┌──────────────────────────┐               ┌──────────────────────────┐
│ MCP client               │               │ eDBG (runs as root)      │
│ (Claude Code, OpenCode)  │               │ listens on port 19810    │
│           │              │               │           │              │
│           ▼              │               │           ▼              │
│ 127.0.0.1:19810          │──── adb ─────▶│ kernel (eBPF uprobes)    │
│                          │    forward    │           │              │
│                          │               │           ▼              │
│                          │               │ the app you are debugging│
└──────────────────────────┘               └──────────────────────────┘
```

**The MCP client** is the program you type into. MCP, the Model Context Protocol, is a
standard way for AI programs to use outside tools. eDBG offers 22 of them, with names
like `attach`, `break` and `run`.

**The adb forward** is a tunnel. Anything sent to port 19810 on your computer comes out
at port 19810 on the phone. The client needs nothing else, so it behaves as if eDBG were
running locally.

**eDBG** runs on the phone as a background program, also called a daemon. It needs root
because it loads code into the kernel and reads other apps' memory.

**The app** is not modified, and no debugger is loaded into it.

## What happens at a breakpoint

A breakpoint is a place in the code where you want the app to pause.

Most debuggers use a system feature called `ptrace`, which ties the debugger to the app.
Apps can detect that easily. eDBG uses two kernel features instead:

- A **uprobe** tells the kernel to do something whenever a certain instruction in a
  certain file is reached.
- **eBPF** lets eDBG supply the small program that the kernel runs at that moment.

When the app reaches your breakpoint:

1. The kernel runs eDBG's small program.
2. That program records the CPU registers and pauses the process. The instruction at the
   breakpoint still finishes before the pause takes effect.
3. eDBG checks that the process belongs to your app. If not, it resumes it.
4. eDBG tells your client that the breakpoint was hit, and you can look around.
5. When you continue, eDBG resumes the app and waits for the next hit.

### Why system libraries are off limits

Notice the order above: the process is paused first and checked second. A uprobe belongs
to a *file*, so it fires in every process that uses that file.

That is harmless for a library only your app uses. But almost everything on the phone
uses a system library such as `libc.so`. A breakpoint on a common function there pauses
the whole system, including the commands eDBG needs to resume it, and only a reboot
helps. This has happened on a real phone. The build in this repo refuses such
breakpoints, but other builds of eDBG do not.

## What `restore.sh` does

A reboot, an unplugged cable or an adb restart breaks the chain between client and
phone. `restore.sh` goes through it from one end to the other and fixes what it finds:

1. It finds the phone and confirms that root works.
2. It copies eDBG to the phone if it is missing. A different version that is already
   there is left alone unless you say otherwise.
3. It starts eDBG if it isn't running.
4. It sets up the adb forward.
5. It sends a real MCP request and expects a proper answer.

If eDBG has the port open but doesn't answer several attempts, the script restarts it.

## What the watchdog does

The watchdog is optional. Every two minutes, a systemd timer on your computer runs
`edbg-bridge-check.sh`, which asks eDBG for a sign of life:

| What it finds | What it does |
|---|---|
| eDBG answers | Nothing |
| No answer | Runs `restore.sh`, which repairs the connection and restarts eDBG if it is frozen |
| eDBG answers, but its tools have been blocked for 200 seconds | Restarts eDBG |

The last case needs some patience because a blocked tool is often normal. Waiting for a
breakpoint can block the others for up to 90 seconds. Restarting eDBG ends the current
debugging session.

## One session at a time

eDBG has a single debugging session, and every connected client shares it. If two
clients are connected and one switches to another app, the other one is switched as
well.

Tools also run one at a time. While one client waits for a breakpoint, all other tool
calls queue up behind it, including `status`.

## Security

eDBG has no password, and whoever can reach it controls a debugger with root access. The
bundled build therefore accepts connections only from the phone itself. The adb forward
still works, because it arrives from inside the phone. Other apps on the phone can
connect too, so stop eDBG when you aren't using it.

Upstream's v2.3.0 build and versions of this repo before 1.2.0 accept connections from
the network. `./restore.sh status` tells you which kind you have, and
[Security](../usage.md#security) explains how to replace it.

## Words you will come across

| Word | Meaning |
|---|---|
| Native code | Code compiled for the processor, usually from C, C++ or Rust. On Android it is in `.so` files. eDBG debugs this, not Java or Kotlin |
| Library | A `.so` file, such as `libexample.so` |
| Package | An app's unique name, such as `com.example.app` |
| Breakpoint | A place in the code where the app should pause |
| Hit | The moment the app reaches a breakpoint |
| Offset | How far something is from the start of a library. Same for a given build of the library |
| Absolute address | Where something is in memory right now. Changes when the app restarts |
| Register | A small storage slot in the processor. On arm64, `x0` to `x7` hold a function's first arguments |
| Backtrace | The chain of function calls that led to the current point |
| Daemon | A program that runs in the background |
| Endpoint | The address a client connects to, here `http://127.0.0.1:19810/mcp` |
