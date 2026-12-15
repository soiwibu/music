#!/usr/bin/env python3
"""CI: after the output device switches its sample rate (DacRate), every way the app plays must keep its true speed (a wrong
speed is a pitch change): plain players at 44.1k and 96k and a player through an AudioContext made before the switch.
The contexts' own clocks are only printed: right after a switch they run off for a moment, which is why the page never asks
for a switch once the PEQ engine (an AudioContext) exists; the device then stays at that engine's rate.
check_dac.py <dac.json>"""
import json, sys

j = json.load(open(sys.argv[1]))
rows = j.get("dacSpeeds") or []
bad = []
for r in rows:
    sp = r.get("speeds") if isinstance(r.get("speeds"), dict) else {}
    print("asked %-7s nominal %-7s %s | %s" % (r.get("asked"), r.get("nominal"), json.dumps(sp, ensure_ascii=False), r.get("msg")))
    if "firstTry" in r: print("        (measured %s times; first try: %s)" % (r.get("tries"), json.dumps(r["firstTry"], ensure_ascii=False)))
    for k in ("el44", "el96", "peq44"):
        v = sp.get(k)
        if not isinstance(v, (int, float)) or not (0.97 <= v <= 1.03):
            bad.append("%s after asking %s: %s" % (k, r.get("asked"), v))
print("available:", json.dumps(rows[0].get("available") if rows else None))
print("log:", json.dumps(j.get("dacLog"), ensure_ascii=False))
if not rows: bad.append("no results")
for b in bad: print("FAIL " + b)
if not bad: print("PASS every player keeps its speed through the rate changes")
sys.exit(1 if bad else 0)
