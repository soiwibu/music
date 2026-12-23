# the CI fake Drive with Opus songs, slowed down like a phone network. server.py PORT SITE DIR
import sys, os, time, threading
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "macos", "ci"))
PORT, SITE, DIR = int(sys.argv[1]), sys.argv[2], sys.argv[3]
os.environ["MOCK_SITE"] = SITE
import mock_drive as M, http.server, urllib.parse
F = M.FOLDER
M.TREE.clear()
M.TREE.update({"TESTROOT0000": {"name": "T", "mimeType": F, "parent": None}, "ALBUMB000000": {"name": "Album B", "mimeType": F, "parent": "TESTROOT0000"}})
for n, f in enumerate(["one", "two", "pic", "short"]):
    p = os.path.join(DIR, f + ".opus")
    M.TREE["song%s000000" % f.ljust(5, "x")] = {"name": "0%d %s.opus" % (n + 1, f), "mimeType": "audio/ogg", "parent": "ALBUMB000000", "path": p, "size": os.path.getsize(p)}
M.TREE["coverB000000"] = {"name": "cover.jpg", "mimeType": "image/jpeg", "parent": "ALBUMB000000", "path": os.path.join(M.MEDIA, "cb.jpg"), "size": 1000}
BPS, LAT = float(os.environ.get("BPS", "1.5e6")), float(os.environ.get("LAT", "0.6"))
class H(M.H):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path == "/lab.html": return self.send(200, open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "lab.html"), "rb").read(), "text/html")
        self.media = "alt=media" in self.path
        if self.media: sys.stderr.write("%.2f %s %s\n" % (time.time() % 1000, u.path[-12:], self.headers.get("Range"))); sys.stderr.flush(); time.sleep(LAT)
        M.H.do_GET(self)
    def end_headers(self):
        super().end_headers()
        if getattr(self, "media", False):
            raw = self.wfile
            class W:
                def write(s, b):
                    for i in range(0, len(b), 32768): raw.write(b[i:i + 32768]); raw.flush(); time.sleep(32768 / BPS)
                def flush(s): raw.flush()
                closed = False
            if not isinstance(raw, W): 
                self.send_response = self.send_response
                self._raw = raw; self.wfile = W()
    def handle_one_request(self):
        if getattr(self, "_raw", None): self.wfile = self._raw; self._raw = None
        try: super().handle_one_request()
        except (BrokenPipeError, ConnectionResetError): self.close_connection = True
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
