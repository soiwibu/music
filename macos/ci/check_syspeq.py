#!/usr/bin/env python3
"""CI: judges the whole-Mac PEQ check (SysPeqTest.swift) against the page's own math (pagemath.js runs the page's code).
check_syspeq.py <syspeq.json> <index.html> [codesign -d -r- output]"""
import json, os, subprocess, sys

j = json.load(open(sys.argv[1])).get("sp") or {}
page = sys.argv[2]
dr = open(sys.argv[3]).read() if len(sys.argv) > 3 and os.path.exists(sys.argv[3]) else ""
HERE = os.path.dirname(os.path.abspath(__file__))
checks, info = [], []
def check(name, ok, detail=""):
    checks.append((name, bool(ok), detail))

env = j.get("env") or {}
print("env:", json.dumps({k: v for k, v in env.items() if k != "processes"}, ensure_ascii=False))
print("processes:", json.dumps([p for p in env.get("processes", []) if p.get("out") or p.get("pid") == env.get("pid")], ensure_ascii=False)[:1500])

# the signature keeps macOS's permission across updates (it names the app, not this one build)
if dr:
    check("signed so the permission survives updates", 'designated => identifier "io.github.soiwibu.myflac"' in dr, dr.strip().splitlines()[-1] if dr.strip() else "")

# 1. math against the page
prof = j.get("ciProfile") or {}
resp = j.get("response") or []
coefs = j.get("coefs") or []
inp = {"coefs": [{"b": r["b"], "fs": r["fs"]} for r in coefs],
       "resp": [{"fs": r["fs"], "f": r["f"], "preamp": prof.get("preamp", 0), "bands": prof.get("bands", [])} for r in resp]}
p = subprocess.run(["node", os.path.join(HERE, "pagemath.js"), page], input=json.dumps(inp), capture_output=True, text=True)
if p.returncode != 0:
    check("page math runs in node", False, p.stderr[-500:])
    pm = {"coefs": [], "resp": []}
else:
    pm = json.loads(p.stdout)
worst, kinds, nulls = 0.0, 0, 0
for r, k in zip(coefs, pm["coefs"]):
    a = r.get("k")
    if (a is None) != (k is None):
        kinds += 1; info.append("pass-through differs: %s fs %s: app %s page %s" % (r["b"], r["fs"], a, k)); continue
    if a is None: nulls += 1; continue
    worst = max(worst, max(abs(x - y) for x, y in zip(a, k)))
check("filter numbers = the page's (%d bands, %d pass through)" % (len(coefs), nulls), len(coefs) >= 500 and kinds == 0 and worst < 1e-12 and len(pm["coefs"]) == len(coefs), "worst %.2e" % worst)
werr = 0.0
for r, want in zip(resp, pm["resp"]):
    werr = max(werr, abs(r["db"] - want))
check("the engine's sound = the page's curve (12 freqs x 3 rates)", len(resp) == 36 and len(pm["resp"]) == 36 and werr < 0.02, "worst %.4f dB" % werr)
sw, hard = j.get("switch") or {}, j.get("switchHard") or {}
steady = max(sw.get(k, 0) for k in ("steadyA", "steadyB", "steadyC", "steadyD")) if sw else 0
print("switch:", json.dumps(sw), "\nwithout fade:", json.dumps(hard))
# (a click is a jump many times the tone's own sample-to-sample change; the new profile's filters settling in its 50 ms fade
# move a little more than the steady tone, exactly as in the page's worklet)
check("no click: profile switch fades, slider and preamp glide", sw and sw.get("finite") == 1 and sw.get("resets") == 0 and steady > 0
      and all(sw.get(k, 9) <= 3 * steady for k in ("switch", "slider", "preamp")),
      "steady %.4f, switch %.4f, slider %.4f, preamp %.4f (hard switch %.4f)" % (steady, sw.get("switch", -1), sw.get("slider", -1), sw.get("preamp", -1), hard.get("switch", -1)))
sc = j.get("smallChange") or {}
check("one slider in place, a new profile fades", sc == {"oneSlider": True, "twoBands": False, "typeChange": False, "bandAdded": False}, json.dumps(sc))

# 2. the page
def boxes(k):
    v = j.get(k)
    return v if isinstance(v, list) else []
b0 = boxes("boxesStart")
check("switch in the PEQ tab and the player panel, Mac words, no mode buttons",
      len(b0) == 2 and {b.get("id") for b in b0} == {"peqSys", "eqSys"} and all(not b["hidden"] and b["label"] == "Áp dụng cho cả máy Mac" for b in b0),
      json.dumps(b0, ensure_ascii=False))
en = j.get("enabled") or {}
check("the page's profile reaches the app", en.get("cfgMatches") is True, str(en.get("cfg"))[:300])
b1 = boxes("boxesOn")
check("both switches on, mode buttons hidden", len(b1) == 2 and all(b["checked"] and b["mode"] == "none" for b in b1), json.dumps(b1, ensure_ascii=False))

live = env.get("live") is True
if live:
    check("running for the whole Mac", en.get("running") is True and (en.get("status") or {}).get("active") is True,
          json.dumps({k: en.get(k) for k in ("device", "rate", "tap", "status")}, ensure_ascii=False))
    check("page says it runs", all(b["txt"].startswith("Đang chạy cho mọi âm thanh trên Mac.") for b in b1), b1[0]["txt"] if b1 else "")
    # 3. live: another app's tones come out with the curve; the page's own tone too
    base = {round(x["f"]): x.get("db") for x in (j.get("base") or {}).get("levels", [])}
    def live_check(key, label, freqs=None):
        m = j.get(key) or {}
        lv = m.get("levels") or []
        rate = m.get("rate") or 0
        bad, rows = [], []
        want = []
        if rate:
            q = {"coefs": [], "resp": [{"fs": rate, "f": x["f"], "preamp": prof.get("preamp", 0), "bands": prof.get("bands", [])} for x in lv]}
            pp = subprocess.run(["node", os.path.join(HERE, "pagemath.js"), page], input=json.dumps(q), capture_output=True, text=True)
            want = json.loads(pp.stdout)["resp"] if pp.returncode == 0 else []
        for x, w in zip(lv, want):
            b = base.get(round(x["f"]))
            if b is None or x.get("db") is None: bad.append(x["f"]); continue
            got = x["db"] - b
            rows.append("%g Hz %+.2f (want %+.2f)" % (x["f"], got, w))
            if abs(got - w) > 0.5: bad.append(x["f"])
        check(label, lv and len(want) == len(lv) and not bad, "; ".join(rows) + ("" if not m.get("error") else " error " + m["error"]))
    print("baseline:", json.dumps(j.get("base"), ensure_ascii=False)[:800])
    live_check("on", "another app's sound comes out with the profile's curve (within 0.5 dB)")
    bw, ow = (j.get("baseWeb") or {}).get("db"), (j.get("onWeb") or {}).get("db")
    q = {"coefs": [], "resp": [{"fs": (j.get("on") or {}).get("rate") or 48000, "f": 1000, "preamp": prof.get("preamp", 0), "bands": prof.get("bands", [])}]}
    pp = subprocess.run(["node", os.path.join(HERE, "pagemath.js"), page], input=json.dumps(q), capture_output=True, text=True)
    w1k = json.loads(pp.stdout)["resp"][0] if pp.returncode == 0 else 99
    check("MyFLAC's own music (WebKit) goes through it too", bw is not None and ow is not None and abs((ow - bw) - w1k) <= 0.5,
          "web tone %s -> %s dB, change %s, want %+.2f" % (bw, ow, None if bw is None or ow is None else round(ow - bw, 2), w1k))
    rc = j.get("rateChange") or {}
    if rc.get("skipped"):
        info.append("rate change skipped: " + rc["skipped"])
    else:
        check("output switches sample rate: built again at the new rate", rc.get("running") is True and abs((rc.get("peqRate") or 0) - (rc.get("to") or -1)) < 1, json.dumps(rc, ensure_ascii=False))
        live_check("onRate", "after the rate change: still the right curve")
    oa = (j.get("offAgain") or {}).get("levels") or []
    check("switched off: the sound comes back untouched", oa and base.get(1000) is not None and abs(oa[0]["db"] - base[1000]) <= 0.5,
          "1 kHz %s vs before %s" % (oa[0].get("db") if oa else None, base.get(1000)))
else:
    info.append("LIVE PART SKIPPED: macOS permission here is %r (CI could not grant it)" % env.get("perm"))

dn = j.get("denied") or {}
dst = dn.get("status") or {}
check("permission taken away: nothing taken (no silent Mac), the page shows the Settings button",
      dn.get("running") is False and dst.get("perm") == "denied" and dn.get("taps") == 0 and all(b["set"] for b in (dn.get("boxes") or [])) and len(dn.get("boxes") or []) == 2,
      json.dumps(dn, ensure_ascii=False)[:400])
if live:
    check("permission back: runs again", (j.get("allowedAgain") or {}).get("running") is True, json.dumps(j.get("allowedAgain"), ensure_ascii=False))
off = j.get("off") or {}
check("switch off in the page: stops, nothing left", off.get("running") is False and off.get("on") is False and off.get("taps") == 0
      and all(not b["checked"] for b in (off.get("boxes") or [])), json.dumps(off, ensure_ascii=False)[:300])
# no loud jump in the ears when the sound moves to headphones (OutputGuard.swift)
gk = j.get("guardKinds") or []
check("which outputs count as headphones", bool(gk) and all(r[1] == r[2] for r in gk), json.dumps([r for r in gk if r[1] != r[2]] or len(gk)))
gr = j.get("guardRamp") or {}
check("whole-Mac PEQ on a new output: starts quiet, rises over 1.5 s",
      bool(gr) and gr["0.05"] < -27 and -24 < gr["0.375"] < -20 and -17 < gr["0.75"] < -13 and -9.5 < gr["1.125"] < -5.5 and abs(gr["1.6"]) < 0.2 and abs(gr["1.9"]) < 0.2,
      json.dumps({k: round(v, 2) for k, v in gr.items()}))
gl = j.get("guardLive") or {}
if "afterLoud" in gl:
    check("headphones set loud: lowered to half; quieter: left alone; put back after",
          abs(gl["afterLoud"] - 0.5) < 0.01 and abs(gl["afterQuiet"] - 0.3) < 0.01 and abs(gl["restored"] - gl["orig"]) < 0.01 and "left alone" in str(gl.get("asIs")),
          json.dumps(gl, ensure_ascii=False)[:400])
else:
    info.append("volume part skipped: this Mac's output has no volume macOS can set (%s)" % json.dumps(gl, ensure_ascii=False)[:200])
gs = j.get("guardSwitch") or {}
if isinstance(gs, dict) and gs.get("setTo") == 0:
    check("the Mac's output really changes: the app notices by itself and checks the new one, and the way back",
          any("output changed: MyFLAC CI Headphones" in x for x in gs.get("seen", [])) and any("output changed" in x for x in gs.get("back", [])) and gs.get("nowDefault") is True,
          json.dumps(gs, ensure_ascii=False)[:500])
else:
    info.append("output switch part skipped: %s" % json.dumps(gs, ensure_ascii=False)[:200])
check("nothing left at the end", j.get("tapsLeft") == 0 and j.get("resets", 0) == 0, "taps %s, filter resets %s" % (j.get("tapsLeft"), j.get("resets")))

print("log:", json.dumps(j.get("log"), ensure_ascii=False))
for i in info: print("NOTE " + i)
for n, ok, d in checks: print(("PASS " if ok else "FAIL ") + n + ("  [" + d + "]" if d else ""))
sys.exit(0 if all(ok for _, ok, _ in checks) else 1)
