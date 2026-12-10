"""CI only: stands in for Google's token server and for the GitHub update feed. python3 mock.py <port> <folder>"""
import http.server, json, os, sys, urllib.parse
PORT, DIR = int(sys.argv[1]), sys.argv[2]
seen = {"refresh": 0}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): sys.stderr.write("mock: " + (a[0] % a[1:]) + "\n")
    def send(self, code, body, ctype="application/json"):
        self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        f = urllib.parse.parse_qs(self.rfile.read(n).decode())
        if self.path == "/token" and f.get("grant_type") == ["refresh_token"]:
            seen["refresh"] += 1
            if seen["refresh"] == 1 and f.get("refresh_token") == ["TEST-REFRESH"]:
                return self.send(200, json.dumps({"access_token": "MOCKTOKEN", "expires_in": 3599, "token_type": "Bearer",
                    "scope": "https://www.googleapis.com/auth/drive.readonly"}).encode())
            return self.send(400, b'{"error":"invalid_grant"}')
        self.send(404, b"{}")
    def do_GET(self):
        p = os.path.join(DIR, os.path.basename(self.path.split("?")[0]))
        if not os.path.isfile(p): return self.send(404, b"{}")
        self.send(200, open(p, "rb").read(), "application/json" if p.endswith(".json") else "application/zip")
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
