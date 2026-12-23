"""Mock MCP endpoint: mock_mcp.py STATUS LOGFILE [TARGET [PORT]].

Prints its port, which is a free one unless PORT is given.

TARGET is what edbg://runtime/status reports: idle (default), attached, or none
to answer that resource with an error. Three more make the server misbehave:
stuck (tool calls never answer), busy (they take two seconds) and frozen (the
first three requests get no answer, like a hung server that is then restarted).
"""
import http.server
import json
import sys
import time
import uuid

STATUS, LOG = int(sys.argv[1]), sys.argv[2]
TARGET = sys.argv[3] if len(sys.argv) > 3 else "idle"
initialized = set()
posts = []


def status_text():
    if TARGET == "attached":
        return "Target Selected: true\nTarget Stopped: true\nPackage: com.example.app\nLibrary: libx.so\n"
    return "Target Selected: false\nTarget Stopped: false\nPackage: (none)\nLibrary: (none)\n"


class Handler(http.server.BaseHTTPRequestHandler):
    def note(self, text):
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(text + "\n")

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.note(request["method"])
        posts.append(1)
        if (TARGET == "frozen" and len(posts) <= 3) or (TARGET == "stuck" and request["method"] == "tools/call"):
            time.sleep(10)
            self.close_connection = True
            return
        if TARGET == "busy" and request["method"] == "tools/call":
            time.sleep(2)
        body = b"{}"
        # Each client gets its own session, so one cannot end another's.
        session = uuid.uuid4().hex if request["method"] == "initialize" else None
        if request["method"] == "notifications/initialized":
            initialized.add(self.headers["Mcp-Session-Id"])
        elif request["method"] != "initialize" and self.headers["Mcp-Session-Id"] not in initialized:
            # The real server answers this with HTTP 200 and a JSON-RPC error.
            request["method"] = ""
            body = b'{"error":{"code":-32002,"message":"session is not initialized"}}'
        if request["method"] == "resources/read" and TARGET != "none":
            body = json.dumps({"result": {"contents": [{"text": "eDBG MCP status\n" + status_text()}]}}).encode()
        self.send_response(STATUS)
        if session:
            self.note("SESSION " + session)
            self.send_header("Mcp-Session-Id", session)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_DELETE(self):
        initialized.discard(self.headers["Mcp-Session-Id"])
        self.note("DELETE " + self.headers["Mcp-Session-Id"])
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


port = int(sys.argv[4]) if len(sys.argv) > 4 else 0
server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
print(server.server_port, flush=True)
server.serve_forever()
