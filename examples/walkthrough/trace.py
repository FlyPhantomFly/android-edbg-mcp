#!/usr/bin/env python3
"""Log calls to the example app's note function through the eDBG MCP server.

Part of docs/advanced-walkthrough.md. Needs only Python's standard library and a
running bridge. Like any client it takes over the shared debugging session, so close
yours first. To trace another function, change the constants and describe().
"""
import json
import sys
import urllib.request

URL = "http://127.0.0.1:19810/mcp"
PACKAGE, LIBRARY = "com.example.walkthrough", "libnotes.so"
ENTRY = "0x4984"               # the function's first instruction
RETURNS = ["0x4990", "0x49d8"]  # every ret in it
CALLS = 6                      # stop after this many

session = None


def post(method, params=None, notify=False):
    """Send one JSON-RPC message and return its result."""
    global session
    body = {"jsonrpc": "2.0", "method": method}
    if params is not None:
        body["params"] = params
    if not notify:
        body["id"] = 1
    headers = {"Content-Type": "application/json", "Accept": "application/json"}
    if session:
        headers["Mcp-Session-Id"] = session
    request = urllib.request.Request(URL, json.dumps(body).encode(), headers)
    with urllib.request.urlopen(request, timeout=100) as reply:  # a wait can take 90 s
        session = reply.headers.get("Mcp-Session-Id") or session
        text = reply.read()
    return json.loads(text)["result"] if text.strip() else None


def tool(name, key="data", **arguments):
    """Call a debugger tool and return part of its answer, or stop with its error."""
    result = post("tools/call", {"name": name, "arguments": arguments})
    answer = json.loads(result["content"][0]["text"])
    if not answer["ok"]:
        sys.exit(f"{name}: {answer['message']}")
    return answer[key]


def describe():
    """At the entry: read the note's id, the first field of the struct in x0."""
    return "note %d" % tool("examine", address="x0", length_or_type="int")["value"]


def main():
    post("initialize", {"protocolVersion": "2025-03-26", "capabilities": {},
                        "clientInfo": {"name": "trace", "version": "1"}})
    post("notifications/initialized", notify=True)
    if tool("status", key="state")["target_selected"]:
        sys.exit("someone is already debugging; quit that session first")
    tool("attach", package=PACKAGE, library=LIBRARY)
    try:
        for offset in [ENTRY, *RETURNS]:
            tool("break", address=offset)
        hit = tool("run", timeout_ms=20000).get("first_stop")
        open_calls, done = {}, 0  # one unfinished call per thread
        while hit and done < CALLS:
            thread = hit["tid"]
            if hit["virtual_offset"] == ENTRY:
                open_calls[thread] = describe()
            elif thread in open_calls:
                registers = {r["name"]: r["value"] for r in tool("info_register")["registers"]}
                value = int(registers["x0"], 16) & 0xFFFFFFFF
                value -= (value >> 31) << 32  # the function returns a signed 32-bit int
                print(f"thread {thread}: {open_calls.pop(thread)} -> {value}", flush=True)
                done += 1
            hit = tool("continue", timeout_ms=20000).get("stop")
        if not hit:
            print("no hit within 20 seconds")
    finally:
        tool("quit")


if __name__ == "__main__":
    try:
        main()
    finally:
        if session:  # the server keeps connections until they are closed
            urllib.request.urlopen(urllib.request.Request(
                URL, headers={"Mcp-Session-Id": session}, method="DELETE"), timeout=5)
