"""Mock MCP endpoint: mock_mcp.py STATUS LOGFILE. Prints the port it bound."""
import http.server
import sys

STATUS, LOG = int(sys.argv[1]), sys.argv[2]


class Handler(http.server.BaseHTTPRequestHandler):
    def note(self, text):
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(text + "\n")

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        self.note("POST")
        self.send_response(STATUS)
        self.send_header("Mcp-Session-Id", "abc")
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

    def do_DELETE(self):
        self.note("DELETE " + self.headers["Mcp-Session-Id"])
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
