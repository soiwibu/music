"""check_full.py full.json : the full screen player covers the screen in one motion and the window comes back as it was"""
import json, sys
j = json.load(open(sys.argv[1])); bad = []
def need(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok: bad.append(what)
start = j["start"]
for k in ("in1", "out1", "in2", "out2", "lost"):
    s, into = j[k], k.startswith("in"); page = s["page"]; path = page["path"]
    steps = len({p[3] for p in path}); gap = max([b[0] - a[0] for a, b in zip(path, path[1:])] or [0])
    # (how evenly the cover moves is only printed: a CI Mac can stand still for a second)
    print(k, "frame", s["frame"], "page", page["size"], "class", repr(page["page"]), "cover widths seen", steps, "longest gap", gap, "ms")
    need(("np-full" in page["page"]) == into and "np-fly" not in page["page"] and "np-see" not in page["see"], k + ": the page is in the right state")
    need(s["frame"] == (s["screen"] if into else start["frame"]), k + (": the window covers the screen" if into else ": the window is back in its place"))
    need(s["titled"] != into and s["strip"] != into and s["level"] == 0 and s["alpha"] == 1 and s["opaque"], k + ": window style")
    need(s["key"] and s["keysToPage"], k + ": keys go to the page")
    need(s["windows"] == start["windows"], k + ": no picture left behind")
    need(page["sat"] == ("0px" if into else start["page"]["sat"]), k + ": room for the window buttons")
sys.exit(1 if bad else 0)
