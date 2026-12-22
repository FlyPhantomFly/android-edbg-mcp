"""Mock MCP endpoint: mock_mcp.py STATUS LOGFILE [TARGET]. Prints its port.

TARGET is what edbg://runtime/status reports: idle (default), attached, or none
to answer that resource with an error.
"""
import http.server
import json
import sys

STATUS, LOG = int(sys.argv[1]), sys.argv[2]
TARGET = sys.argv[3] if len(sys.argv) > 3 else "idle"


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
        body = b"{}"
        if request["method"] == "resources/read" and TARGET != "none":
            body = json.dumps({"result": {"contents": [{"text": "eDBG MCP status\n" + status_text()}]}}).encode()
        self.send_response(STATUS)
        self.send_header("Mcp-Session-Id", "abc")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_DELETE(self):
        self.note("DELETE " + self.headers["Mcp-Session-Id"])
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
