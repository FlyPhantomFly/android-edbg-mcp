# Advanced walkthrough

This walkthrough takes one small app from "I don't know why it does that" to an answer.
You will find a function that has no name, read a structure from memory, catch the
function's return value, change the app's data while it runs, and finish with a script that
does the watching for you.

It assumes you have done [Your first debugging session](debugging-guide.md). Everything
below was run on a real phone, and the output is copied from it. Your addresses, process
numbers and thread numbers will differ.

You can ask your client for each step in plain language. Because exact values matter more
here, the steps also show the tool call it should make, like this:

```text
examine  address=x0  length_or_type=24
```

## The example app

The app is in [`examples/walkthrough/`](../examples/walkthrough/). It opens two scrambled
notes every two seconds and logs the result. One of them is locked. The goal is to find out
what "locked" means in the code, and to read the note anyway.

To build it you need the Android SDK (build-tools 35 or newer and one platform), an NDK, a
Java JDK and `zip`:

```bash
export ANDROID_HOME=<path to your SDK>
export ANDROID_NDK="$ANDROID_HOME/ndk/27.2.12479018"
examples/walkthrough/build.sh
adb install examples/walkthrough/build/walkthrough.apk
```

NDK 27.2.12479018 gives the offsets shown here. Another version works too, but the offsets
will be different, so read them from your own disassembly in step 1.

Turn the phone's screen on, unlock it, and keep it on while you work. Android suspends apps
that are not in front, and a suspended app never reaches a breakpoint. Then start the app
and look at its log:

```bash
adb shell am start com.example.walkthrough/android.app.NativeActivity
adb logcat -s walkthrough
```

```text
I walkthrough: note 1: Buy milk
I walkthrough: note 7 is locked
```

The app shows a blank screen. That is all it has. Press Ctrl+C to leave the log.

Try not to read `notes.c` yet. With most apps you won't have the source.

## 1. Find a function that has no name

List what the library makes public, as in the first guide:

```bash
cd examples/walkthrough/build
readelf -W --dyn-syms lib/arm64-v8a/libnotes.so | grep FUNC | grep -v UND
```

```text
     9: 0000000000004880   104 FUNC    GLOBAL DEFAULT   13 ANativeActivity_onCreate
```

Only the function that Android calls to start the app. The interesting one has no name, so
you need another way in. A good one is something the function's result is used for. Here, the
app logs a message right after it tries to open a note, and calls to *imported* functions
keep their names. Look for the calls to the log function:

```bash
"$ANDROID_NDK"/toolchains/llvm/prebuilt/*/bin/llvm-objdump -d --no-show-raw-insn \
  lib/arm64-v8a/libnotes.so | grep -B8 'log_print@plt>$'
```

The second match shows what comes before the "is locked" message:

```text
    495c:      	mov	x1, sp
    4960:      	mov	x0, x19
    4964:      	bl	0x4984 <ANativeActivity_onCreate+0x104>
    4968:      	ldr	w3, [x19]
    496c:      	tbz	w0, #0x1f, 0x4940 <ANativeActivity_onCreate+0xc0>
    ...
    497c:      	bl	0x4a60 <__android_log_print@plt>
```

`bl` calls a function, here the one at `0x4984`. It gets two arguments: `x0`, and `x1`, which
is a place on the stack (`sp`). The `tbz` after it tests the top bit of the result, which is
the sign bit. In other words: "if the result is negative, log that the note is locked".

Ignore the label `<ANativeActivity_onCreate+0x104>`. The disassembler has no name for this
function, so it counts from the last name it knows.

Now read the function itself. Run the same `llvm-objdump` command without the `grep` and
scroll to `4984`:

```text
    4984:      	ldr	w8, [x0, #0x4]
    4988:      	cbz	w8, 0x4994
    498c:      	mov	w0, #-0x1
    4990:      	ret
    4994:      	ldr	w8, [x0, #0x10]
    ...
    49b4:      	strb	w9, [x1, x8]
    ...
    49d4:      	ldr	w0, [x0, #0x10]
    49d8:      	ret
```

Even this little says a lot:

- `x0` points to a structure. The number at `+4` decides what happens.
- If that number isn't zero, the function returns `-1` at `0x4990`.
- Otherwise it writes bytes to where `x1` points, and returns the number at `+0x10`. That
  looks like a length.
- It has two `ret` instructions. To see every result, you need a breakpoint on both.

That is a theory. The next steps check it.

A disassembler such as Ghidra gives you the same information more comfortably, and can show
where a piece of text is used. For a real app, that is the better tool.

## 2. Make sure you have the right file

You built this app a minute ago, so you can skip this step now. For any other app it is worth
the time: offsets from a different version stop you in the wrong place, and nothing warns you.

Copy the app from the phone, take the library out, and compare the build IDs:

```bash
adb shell pm path com.example.walkthrough
adb pull <path from the previous command, without "package:"> installed.apk
unzip -p installed.apk lib/arm64-v8a/libnotes.so > installed.so
readelf -n installed.so | grep 'Build ID'
readelf -n lib/arm64-v8a/libnotes.so | grep 'Build ID'
```

If a library has no build ID, compare the files with `sha256sum`.

## 3. Stop at the start of the function

```text
attach  package=com.example.walkthrough  library=libnotes.so
break   address=0x4984
run     timeout_ms=20000
```

```text
Breakpoint hit.
Breakpoint ID: 0
PID/TID: 9141/9189
Location: libnotes.so+0x4984 (file 0x984)
```

`PID` is the app's process and `TID` is the thread that got there.

The two numbers in `Location` are the virtual offset and the file offset. You will usually
only need the first. If you ever need the library's start address in memory, subtract the
virtual offset from `pc`.

### Follow one thread

Two threads use this function, one for each note. Ask for `info_thread` to see their names:

```text
{"index": 13, "name": "background", "tid": 9188}
{"index": 14, "name": "reader", "tid": 9189, "is_current": true}
```

If you see only one of them, the other hasn't started yet. Continue once and ask again.

To stop only for `reader`, add a filter by name:

```text
thread    action=name  value=reader
continue  timeout_ms=8000
```

Three things to know about thread filters:

- They choose which stops you are told about. The whole app still pauses briefly for the
  others.
- `cancel_run` keeps them and `quit` clears them. A filter by name still works after the app
  restarts. A filter by index (`action=add`) doesn't, because it belongs to a thread that no
  longer exists.
- When two threads arrive at the same moment, a filtered session can miss a stop. In our tests
  that happened in 2 of 26 runs. Don't conclude anything from a single missing stop. Continue
  and watch the next call.

## 4. Read a structure

You are at the first instruction, so `x0` still holds the first argument. Read 24 bytes
there:

```text
examine  address=x0  length_or_type=24
```

```text
0700000001000000  b466e65c7d000000
1e0000005a000000
```

arm64 stores numbers with the lowest byte first, so `07000000` is 7. Split the bytes the way
the code uses them. `ldr w8` reads four bytes, and `ldr x9` reads eight:

| Offset | Bytes | Value | Meaning |
|---|---|---|---|
| `+0x00` | `07000000` | 7 | The note's number, the same as in the log |
| `+0x04` | `01000000` | 1 | The number that decides. Not zero, so: locked |
| `+0x08` | `b466e65c7d000000` | `0x7d5ce666b4` | An address: the scrambled text |
| `+0x10` | `1e000000` | 30 | The length |
| `+0x14` | `5a000000` | `0x5a` | Used while unscrambling, so probably a key |

To follow the pointer, let eDBG read it as one, then look at what is there:

```text
examine  address=x0+0x8  length_or_type=ptr
examine  address=0x7d5ce666b4  length_or_type=30
```

```text
0e33397d2d2f0113  07430f001f47011a  |.39}-/...C...G..|
4a1e02090b1d5005  1a1654181703      |.J.....P...T...|
```

Not readable, as expected. The function would have to unscramble it first.

## 5. Catch the return value

Set a breakpoint on both `ret` instructions and continue:

```text
break     address=0x4990
break     address=0x49d8
continue  timeout_ms=8000
```

The app stops at `0x4990`. `info_register` shows:

```text
x0 = 0xffffffff
```

A 32-bit `-1`. The theory holds: note 7 has a 1 at `+4`, and the function gives up early.

This works even when the caller is a system library, where you can't set a breakpoint.

## 6. Change the app's mind

Now set the `locked` number to zero and see what the function does. Timing matters here.

**When the app stops, the instruction at the breakpoint has already run.** The registers show
the values from just before it, but the processor is one step further. The very first
instruction of our function, at `0x4984`, is the one that reads the `locked` number. If you
stop there and change the number, this call has already read the old one. The write succeeds,
and the function still returns `-1`.

So stop earlier, at the call in `0x4964`. `x0` already points to the note, and nothing has
been read from it yet. Turn off breakpoint 0 as well, since you don't need it any more:

```text
break               address=0x4964
disable_breakpoint  id=0
continue            timeout_ms=8000
```

Check that the stop is at `0x4964`. If it is somewhere else, continue until it is. Then read
the old value, so that you could put it back, and write the new one:

```text
examine       address=x0+0x4  length_or_type=4
write_memory  address=x0+0x4  hex=00000000
continue      timeout_ms=8000
```

`write_memory` takes the bytes in memory order. To write the number 1, you would use
`01000000`.

This time the app stops at the *other* `ret`, `0x49d8`, and `x0` is `0x1e`: 30, the length.
The function never changed `x1`, so it still points to the text it just wrote:

```text
examine  address=x1  length_or_type=str
```

```text
The spare key is under the mat
```

### Save it to a file

```text
dump  address=x1  length=30  file=/data/local/tmp/note7.txt
```

The file is on the phone. Copy it to your computer:

```bash
adb pull /data/local/tmp/note7.txt
```

For text this is only practice. It becomes useful when an app unpacks something large, such as
a picture or a configuration file: stop at the `ret`, and save the result.

## 7. Let the app run on

```text
cancel_run
```

This resumes the app but keeps your target and breakpoints. The log now shows the change:

```text
I walkthrough: note 1: Buy milk
I walkthrough: note 7: The spare key is under the mat
```

You changed the app's memory, not its files. After a restart, including the one that `run`
does, the note is locked again.

When you are done, finish the session:

```text
quit
```

## 8. Watch it from a script

Stepping through by hand is good for understanding a function once. To see how it is called
over time, let a script do it. eDBG speaks plain JSON over HTTP, so it needs no special
library.

[`trace.py`](../examples/walkthrough/trace.py) sets the breakpoints from this walkthrough,
reads the note's number at the start of each call, and prints the return value at the end:

```bash
cd ../../..    # back to the top of the repo, if you are still in build/
python3 examples/walkthrough/trace.py
```

```text
thread 4596: note 1 -> 8
thread 4597: note 7 -> -1
thread 4596: note 1 -> 8
thread 4597: note 7 -> -1
thread 4596: note 1 -> 8
thread 4597: note 7 -> -1
```

It is short enough to read in one go, and these parts are worth copying:

- **It matches starts and ends by thread.** Two calls can overlap, so "the next `ret`" may
  belong to the other thread.
- **It checks `status` first**, because all clients share one session.
- **It always calls `quit`**, even after an error. Otherwise the app could stay paused.
- **It closes its connection.** eDBG keeps every connection until it is closed or restarted.

If you built the app with another NDK, change `ENTRY` and `RETURNS` at the top. To trace
your own app, change `PACKAGE`, `LIBRARY` and `describe()` too.

A breakpoint pauses the whole app each time, so don't put one on a function that runs hundreds
of times a second. Choose one closer to the event you care about.

## Clean up

```bash
adb uninstall com.example.walkthrough
adb shell "su -c 'rm /data/local/tmp/note7.txt'"
```

eDBG also keeps a copy of the library in
`/data/local/tmp/edbg-libs/com.example.walkthrough/`. You can delete that folder while no
session is active.

## What to take to your own app

1. Start from something you can see, such as a log message, an error text or a network call,
   and work backwards to the function that decides.
2. Write down what you expect before you set the breakpoint. A surprise is then useful.
3. Check the build ID before you trust an offset.
4. Break at the start for the arguments and at every `ret` for the result.
5. To change something the function reads, stop before the instruction that reads it.
6. If hits stop coming, look at the phone first. Is the screen on, and is the app in front?

For the limits of each tool, see the [reference](../usage.md#talking-to-the-debugger).
