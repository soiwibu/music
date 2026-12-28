set -u; mkdir -p lab/out
cp lab/scene.swift macos/Sources/LabScene.swift
python3 - <<'P'
p='macos/Sources/SelfTest.swift'; s=open(p).read()
s=s.replace('        if ENV["MYFLAC_SCENARIO"] == "dac"','        if ENV["MYFLAC_SCENARIO"] == "resize" { after(3) { self.resizeLab() }; return }\n        if ENV["MYFLAC_SCENARIO"] == "dac"',1); open(p,'w').write(s)
p='macos/Sources/AppDelegate.swift'; s=open(p).read()
s=s.replace('    var firstLoad = true\n','    var firstLoad = true\n    var labLive: [Double] = []\n    func windowWillStartLiveResize(_ n: Notification) { labLive.append(Date().timeIntervalSince1970) }\n    func windowDidEndLiveResize(_ n: Notification) { labLive.append(-Date().timeIntervalSince1970) }\n',1); open(p,'w').write(s)
P
BUILD=9999 VERSION=lab OUT=$PWD/out macos/build.sh > lab/out/build.txt 2>&1 || { tail -40 lab/out/build.txt; exit 1; }
swiftc -O lab/drag.swift -o lab/drag || exit 1
mkdir -p "$RUNNER_TEMP/old"; cp *.png *.webmanifest "$RUNNER_TEMP/old/"; git show "$OLDREF:index.html" > "$RUNNER_TEMP/old/index.html"; git show "$OLDREF:sw.js" > "$RUNNER_TEMP/old/sw.js"
P=8380
mkdir -p "$RUNNER_TEMP/slow"; cp *.png *.webmanifest sw.js "$RUNNER_TEMP/slow/"; sed "s/MS = 380/MS = 3800/; s/sideIn \.38s/sideIn 3.8s/; s/sideOut \.38s/sideOut 3.8s/; s/miniIn \.38s/miniIn 3.8s/; /html.sz-/s/\.2s ease-in/2s ease-in/" index.html > "$RUNNER_TEMP/slow/index.html"; grep -c "3.8s" "$RUNNER_TEMP/slow/index.html"
for S in slow; do
  P=$((P+1)); D=$PWD; [[ $S = old* ]] && D="$RUNNER_TEMP/old"; [ $S = slow ] && D="$RUNNER_TEMP/slow"
  DRIVE=public node lab/server.mjs $P "$D" & M=$!; sleep 2
  rm -f lab/ready
  [ $S = newdark ] && osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to true" ; LAB_READY=$PWD/lab/ready MYFLAC_SELFTEST=$PWD/lab/out/$S.json MYFLAC_SCENARIO=resize MYFLAC_START_URL=http://localhost:$P/ out/MyFLAC.app/Contents/MacOS/MyFLAC > lab/out/$S.log 2>&1 & A=$!
  for i in $(seq 1 90); do [ -f lab/ready ] && break; sleep 1; done
  screencapture -v -V 26 lab/out/$S.mov & sleep 3
  sleep 18
  sleep 1; screencapture -x lab/out/$S-end.png
  for i in $(seq 1 60); do kill -0 $A 2>/dev/null || break; sleep 1; done; kill $A 2>/dev/null; kill $M
done
ls -la lab/out
python3 - <<'P'
import json
for s in ("slow",):
    try: j=json.load(open(f"lab/out/{s}.json"))
    except Exception as e: print(s,e); continue
    f=j.get("frames"); print(s,"tiles",j.get("tiles"),"screen",j.get("screen"),"live",j.get("live"),"edge",j.get("edge"))
    if not isinstance(f,dict): print(f); continue
    f=f["f"]; g=[b[0]-a[0] for a,b in zip(f,f[1:]) if a[1]!=b[1]]; g.sort(); n=len(g)
    print(s,"frames while resizing",n,"median gap",g[n//2] if n else None,"p90",g[int(n*.9)] if n else None,"max",g[-1] if n else None,"widths",min(x[1] for x in f),max(x[1] for x in f))
P
true
# 2
# with the late-resize fix
