# Your first debugging session

This guide shows how to pause an app when it reaches a function, look at the function's
arguments, and finish cleanly. It assumes the bridge is running and your client is
connected. If not, start with [Getting started](getting-started.md).

You can ask your client for each step in plain language. The tool names are here so that
you can follow what it is doing and notice when something is off.

## Before you start

- **`run` restarts the app.** Anything unsaved in it is lost.
- **Only set breakpoints in the app's own libraries.** One in a system library such as
  `libc.so` can freeze the whole phone.
  [Here is why](how-it-works.md#why-system-libraries-are-off-limits).
- **There is only one session.** If `status` shows an app you didn't choose, someone
  else, or another client of yours, may be using the debugger.

## 1. Find the function

You need `unzip` and `readelf` for this step. `readelf` is part of the `binutils` package.

eDBG needs to know *where* to stop, and that is a number: the function's **virtual
offset** in its library. You get it from the library file on your computer.

First, find the app's files on the phone:

```bash
adb shell pm path com.example.app
```

This prints one or more APK files. Native libraries are in the main one (`base.apk`) or
in a separate one with `arm64_v8a` in its name. Copy it to your computer and unpack the
libraries:

```bash
adb pull <path from the previous command, without "package:"> app.apk
unzip app.apk 'lib/arm64-v8a/*' -d app
```

Then list the functions that the library makes public:

```bash
readelf -W --dyn-syms app/lib/arm64-v8a/libexample.so | grep FUNC
```

The long number after the colon is the virtual offset, in hexadecimal. Write it with `0x`
in front and drop the leading zeros: `0000000000001234` becomes `0x1234`. Skip the lines
marked `UND`, which are functions the library borrows from elsewhere. Functions called
from Java often have names that start with `Java_`, which makes them a good first target.

Many functions have no public name. To find those you need a disassembler such as Ghidra
or IDA. These tools often show addresses that start from a base other than zero. Subtract
that base to get the virtual offset. Ghidra, for example, usually adds `0x100000`.

An offset is only valid for the exact library you looked at. After an app update, look it
up again.

## 2. Choose the app

> Attach edbg to com.example.app, library libexample.so.

This calls `attach`. It only selects the target; the app isn't started or paused yet. The
app must be installed, and a library inside an APK has to be the arm64 version.

If eDBG finds several libraries with the same name, it lists them. Attach again with the
full path of the one you want.

## 3. Set a breakpoint

> Set a breakpoint at offset 0x1234.

This calls `break`. The reply shows where the breakpoint ended up, including
`virtual_offset`. Check that it is the number you asked for.

Another of the app's libraries works too, written as `libother.so+0x1234`.

## 4. Start the app and wait

> Run the app and wait up to 20 seconds for the breakpoint.

This calls `run`, which closes the app, starts it again and waits. If the function only
runs when you do something, such as pressing a button, do it on the phone now.

One of two things happens:

- **The breakpoint is hit.** The app is paused and looks frozen on the phone. That is
  normal. Go on to step 5.
- **The time runs out.** This isn't an error. The app is still running and the breakpoint
  is still active. Ask the client to keep waiting, which calls `wait_stop`. Don't use
  `run` again, because that would restart the app.

A single wait lasts 90 seconds at most. Short waits are more comfortable, because nothing
else can be done with the debugger while one is in progress.

## 5. Look around

While the app is paused, you can ask questions such as:

| Ask for | Tool | What you learn |
|---|---|---|
| "Show the registers" | `info_register` | The values in the processor, including the arguments |
| "Show the backtrace" | `backtrace` | Which functions led here. If the result isn't useful, ask for `fp` mode |
| "Read the text at x1" | `examine` with type `str` | The text that `x1` points to |
| "Show 64 bytes at x0" | `examine` with a length | Raw memory |
| "Disassemble from here" | `list` | The next instructions |
| "List the threads" | `info_thread` | The app's threads and which one stopped |

At the first instruction of a function, `x0` holds the first argument, `x1` the second,
and so on up to `x7`. Floating-point arguments are passed elsewhere and aren't shown.

Functions called from Java (the `Java_...` ones) receive two extra arguments first. `x0`
is the JNI environment and `x1` is the Java object or class, so the arguments you are
interested in start at `x2`. A Java `String` arrives as a reference, not as text, so
reading it with `str` won't show its contents.

For memory, you can use a register (`x0`, `sp+0x10`, `pc`), a full address taken from an
earlier reply, or an offset in a library, such as `0x1234` or `libexample.so+0x1234`.
Offsets need the build from version 1.3.2 of this repo or newer; older ones can read the
wrong place.

In a disassembly, the number in `<...>` after a branch, as in
`CBZ X0, 7100fa67c0<libexample.so+0x47c0>`, is an offset you can use for a breakpoint.
This needs version 1.3.3 of this repo or newer. Older ones can show a wrong number there
when the app keeps its library inside the APK.

When the app stops, the instruction at the breakpoint has already run, although the
registers show the values from just before it. This matters when you change memory: to
affect what an instruction reads, stop at an earlier one.

### Seeing what a function returns

There is no "step" or "run until return" tool over MCP. Use a second breakpoint instead:

1. When the function is hit at its first instruction, ask for the backtrace in its default
   mode. The line marked `#01` is the caller. Its second number is the virtual offset of
   the call, and the library name follows it.
2. Add 4 to that offset. This is where the function will return to: a call at `0x20980`
   returns to `0x20984`.
3. If the library belongs to the app, set a breakpoint there, adding the library name if it
   isn't the one you attached to. If it is a system library such as `libart.so`, don't.
   Find the function's own `ret` instruction in your disassembler and set the breakpoint
   on that instead. A function can have more than one.
4. Continue. At the next stop, `x0` holds the return value.

If the function is used from several places or threads, check that the stop you get
belongs to the call you were following.

### When the reported offset looks wrong

You may set a breakpoint at `0x2ad20` and see a hit reported at `0x24d20`. The stop is
real, but the label is wrong. This means the phone runs a build of eDBG from before
version 1.3.1 of this repo, which doesn't notice that a library moved when the app
restarted. The offsets in `list` and in the `fp` backtrace are wrong too. Registers and
the default backtrace are still right.

To install the bundled build, finish your session and run:

```bash
EDBG_FORCE_PUSH=1 ./restore.sh restart
```

## 6. Continue or finish

> Continue to the next hit.

This calls `continue`, which resumes the app and waits again.

When you are done:

> Quit the debugging session.

This calls `quit`. It resumes the app, clears your breakpoints and leaves eDBG running for
next time. Always finish this way, or the app may stay paused.

To stop waiting but keep your breakpoints for another try, ask for `cancel_run` instead.

## Changing or saving memory

Two tools deserve extra care:

- `write_memory` changes the running app. A wrong value can crash it. Read the original
  bytes first so that you can put them back.
- `dump` saves a piece of memory to a file **on the phone**, as root. It overwrites an
  existing file without asking. Use a new name under `/data/local/tmp/` and copy the file
  with `adb pull`. Memory that can't be read appears as zeros, without a warning.

## When the breakpoint is never hit

Go through these in order:

1. **Did the code run at all?** Repeat the action in the app, or try a function that is
   sure to run.
2. **Is the phone's screen on and the app in front?** Android suspends apps in the background,
   and a suspended app never reaches a breakpoint. Hits can also stop in the middle of a
   session when the screen turns off. Wake the phone, open the app and use `wait_stop`.
3. **Is the offset right?** Check that you subtracted the disassembler's base and that
   your library comes from the installed version of the app.
4. **Is the app still running?** Ask for `status`. If the process status is `exited`, the
   app crashed or closed itself. `adb logcat` may show why. Call `cancel_run` before you
   try again.
5. **Is a thread filter set?** With a filter, hits in other threads are ignored. Ask to
   list the thread filters. You can only do this while the app is stopped, but `quit`
   always clears them.
6. **Does it ever hit?** Try an instruction a little further into the function. Not every
   instruction can carry a probe.

Connection problems are covered in [Troubleshooting](../usage.md#troubleshooting).

## More detail

- [Advanced walkthrough](advanced-walkthrough.md): a complete investigation, with an example
  app you can build
- [Tool reference](../usage.md#talking-to-the-debugger): all 22 tools and their limits
- [How it works](how-it-works.md): what goes on behind the scenes
