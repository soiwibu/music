#!/usr/bin/env python3
"""CI: reads what the "local" self-test found (a music folder picked in the Mac app) and fails if the folder, the song or
its spot was lost after the web update / ⌘R, if anything started playing by itself, or if "Bỏ danh sách Local" did not
forget it.  check_local.py <local.json>"""
import json, sys

j = json.load(open(sys.argv[1]))
d = lambda k: j.get(k) if isinstance(j.get(k), dict) else {}
p, u, r, f = d("localPlayed"), d("localAfterUpdate"), d("localAfterReload"), d("localAfterForget")
tone, t, wrong = d("tone"), d("localAfterTone"), "): lệch tông" # (what the page notes for a wrong pitch)

def sec(s):
    try:
        m, x = str(s).split(":"); return int(m) * 60 + int(x)
    except Exception:
        return -99

saved = (p.get("last") or {}).get("pos", 0)

def same(s):
    return (s.get("rows") == p.get("rows") and s.get("title") == p.get("title") and '"local"' in str(s.get("folder"))
            and abs(sec(s.get("tCur")) - int(saved)) <= 1)

checks = {
    "folder picked: Local list with its 4 songs": '"local"' in str(p.get("folder")) and p.get("rows") == 4 and p.get("played") is True,
    "spot saved (song paused past 0:10)": saved >= 10,
    "after the update: same folder, song and spot": same(u),
    "after the update: nothing plays by itself": u.get("playing") is False,
    "app handed the folder back by itself": bool(j.get("localRefilled")) and not j.get("localRefillNoPanel"),
    "after ⌘R: same folder, song and spot": same(r),
    "after ⌘R: nothing plays by itself": r.get("playing") is False,
    "PEQ on for 25 s: plays, the pitch check stays quiet": tone.get("playing") is True and not any(wrong in l for l in tone.get("odd") or []) and tone.get("reopened") is False,
    "a wrong pitch: the app reopened by itself, Local music and song still there, paused where it was":
        any(wrong in l for l in t.get("log") or []) and t.get("rows") == p.get("rows") and t.get("title") == p.get("title")
        and 14 <= sec(t.get("tCur")) <= 32 and t.get("playing") is False,
    "\"Bỏ danh sách Local\": forgotten": f.get("rows") == 0 and j.get("localPicksLeft") == 0,
}
for k in ("localPlayed", "localAfterUpdate", "localAfterReload", "localAfterTone", "localAfterForget"):
    v = d(k); print(k + ":", json.dumps({x: v.get(x) for x in ("folder", "rows", "title", "tCur", "playing", "empty", "last")}, ensure_ascii=False))
print("tone:", json.dumps(tone, ensure_ascii=False))
print("app:", json.dumps({k: j.get(k) for k in ("localRefillCount", "localRefilled", "localRefillNoPanel", "localPicksLeft", "dacLog")}, ensure_ascii=False))
bad = [k for k, v in checks.items() if not v]
for k, v in checks.items(): print(("PASS " if v else "FAIL ") + k)
if bad:
    for k in ("localAfterUpdate", "localAfterTone", "localAfterForget"):
        print(k, "log:", json.dumps(d(k).get("log"), ensure_ascii=False)[:3000])
sys.exit(1 if bad else 0)
