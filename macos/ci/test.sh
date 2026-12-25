#!/bin/bash
# CI only: installs the fresh build, runs its self test (page, sign-in answers, links), lets it update itself to the
# "next" build from a local feed, and checks the new one opened by itself.  test.sh <build> <next build>
set -uo pipefail
BUILD=$1; NEXT=$2
ROOT=$(pwd); R="$ROOT/ci-out"; mkdir -p "$R"
APPS="$HOME/TestApps"; rm -rf "$APPS"; mkdir -p "$APPS"; cp -R out/MyFLAC.app "$APPS/"
SIZE=$(stat -f %z out-next/MyFLAC.zip); SHA=$(shasum -a 256 out-next/MyFLAC.zip | cut -d' ' -f1)
echo "{\"build\": $NEXT, \"version\": \"test\", \"notes\": \"CI\", \"url\": \"http://127.0.0.1:8099/MyFLAC.zip\", \"size\": $SIZE, \"sha256\": \"$SHA\"}" > out-next/latest.json
python3 macos/ci/mock.py 8099 out-next 2> "$R/mock.log" & MOCK=$!
# (Python looks its own address up before it listens: over 15 s on some CI Macs, and the app's calls ran out meanwhile)
T0=$SECONDS; for i in $(seq 1 120); do curl -s -m 2 -o /dev/null http://127.0.0.1:8099/ && break; sleep 0.5; done; echo "test server ready after $((SECONDS - T0)) s"
MYFLAC_SELFTEST="$R/selftest.json" MYFLAC_TOKEN_URL=http://127.0.0.1:8099/token MYFLAC_UPDATE_URL=http://127.0.0.1:8099/latest.json \
  "$APPS/MyFLAC.app/Contents/MacOS/MyFLAC" > "$R/app.log" 2>&1 & APP=$!
for i in $(seq 1 150); do kill -0 $APP 2>/dev/null || break; sleep 1; done
kill $APP 2>/dev/null && echo "app did not finish in time" >> "$R/app.log"
sleep 10
NEWB=$(defaults read "$APPS/MyFLAC.app/Contents/Info.plist" CFBundleVersion 2>/dev/null || echo none)
RUNNING=$(pgrep -f "$APPS/MyFLAC.app/Contents/MacOS/MyFLAC" | head -1)
screencapture -x "$R/screen.png" || true
[ -n "$RUNNING" ] && kill "$RUNNING"
kill $MOCK 2>/dev/null
cat "$R/app.log" | tail -40
echo "--- selftest.json"; cat "$R/selftest.json"
python3 - "$R/selftest.json" "$NEXT" "$NEWB" "${RUNNING:-}" <<'PY'
import json, sys
j = json.load(open(sys.argv[1])); nxt, newb, running = sys.argv[2], sys.argv[3], sys.argv[4]
p = j.get("page", {}) if isinstance(j.get("page"), dict) else {}
RO, FULL = "https://www.googleapis.com/auth/drive.readonly", "https://www.googleapis.com/auth/drive"
checks = {
  "page opened": str(p.get("href", "")).startswith("https://soiwibu.github.io/music/"),
  "app bridge in page": p.get("native") is True,
  "media keys (mediaSession)": p.get("mediaSession") is True,
  "sound starts without a click": p.get("played") == "yes",
  "storage kept": p.get("localStorage") is True,
  "Home Screen tip hidden": p.get("tipHidden") is True,
  # no grey title bar: page runs up to the top, a strip where the bar was moves the window, the page keeps that room free
  "no title bar, window still drags": (lambda t: t.get("transparent") is True and t.get("titleHidden") is True and t.get("fullSize") is True and t.get("stripOnTop") is True
      and 20 <= (t.get("bar") or 0) <= 60 and t.get("strip") == [0, 0, t["box"][0], t["bar"]] and t.get("web") == t.get("box"))(j.get("titleBar") or {}),
  "page keeps room under the window buttons": p.get("sat") == "%spx" % (j.get("titleBar") or {}).get("bar"),
  "service worker registered": p.get("swReg") is True,
  "quiet renewal w/o key -> login_required": j.get("quietNoKey") == "error=login_required",
  "quiet renewal with key -> new pass": str(j.get("quietWithKey", "")).startswith("access_token="),
  # had=1 is written only when the page takes a pass; the live page may already have tried Drive with the fake token (401) and emptied tok
  "page took the pass": isinstance(j.get("gauthAfter"), dict) and (j["gauthAfter"].get("tok") == "MOCKTOKEN" or j["gauthAfter"].get("had") == 1),
  "refused key -> login_required": j.get("quietRefused") == "error=login_required",
  "refused key dropped": j.get("keyAfterRefused") == "nil",
  # the page asks for the full Drive permission (hearts): the window once when the key has less; quiet renewals never open it
  "sign-in plans by permission": [r[3] for r in (j.get("authPlans") or [])] == ["login_required", "window", "refresh", "refresh", "window", "refresh", "refresh", "refresh", "refresh"],
  "sign-in window asks for one permission": j.get("authAsks") == [FULL, FULL, RO, FULL],
  "kept key remembers its permissions": j.get("keptScope") == [FULL, RO] and j.get("keptScopeAgain") == [FULL, RO] and j.get("oldKeyScope") == [RO],
  "other sites stay out": j.get("externalStayed") == "soiwibu.github.io",
  "updater installed next build": str(j.get("updated")) == nxt and newb == nxt,
  "updated app opened again": bool(running),
}
info = {k: p.get(k) for k in ("swControl", "flac", "opus", "caf", "worklet", "fullscreen", "appVer", "ua", "signInScreen", "sat")}
info["titleBar"] = j.get("titleBar")
print("info:", json.dumps(info, ensure_ascii=False))
bad = [k for k, v in checks.items() if not v]
for k, v in checks.items(): print(("PASS " if v else "FAIL ") + k)
sys.exit(1 if bad else 0)
PY
