#!/usr/bin/env python3
"""Prints the Mac app's performance numbers (PerfTest.swift): the page before (old-*.json) and now (new-*.json), side by
side. Fails only when the run with today's page did not finish.  check_perf.py <folder>"""
import json, os, sys

d = sys.argv[1]
def load(name):
    try: return json.load(open(os.path.join(d, name)))["perf"]
    except Exception: return None

ok = True
old_ref = open(os.path.join(d, "old-ref.txt")).read().strip() if os.path.exists(os.path.join(d, "old-ref.txt")) else ""
print("page before: %s" % (old_ref[:7] or "none"))
for run in ("first", "again"):
    o, n = load("old-%s.json" % run), load("new-%s.json" % run)
    if not n: print("FAIL no numbers for today's page (%s)" % run); ok = False; continue
    print("== %s opening" % ("first" if run == "first" else "later"))
    def op(p): return "page loaded %5.0f ms, song list %5.0f ms" % (p.get("loadedMs", -1), p.get("rowsMs", -1)) if p else "-"
    print("  opening      before: %s" % op(o)); print("  opening      now:    %s" % op(n))
    if n.get("peq"): print("  whole-Mac PEQ:", json.dumps(n["peq"], ensure_ascii=False))
    ob = {ph["name"]: ph for ph in (o or {}).get("phases", [])}
    for ph in n.get("phases", []):
        b = ob.get(ph["name"])
        def fmt(x):
            if not x: return "-"
            per = ", ".join("%s %.1f%%" % (k, v["cpuPct"]) for k, v in sorted(x.get("per", {}).items()))
            return "CPU %5.1f%%  memory %4.0f MB  [%s]" % (x["cpuPct"], x["mb"], per)
        print("  %-42s before: %s" % (ph["name"], fmt(b)))
        print("  %-42s now:    %s" % ("", fmt(ph)))
    if not n.get("phases"): print("FAIL no phases measured"); ok = False
sys.exit(0 if ok else 1)
