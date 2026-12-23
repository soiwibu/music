# the CI fake Drive with Opus songs, slowed down like a phone network. server.py PORT SITE DIR
import json, sys, os, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "macos", "ci"))
PORT, SITE, DIR = int(sys.argv[1]), sys.argv[2], sys.argv[3]
os.environ["MOCK_SITE"] = SITE
import mock_drive as M, http.server, urllib.parse
F = M.FOLDER
M.TREE.clear()
M.TREE.update({"TESTROOT0000": {"name": "T", "mimeType": F, "parent": None}, "ALBUMB000000": {"name": "Album B", "mimeType": F, "parent": "TESTROOT0000"}})
for n, f in enumerate(["one.opus", "two.opus", "pic.opus", "short.opus", "big.flac", "thin.flac"]):
    p = os.path.join(DIR, f)
    f, ext = f.split(".")
    if not os.path.exists(p): continue
    M.TREE["song%s000000" % f.ljust(5, "x")] = {"name": "0%d %s.%s" % (n + 1, f, ext), "mimeType": "audio/ogg" if ext == "opus" else "application/x-flac", "parent": "ALBUMB000000", "path": p, "size": os.path.getsize(p)}
M.TREE["coverB000000"] = {"name": "cover.jpg", "mimeType": "image/jpeg", "parent": "ALBUMB000000", "path": os.path.join(M.MEDIA, "cb.jpg"), "size": 1000}
BPS, LAT = float(os.environ.get("BPS", "1.5e6")), float(os.environ.get("LAT", "0.6"))
DRIVER = b"<script>" + open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "driver.js"), "rb").read() + b"</script>"
LOG = b"""
self.addEventListener("fetch", e => { if (/stream/.test(e.request.url)) fetch("/report?sw", { method: "POST", body: JSON.stringify([Date.now() % 1e6, e.request.url.slice(-60), e.request.headers.get("range")]) }); });
"""
site = M.site_file
M.site_file = lambda name, v: site(name, v) + (DRIVER if name == "index.html" else LOG if name == "sw.js" else b"")
class H(M.H):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path == "/lab.html": return self.send(200, open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "lab.html"), "rb").read(), "text/html")
        if u.path == "/sizes": return self.send(200, json.dumps({v["name"][3:-5]: v["size"] for v in M.TREE.values() if v["name"].endswith(".opus")}).encode(), "application/json")
        self.media = "alt=media" in self.path
        if self.media: sys.stderr.write("%.2f %s %s\n" % (time.time() % 1000, u.path[-12:], self.headers.get("Range"))); sys.stderr.flush(); time.sleep(LAT)
        M.H.do_GET(self)
    def do_POST(self):
        b = self.rfile.read(int(self.headers["Content-Length"])).decode()
        with open(os.path.join(os.environ.get("OUT", "."), "report.txt"), "a") as f: f.write("%d %s %s\n" % (PORT, self.path.split("?")[1], b))
        self.send(200, b"ok", "text/plain")
    def end_headers(self):
        super().end_headers()
        if getattr(self, "media", False):
            raw = self.wfile
            class W:
                def write(s, b):
                    for i in range(0, len(b), 32768): raw.write(b[i:i + 32768]); raw.flush(); time.sleep(32768 / BPS)
                def flush(s): raw.flush()
                def close(s): raw.close()
                closed = False
            self._raw = raw; self.wfile = W()
    def handle_one_request(self):
        if getattr(self, "_raw", None): self.wfile = self._raw; self._raw = None
        try: super().handle_one_request()
        except (BrokenPipeError, ConnectionResetError): self.close_connection = True
http.server.ThreadingHTTPServer(("", PORT), H).serve_forever()
