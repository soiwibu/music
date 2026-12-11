#!/usr/bin/env python3
"""Prints the Mac app's performance numbers (PerfTest.swift) and fails only when a run did not finish."""
import json, sys

ok = True
for path in sys.argv[1:]:
    try:
        p = json.load(open(path))["perf"]
    except Exception as e:
        print("FAIL no numbers in %s: %s" % (path, e)); ok = False; continue
    print("== %s" % path)
    print("opening: page loaded %.0f ms, song list on screen %.0f ms (%s rows)" % (p.get("loadedMs", -1), p.get("rowsMs", -1), p.get("rows")))
    if "peq" in p: print("whole-Mac PEQ:", json.dumps(p["peq"], ensure_ascii=False))
    if "pausedAudio" in p: print("paused:", p["pausedAudio"])
    for ph in p.get("phases", []):
        per = ph.get("per", {})
        parts = ", ".join("%s %.1f%% %.0f MB" % (k, v["cpuPct"], v["mb"]) for k, v in sorted(per.items()))
        print("  %-44s CPU %5.1f%%  memory %5.0f MB   [%s]" % (ph["name"], ph["cpuPct"], ph["mb"], parts))
    if not p.get("phases"): print("FAIL no phases measured"); ok = False
sys.exit(0 if ok else 1)
