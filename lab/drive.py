# WebDriver: drive.py mac|ios OUT.json  (servers: 8080 new, 8081 old)
import json, sys, time, urllib.request, os
KIND, OUT, DIR = sys.argv[1], sys.argv[2], sys.argv[3]
B = "http://localhost:4444"
def call(m, p, b=None, t=240):
    r = urllib.request.Request(B + p, method=m, data=None if b is None else json.dumps(b).encode(), headers={"Content-Type": "application/json"})
    try: return json.load(urllib.request.urlopen(r, timeout=t))["value"]
    except urllib.error.HTTPError as e: raise Exception(e.read().decode()[:500])
caps = {"browserName": "Safari"} if KIND == "mac" else {"browserName": "Safari", "platformName": "iOS", "safari:useSimulator": True, "safari:deviceType": "iPhone"}
res = {}
def save(): json.dump(res, open(OUT, "w"), indent=1, ensure_ascii=False)
for i in range(4):
    try: s = call("POST", "/session", {"capabilities": {"alwaysMatch": caps}}, 500); break
    except Exception as e: print("session", e, flush=True); time.sleep(5)
res["caps"] = s["capabilities"]; S = "/session/" + s["sessionId"]
js = lambda c, *a: call("POST", S + "/execute/sync", {"script": c, "args": list(a)})
def click(css): e = call("POST", S + "/element", {"using": "css selector", "value": css}); call("POST", S + "/element/" + list(e.values())[0] + "/click", {})
size = {f: os.path.getsize(DIR + "/" + f + ".opus") for f in ("one", "two", "pic", "short")}
def wait(c, t=60):
    e = time.time() + t
    while time.time() < e:
        try:
            v = js("return " + c)
            if v: return v
        except Exception as x: print("wait", x, flush=True)
        time.sleep(0.25)
    return None
try:
    for name, f, q, seeks in (("quick", "one", 1, [100, 30.25, 170.5]), ("whole", "two", 0, [100, 30.25, 170.5]), ("quickpic", "pic", 1, [20]), ("wholepic", "pic", 0, []), ("short", "short", 1, [5])):
        call("POST", S + "/url", {"url": "http://localhost:8080/lab.html"}); wait("window.isReady")
        js("setup(arguments[0], arguments[1], arguments[2]); window.seeks = arguments[3]", "song%s000000" % f.ljust(5, "x"), size[f], q, seeks)
        click("#go"); wait("window.R.done || window.R.err", 100)
        res[name] = js("return window.R"); save(); print(name, json.dumps({k: v for k, v in res[name].items() if k != "ev"}), flush=True)
    HOOK = """window.__e = []; window.__t0 = performance.now(); const A = [...document.querySelectorAll('audio')];
      const T = () => Math.round(performance.now() - window.__t0); let last = ''; let first = 0;
      document.addEventListener('click', () => { window.__c = window.__c || performance.now(); }, true);
      setInterval(() => { const L = [...document.querySelectorAll('audio')]; const a = L.find(x => !x.paused && /stream/.test(x.currentSrc));
        const now = [document.getElementById('npTitle').textContent, a ? Math.floor(a.currentTime) : -1, document.getElementById('tDur').textContent].join('|');
        if (a && a.currentTime > 0 && !window.__first) window.__first = Math.round(performance.now() - window.__c);
        if (now !== last){ last = now; window.__e.push(T() + ' ' + now); } }, 50);"""
    for name, port in (("appNew", 8080), ("appOld", 8081)):
        call("POST", S + "/url", {"url": "http://localhost:%d/" % port}); wait("document.querySelectorAll('.row').length >= 4", 60); time.sleep(4)
        call("POST", S + "/url", {"url": "http://localhost:%d/" % port}); wait("document.querySelectorAll('.row').length >= 4", 60); time.sleep(5)
        js(HOOK)
        js("const r = [...document.querySelectorAll('.row')].find(x => /one/.test(x.textContent)); r.id = 'pickme'; r.scrollIntoView({block:'center'})")
        click("#pickme"); r = {"first": wait("window.__first", 40)}
        time.sleep(4); r["peq"] = js("return getComputedStyle(document.body) && document.getElementById('npTitle').textContent")
        # to 6 s before the end: the next song must follow by itself, once, from its start
        js("const s = document.getElementById('seek'); const a = [...document.querySelectorAll('audio')].find(x => !x.paused && /stream/.test(x.currentSrc)); window.__e.push('SEEK ' + a.duration); a.currentTime = a.duration - 32;")
        time.sleep(42); r["trace"] = js("return window.__e"); r["src"] = js("return [...document.querySelectorAll('audio')].map(a => a.currentSrc.slice(-60) + ' ' + a.currentTime + ' ' + a.paused)")
        # then a jump in the list (not the next song)
        js("window.__first = 0; window.__c = 0; const o = document.getElementById('pickme'); if (o) o.id = ''; const r = [...document.querySelectorAll('.row')].find(x => /pic/.test(x.textContent)); r.id = 'pickme'; r.scrollIntoView({block:'center'})")
        try: click("#pickme")
        except Exception as x: r["clickErr"] = str(x)[:200]; js("document.getElementById('pickme').click()")
        r["firstPic"] = wait("window.__first", 40); time.sleep(3)
        r["log"] = js("try { return localStorage.getItem('plog') } catch(e){ return '' }")
        res[name] = r; save(); print(name, json.dumps({k: v for k, v in r.items() if k != "log"}, ensure_ascii=False), flush=True)
        try: open(OUT + "." + name + ".b64", "w").write(call("GET", S + "/screenshot"))
        except Exception as x: print("shot", x)
finally:
    save()
    try: call("DELETE", S)
    except Exception: pass
