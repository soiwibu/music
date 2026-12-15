#!/usr/bin/env python3
"""Test server for the app checks (copied from android/ci): serves a copy of the web app (pointed at this server instead of Google)
and a tiny fake Google Drive with a few songs. Usage: mock_drive.py PORT"""
import http.server, json, os, re, sys, tempfile, urllib.parse
import gen_flac

HERE = os.path.dirname(os.path.abspath(__file__))
SITE = os.environ.get("MOCK_SITE") or os.path.abspath(os.path.join(HERE, "..", ".."))  # (MOCK_SITE: another copy of the page, e.g. the previous version)
MEDIA = os.path.join(HERE, "media")
FOLDER = "application/vnd.google-apps.folder"
TREE = {
    "TESTROOT0000": {"name": "Test Library", "mimeType": FOLDER, "parent": None},
    "ALBUMA000000": {"name": "Album A", "mimeType": FOLDER, "parent": "TESTROOT0000"},
    "ALBUMB000000": {"name": "Album B", "mimeType": FOLDER, "parent": "TESTROOT0000"},
    "songA1000000": {"name": "01 Bai Mot.flac", "mimeType": "audio/flac", "parent": "ALBUMA000000", "file": "a1.flac"},
    "songA2000000": {"name": "02 Bai Hai.flac", "mimeType": "application/x-flac", "parent": "ALBUMA000000", "file": "a2.flac"},
    "songA3000000": {"name": "03 Bai Ba.flac", "mimeType": "audio/x-flac", "parent": "ALBUMA000000", "file": "a3.flac"},
    "coverA000000": {"name": "cover.jpg", "mimeType": "image/jpeg", "parent": "ALBUMA000000", "file": "ca.jpg"},
    "songB1000000": {"name": "01 Bai Opus.opus", "mimeType": "audio/ogg", "parent": "ALBUMB000000", "file": "b1.opus"},
    "coverB000000": {"name": "cover.jpg", "mimeType": "image/jpeg", "parent": "ALBUMB000000", "file": "cb.jpg"},
    # songs whose loudness (data per second) changes a lot, like big real FLACs: no SEEKTABLE / a full one / 3 points
    "ALBUMK000000": {"name": "Album K", "mimeType": FOLDER, "parent": "TESTROOT0000"},
    "songK1000000": {"name": "01 Bai K1.flac", "mimeType": "audio/flac", "parent": "ALBUMK000000", "gen": (None, "Bài K1 không seektable", 1)},
    "songK2000000": {"name": "02 Bai K2.flac", "mimeType": "audio/flac", "parent": "ALBUMK000000", "gen": ("dense", "Bài K2 seektable đủ", 2)},
    "songK3000000": {"name": "03 Bai K3.flac", "mimeType": "audio/flac", "parent": "ALBUMK000000", "gen": ("sparse", "Bài K3 seektable thưa", 3)},
    "coverK000000": {"name": "cover.jpg", "mimeType": "image/jpeg", "parent": "ALBUMK000000", "file": "ca.jpg"},
}
GEN = os.path.join(tempfile.gettempdir(), "myflac-gen")
os.makedirs(GEN, exist_ok=True)
for k, v in TREE.items():
    if "gen" in v:
        v["path"] = os.path.join(GEN, k + ".flac")
        with open(v["path"], "wb") as f: f.write(gen_flac.make(*v["gen"]))
    elif "file" in v: v["path"] = os.path.join(MEDIA, v["file"])
    if "path" in v: v["size"] = os.path.getsize(v["path"])

# On a Mac: the same K1 sound made by Apple's own tools (WAV, FLAC in CAF, Apple's FLAC, FLAC in MP4), to see which
# of these Apple's player seeks exactly; what Apple writes inside is printed to the log
import shutil, subprocess
if shutil.which("afconvert"):
    k1 = TREE["songK1000000"]["path"]
    wav = os.path.join(GEN, "k0.wav")
    made = {}
    try:
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", k1, wav], check=True)
        made["songK0000000"] = ("00 Bai K0.wav", "audio/wav", wav)
        for sid, name, mime, args in (("songK5000000", "05 Bai K5.caf", "audio/x-caf", ["-f", "caff", "-d", "flac"]),
                                      ("songK6000000", "06 Bai K6.flac", "audio/flac", ["-f", "flac", "-d", "flac"]),
                                      ("songK7000000", "07 Bai K7.m4a", "audio/mp4", ["-f", "m4af", "-d", "flac"])):
            out = os.path.join(GEN, name.split()[-1].lower())
            r = subprocess.run(["afconvert"] + args + [wav, out], capture_output=True, text=True)
            sys.stderr.write("afconvert %s -> %s: %s %s\n" % (args, out, r.returncode, r.stderr.strip()[:300]))
            if r.returncode == 0 and os.path.exists(out): made[sid] = (name, mime, out)
    except Exception as e:
        sys.stderr.write("afconvert failed: %r\n" % e)
    for sid, (name, mime, path) in made.items():
        TREE[sid] = {"name": name, "mimeType": mime, "parent": "ALBUMK000000", "path": path, "size": os.path.getsize(path)}
    def dump(path):
        d = open(path, "rb").read()
        out = ["%s %d bytes" % (os.path.basename(path), len(d))]
        if d[:4] == b"fLaC":
            p = 4
            while p + 4 <= len(d):
                h = d[p]; n = int.from_bytes(d[p + 1:p + 4], "big")
                out.append("  flac block type %d len %d%s" % (h & 0x7f, n, (" first18 " + d[p + 4:p + 4 + 54].hex()) if (h & 0x7f) == 3 else ""))
                p += 4 + n
                if h & 0x80: break
            out.append("  audio at %d" % p)
        elif d[:4] == b"caff":
            p = 8
            while p + 12 <= len(d):
                t = d[p:p + 4].decode("latin1"); n = int.from_bytes(d[p + 4:p + 12], "big", signed=True)
                body = d[p + 12:p + 12 + (n if n >= 0 else 64)]
                out.append("  caf chunk %s len %d: %s" % (t, n, body[:96].hex()))
                if n < 0: break
                p += 12 + n
        else:
            def boxes(a, b, depth):
                while a + 8 <= b:
                    n = int.from_bytes(d[a:a + 4], "big"); t = d[a + 4:a + 8].decode("latin1")
                    if n < 8: break
                    out.append("  " + "  " * depth + "box %s len %d %s" % (t, n, d[a + 8:a + 8 + 64].hex() if t in ("stsd", "dfLa", "fLaC", "stts", "stsz", "stco", "mdhd", "sgpd", "sbgp") else ""))
                    if t in ("moov", "trak", "mdia", "minf", "stbl", "udta"): boxes(a + 8, a + n, depth + 1)
                    a += n
            boxes(0, len(d), 0)
        sys.stderr.write("\n".join(out) + "\n")
    for sid, (name, mime, path) in made.items():
        try: dump(path)
        except Exception as e: sys.stderr.write("dump %s: %r\n" % (path, e))

def site_file(name, variant):
    p = os.path.join(SITE, name)
    data = open(p, "rb").read()
    if name in ("index.html", "sw.js"):
        s = data.decode("utf-8")
        s = s.replace("https://www.googleapis.com/drive/v3/files", "/drive/v3/files")
        if name == "index.html":
            s = re.sub(r'API_KEY: "[^"]*"', 'API_KEY: "test-key"', s)
            s = re.sub(r'CLIENT_ID: "[^"]*"', 'CLIENT_ID: "%s"' % ("1234-test.apps.googleusercontent.com" if variant == "signin" else ""), s)
            s = re.sub(r'DEFAULT_FOLDER: "[^"]*"', 'DEFAULT_FOLDER: "https://drive.google.com/drive/folders/TESTROOT0000"', s)
            s = re.sub(r'LIBRARIES: \[.*?\n  \]', 'LIBRARIES: [ { name: "TEST", link: "https://drive.google.com/drive/folders/TESTROOT0000" } ]', s, flags=re.S)
        data = s.encode("utf-8")
    return data

class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, fmt, *a): sys.stderr.write("%s\n" % (fmt % a))
    def send(self, code, body, ctype, extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Access-Control-Allow-Origin", "*")
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)
    def do_HEAD(self): self.do_GET()
    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.send_header("Content-Length", "0")
        self.end_headers()
    def do_GET(self):
        u = urllib.parse.urlparse(self.path); q = urllib.parse.parse_qs(u.query)
        path = u.path
        if path.startswith("/drive/v3/"):
            return self.drive(path[len("/drive/v3/"):], q)
        if path.startswith("/update/"): return self.update(path[len("/update/"):])
        variant = ""
        if path.startswith("/signin/"): variant = "signin"; path = path[len("/signin"):]
        name = path.lstrip("/") or "index.html"
        if "/" in name or not os.path.isfile(os.path.join(SITE, name)): return self.send(404, b"no", "text/plain")
        ctype = {"html": "text/html; charset=utf-8", "js": "text/javascript", "png": "image/png", "webmanifest": "application/manifest+json"}.get(name.rsplit(".", 1)[-1], "application/octet-stream")
        self.send(200, site_file(name, variant), ctype)
    # the app's own updates: a newer test build (CI makes it as android/ci/next.apk, version number in NEXT_VC)
    def update(self, rest):
        apk = os.path.join(HERE, "next.apk")
        if not os.path.isfile(apk): return self.send(404, b"no", "text/plain")
        if rest == "latest.json":
            import hashlib
            data = open(apk, "rb").read()
            info = {"versionCode": int(os.environ.get("NEXT_VC", "999999")), "name": "test", "notes": "Bản thử của CI.",
                    "url": "http://localhost:8080/update/go/next.apk", "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
            return self.send(200, json.dumps(info).encode(), "application/json")
        if rest == "go/next.apk": # like GitHub: the download link sends you on to the file
            self.send_response(302); self.send_header("Location", "/update/next.apk"); self.send_header("Content-Length", "0"); self.end_headers(); return
        if rest == "next.apk": return self.send(200, open(apk, "rb").read(), "application/vnd.android.package-archive")
        self.send(404, b"no", "text/plain")
    def drive(self, rest, q):
        if rest == "about":
            return self.send(200, json.dumps({"user": {"displayName": "Test", "emailAddress": "test@example.com"}}).encode(), "application/json")
        if rest == "files":
            m = re.match(r"'([^']+)' in parents", (q.get("q") or [""])[0])
            pid = m.group(1) if m else ""
            files = [dict(id=k, name=v["name"], mimeType=v["mimeType"], size=str(v.get("size", 0)), thumbnailLink="") for k, v in TREE.items() if v["parent"] == pid]
            return self.send(200, json.dumps({"files": files}).encode(), "application/json")
        fid = rest[len("files/"):] if rest.startswith("files/") else ""
        v = TREE.get(fid)
        if not v: return self.send(404, json.dumps({"error": {"code": 404, "errors": [{"reason": "notFound"}]}}).encode(), "application/json")
        if (q.get("alt") or [""])[0] != "media":
            return self.send(200, json.dumps(dict(id=fid, name=v["name"], mimeType=v["mimeType"], size=str(v.get("size", 0)), thumbnailLink="")).encode(), "application/json")
        data = open(v["path"], "rb").read()
        rng = self.headers.get("Range")
        m = re.match(r"bytes=(\d*)-(\d*)", rng or "")
        if m:
            a = int(m.group(1)) if m.group(1) else max(0, len(data) - int(m.group(2)))
            b = int(m.group(2)) if m.group(1) and m.group(2) else len(data) - 1
            b = min(b, len(data) - 1)
            if a >= len(data): return self.send(416, b"", "text/plain", {"Content-Range": "bytes */%d" % len(data)})
            return self.send(206, data[a:b + 1], v["mimeType"], {"Content-Range": "bytes %d-%d/%d" % (a, b, len(data)), "Accept-Ranges": "bytes"})
        self.send(200, data, v["mimeType"], {"Accept-Ranges": "bytes"})

if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
    http.server.ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
