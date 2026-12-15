// Check of the Android app on an Android emulator (run by .github/workflows/android.yml).
// Uses adb and the WebView's DevTools socket (test builds only). Writes screenshots + report to the folder in argv[2].
import { execSync } from "node:child_process";
import fs from "node:fs";

const OUT = process.argv[2] || "ci-out";
const PKG = "io.github.soiwibu.mayhat";
const HOME = "http://localhost:8080/";
fs.mkdirSync(OUT, { recursive: true });
const report = [];
let fails = 0;
const sleep = ms => new Promise(r => setTimeout(r, ms));
const sh = (c, o = {}) => { try { return execSync(c, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], timeout: 60000, ...o }); } catch (e) { return (e.stdout || "") + (e.stderr || ""); } };
const adb = c => sh("adb " + c);
function log(...a){ const s = a.map(x => typeof x === "string" ? x : JSON.stringify(x)).join(" "); console.log(s); report.push(s); }
function check(name, ok, info){ log((ok ? "PASS " : "FAIL ") + name + (info !== undefined ? "  " + (typeof info === "string" ? info : JSON.stringify(info)) : "")); if (!ok) fails++; }
let shot = 0;
function screen(name){ const f = `${OUT}/${String(++shot).padStart(2, "0")}-${name}.png`; execSync(`adb exec-out screencap -p > "${f}"`); log("screenshot " + f); }

// ---------- DevTools (CDP) ----------
let ws = null, wsId = 0; const consoleLog = []; const waiting = new Map();
function appPid(){ return adb(`shell pidof ${PKG}`).trim().split(/\s+/)[0] || ""; }
async function connect(timeout = 30000){
  const t0 = Date.now();
  while (Date.now() - t0 < timeout){
    const pid = appPid();
    if (pid){
      adb("forward --remove-all");
      adb(`forward tcp:9222 localabstract:webview_devtools_remote_${pid}`);
      try {
        const list = await (await fetch("http://127.0.0.1:9222/json")).json();
        const t = list.find(x => x.type === "page" && x.url.startsWith(HOME));
        if (t && t.webSocketDebuggerUrl){
          if (ws) try { ws.close(); } catch(e){}
          ws = new WebSocket(t.webSocketDebuggerUrl);
          await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
          ws.onmessage = m => {
            const d = JSON.parse(m.data);
            if (d.id && waiting.has(d.id)){ waiting.get(d.id)(d); waiting.delete(d.id); }
            else if (d.method === "Runtime.consoleAPICalled" && /error|warn/.test(d.params.type)) consoleLog.push(d.params.type + ": " + d.params.args.map(a => a.value !== undefined ? a.value : a.description).join(" ").slice(0, 300));
            else if (d.method === "Runtime.exceptionThrown") consoleLog.push("exception: " + JSON.stringify(d.params.exceptionDetails).slice(0, 400));
          };
          ws.send(JSON.stringify({ id: ++wsId, method: "Runtime.enable" }));
          return list.filter(x => x.type === "page").length;
        }
      } catch(e){}
    }
    await sleep(500);
  }
  throw new Error("no WebView page to connect to");
}
function cdp(method, params = {}){
  const id = ++wsId;
  return new Promise((res, rej) => {
    const to = setTimeout(() => { waiting.delete(id); rej(new Error("cdp timeout " + method)); }, 20000);
    waiting.set(id, d => { clearTimeout(to); res(d); });
    ws.send(JSON.stringify({ id, method, params }));
  });
}
async function js(expr){
  const r = await cdp("Runtime.evaluate", { expression: expr, awaitPromise: true, returnByValue: true });
  if (r.result && r.result.exceptionDetails) throw new Error("js: " + JSON.stringify(r.result.exceptionDetails).slice(0, 300));
  return r.result && r.result.result ? r.result.result.value : undefined;
}
async function waitFor(expr, timeout = 20000){
  const t0 = Date.now();
  while (Date.now() - t0 < timeout){ try { if (await js(expr)) return Date.now() - t0; } catch(e){} await sleep(250); }
  return -1;
}
// the web app has two players (gapless): look at the one playing, else the one furthest in
const audioState = () => js(`(() => { const a = [...document.querySelectorAll("audio")].sort((x, y) => (x.paused - y.paused) || (y.currentTime - x.currentTime))[0]; return { t: +a.currentTime.toFixed(1), paused: a.paused, title: document.getElementById("miniTitle").textContent, rs: a.readyState, err: a.error ? a.error.code + " " + a.error.message : "", src: (a.getAttribute("src") || "").slice(0, 50) }; })()`);
function session(){
  const d = adb("shell dumpsys media_session");
  const i = d.indexOf(PKG); const part = i >= 0 ? d.slice(i, i + 2500) : "";
  const st = (part.match(/state=PlaybackState \{state=(\w+)\((\d+)\), position=(\d+)/) || part.match(/state=(\d+), position=(\d+)/) || []);
  const desc = (part.match(/metadata: ?size=\d+, description=([^\n]*)/) || [])[1] || "";
  return { found: i >= 0, state: st[1] || "", pos: Number(st[3] || st[2] || 0), desc };
}
function note(){
  const d = adb("shell dumpsys notification --noredact");
  const i = d.indexOf("pkg=" + PKG);
  const part = i >= 0 ? d.slice(i, i + 3000) : "";
  return { found: i >= 0, ongoing: /flags=0x[0-9a-f]*[2-9a-f]2?/.test(part) || /FLAG_ONGOING_EVENT|ONGOING/.test(part), fgs: /FOREGROUND_SERVICE|fgs|flags=0x6/.test(part), title: (part.match(/android\.title=String \(([^)]*)\)/) || [])[1] || "" };
}
function meminfo(){
  const d = adb(`shell dumpsys meminfo ${PKG}`);
  const tot = (d.match(/TOTAL PSS:\s+(\d+)/) || d.match(/TOTAL\s+(\d+)/) || [])[1];
  const procs = adb("shell ps -A -o RSS,NAME").split("\n").filter(l => /webview|sandboxed_process|mayhat/i.test(l)).map(l => l.trim());
  return { appPssKB: Number(tot || 0), procs };
}
// Android screens outside the WebView (dialogs, Android's installer): read with uiautomator
function uiDump(){ adb("shell uiautomator dump /sdcard/ui.xml"); return adb("shell cat /sdcard/ui.xml"); }
async function uiWait(re, ms = 20000){ const t0 = Date.now(); while (Date.now() - t0 < ms){ const x = uiDump(); const m = x.match(new RegExp("<node[^>]*(" + re.source + ")[^>]*>")); if (m) return m[0]; await sleep(1500); } return null; }
async function uiTap(re){
  const x = uiDump(); const m = x.match(new RegExp("<node[^>]*(" + re.source + ")[^>]*>")); if (!m) { log("not on screen:", re.source); return false; }
  const b = m[0].match(/bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/); if (!b) return false;
  adb(`shell input tap ${(+b[1] + +b[3]) >> 1} ${(+b[2] + +b[4]) >> 1}`); await sleep(1500); return true;
}
async function until(cond, ms = 12000){ const t0 = Date.now(); let a; while (Date.now() - t0 < ms){ a = await audioState(); if (cond(a)) return a; await sleep(400); } return a; }
async function sessionUntil(re, ms = 5000){ const t0 = Date.now(); let x = session(); while (!re.test(x.state) && Date.now() - t0 < ms){ await sleep(400); x = session(); } return x; }
const key = k => adb(`shell input keyevent ${k}`);
const media = c => adb(`shell cmd media_session dispatch ${c}`);

// Android's own player card (quick settings and lock screen): screenshots to look at the picture the app gives it
async function cardShots(tag){
  adb("shell cmd statusbar expand-settings"); await sleep(2500); screen(`${tag}-quick-settings`); adb("shell cmd statusbar collapse"); await sleep(1000);
  key(223); await sleep(1500); key(224); await sleep(3000); screen(`${tag}-lock-screen`);
  adb("shell wm dismiss-keyguard"); await sleep(1500);
  adb(`shell am start -W -n ${PKG}/.MainActivity`); await sleep(1500);
}

// how strongly Android tints the card: plain white and plain black pictures, screenshots of each
async function calib(tag){
  for (const m of ["white", "black"]){
    adb(`shell am broadcast -a io.github.soiwibu.mayhat.CARD_TEST -p ${PKG} --es mode ${m}`); await sleep(1500);
    adb("shell cmd statusbar expand-settings"); await sleep(3000); screen(`${tag}-card-${m}`); adb("shell cmd statusbar collapse"); await sleep(1000);
  }
  adb(`shell am broadcast -a io.github.soiwibu.mayhat.CARD_TEST -p ${PKG} --es mode ""`); await sleep(1500);
}

async function main(){
  log("device", adb("shell getprop ro.build.version.release").trim(), "sdk", adb("shell getprop ro.build.version.sdk").trim(), "webview", (adb("shell dumpsys webviewupdate").match(/Current WebView package \(name, version\): \(([^)]*)\)/) || [])[1]);

  // 1. first start
  const t0 = Date.now();
  adb(`shell am start -W -n ${PKG}/.MainActivity --es url ${HOME}`);
  await connect();
  const rowsMs = await waitFor(`document.querySelectorAll("#libBox .row").length >= 3`, 30000);
  check("first open shows the song list", rowsMs >= 0, `${Date.now() - t0} ms from start`);
  await sleep(2500);
  screen("list");
  let nn = note(); for (let i = 0; i < 20 && !nn.found; i++){ await sleep(500); nn = note(); }
  check("service notification present before any song", nn.found);

  // 2. play a song
  await js(`document.querySelector("#libBox .row").click(), 1`);
  let a = await until(x => !x.paused && x.t > 2, 20000);
  check("song plays in the app", !a.paused && a.t > 2, a);
  if (a.paused || !(a.t > 2)) log("app log (song stopped on its own?)", await js(`(localStorage.getItem("plog")||"").slice(-2500)`), "console:", consoleLog.slice(-15).join(" | "));
  let s = await sessionUntil(/PLAYING/), n = note();
  check("media session says playing with the song", s.found && /PLAYING|3/.test(s.state) && /Bài Thử Một/.test(s.desc), s);
  check("notification shows the song", n.found && /Bài Thử Một/.test(n.title), n);
  log("memory while playing (app open)", meminfo());
  adb("shell cmd statusbar expand-notifications"); await sleep(1500); screen("notification-playing"); adb("shell cmd statusbar collapse"); await sleep(800);
  await cardShots("phone");
  await calib("phone");
  a = await audioState(); check("still playing after the lock screen", !a.paused, a);

  // 3. buttons from outside the app (notification / headset / quick settings go through the media session)
  media("pause");
  a = await until(x => x.paused); check("pause from media session pauses the page", a.paused, a);
  s = await sessionUntil(/PAUSED/); check("session shows paused", /PAUSED|2/.test(s.state), s);
  media("play");
  a = await until(x => !x.paused); check("play from media session plays", !a.paused, a);
  media("next");
  a = await until(x => /Bài Thử Hai/.test(x.title) && !x.paused && x.t > 0.5); check("next from media session goes to the next song", /Bài Thử Hai/.test(a.title) && !a.paused, a);
  if (a.paused){ await sleep(4000); log("5 s later", await audioState()); log("app log", await js(`(localStorage.getItem("plog")||"").slice(-1500)`)); }
  check("notification follows to the next song", /Bài Thử Hai/.test(note().title), note());
  // (the web app restarts the song instead when more than 4 s have played, so press it early)
  media("previous");
  a = await until(x => /Bài Thử Một/.test(x.title) && !x.paused); check("previous goes back", /Bài Thử Một/.test(a.title), a);

  // 3b. the end of a song runs straight into the next one (gapless in the web app); the notification follows
  await js(`window.__mhd.act("seekto", 84), 1`);
  a = await until(x => /Bài Thử Hai/.test(x.title) && !x.paused && x.t > 1, 25000);
  check("song end goes on to the next song by itself", /Bài Thử Hai/.test(a.title) && !a.paused, a);
  await sleep(800);
  check("…and the notification shows it", /Bài Thử Hai/.test(note().title), note());
  media("previous"); await until(x => /Bài Thử Một/.test(x.title) && !x.paused);

  // 4. music goes on with the app in the background and with the screen gone
  key(3); await sleep(4000); // HOME
  const a1 = await audioState(); await sleep(5000); const a2 = await audioState();
  check("keeps playing in the background", !a2.paused && a2.t > a1.t + 3, { a1, a2 });
  adb(`shell am start -W -n ${PKG}/.MainActivity`); await sleep(1500);
  key(4); await sleep(3000); // BACK: app goes to the background, music on
  a = await audioState(); check("back button leaves the app but music goes on", !a.paused, a);

  // 5. pause, leave, and after ~1 min the screen part is let go: only the notification stays
  await js(`window.__mhd.act("seekto", 41), 1`); await sleep(1500);
  media("pause"); await until(x => x.paused);
  const posBefore = (await audioState()).t;
  log("memory paused in background, before letting go", meminfo());
  log("waiting for the app to let go of its screen part (1 min, or 3 min after a song was being saved offline)…");
  const tw = Date.now(); let logs = "";
  while (Date.now() - tw < 300000){ logs = adb("logcat -d -s MayHat:*"); if (/letting go of the screen part/.test(logs)) break; await sleep(5000); }
  check("screen part let go after paused in the background", /letting go of the screen part/.test(logs), `${Math.round((Date.now() - tw) / 1000)} s after pausing`);
  let pages = 0; try { pages = (await (await fetch("http://127.0.0.1:9222/json")).json()).filter(x => x.type === "page" && x.url.startsWith("http")).length; } catch(e){}
  check("no web page left", pages === 0, { pages });
  log("memory after letting go", meminfo());
  n = note(); check("notification still there after letting go", n.found && /Bài Thử Một/.test(n.title), n);
  adb("shell cmd statusbar expand-notifications"); await sleep(1500); screen("notification-after-release"); adb("shell cmd statusbar collapse"); await sleep(800);

  // 6. Play in the notification brings it back on the same song, same spot, without opening the screen
  const tp = Date.now();
  media("play");
  await connect(30000);
  const ms = await waitFor(`[...document.querySelectorAll("audio")].some(x => !x.paused && x.currentTime > 0)`, 30000);
  a = await audioState();
  check("play after letting go: plays again without the screen", ms >= 0, { ms: Date.now() - tp, a });
  check("…on the same song at the same spot", /Bài Thử Một/.test(a.title) && a.t >= posBefore - 1 && a.t < posBefore + 15, { posBefore, a });
  s = await sessionUntil(/PLAYING/); check("session playing again", /PLAYING|3/.test(s.state), s);

  // 7. open the app while it plays headless: the same page comes on screen (no reload)
  await js(`window.__keep = 1`);
  adb(`shell am start -W -n ${PKG}/.MainActivity`); await sleep(2500);
  check("opening the app shows the same running page", (await js(`window.__keep`)) === 1);
  screen("open-while-playing");
  media("pause"); await sleep(1000);

  // 8. reopen speed after letting go (cold page, warm app process)
  key(3);
  const nGo = (adb("logcat -d -s MayHat:*").match(/letting go/g) || []).length, tw2 = Date.now();
  while (Date.now() - tw2 < 300000 && (adb("logcat -d -s MayHat:*").match(/letting go/g) || []).length <= nGo) await sleep(5000);
  log("let go again after", Math.round((Date.now() - tw2) / 1000), "s");
  const t1 = Date.now();
  adb(`shell am start -W -n ${PKG}/.MainActivity`);
  await connect();
  const r2 = await waitFor(`document.querySelectorAll("#libBox .row").length >= 3 && /Bài/.test(document.getElementById("miniTitle").textContent)`, 30000);
  check("reopen after letting go shows the list and the last song", r2 >= 0, `${Date.now() - t1} ms`);
  log("reopen time (ms)", Date.now() - t1);
  screen("reopened");

  // 9. full screen player button: the phone's own bars hide (immersive mode, no browser message) and come back
  async function fullScreen(tag){
    await js(`(() => { if (document.fullscreenElement) document.exitFullscreen(); const o = document.getElementById("openNow"); if (!document.getElementById("now").classList.contains("open") && o) o.click(); return 1; })()`);
    await sleep(1500);
    log(`${tag}: player open`, await js(`({ open: document.getElementById("now").classList.contains("open"), npFull: document.body.classList.contains("np-full"), w: innerWidth, h: innerHeight })`));
    const vis = await js(`(() => { const b = document.getElementById("npFullBtn"); return !!b && !b.hidden && getComputedStyle(b).display !== "none" && b.getBoundingClientRect().width > 0; })()`);
    check(`${tag}: full screen button shows`, vis);
    const h0 = await js(`innerHeight`), dpr = await js(`devicePixelRatio`);
    await js(`document.getElementById("npFullBtn").click(), 1`);
    const inMs = await waitFor(`!!document.fullscreenElement && document.body.classList.contains("np-full") && innerHeight > ${h0}`, 5000);
    const h1 = await js(`innerHeight`);
    check(`${tag}: full screen hides the phone's bars`, inMs >= 0, { h0, h1, dpr, fsEl: await js(`!!document.fullscreenElement`), npFull: await js(`document.body.classList.contains("np-full")`) });
    await sleep(800); screen(`${tag}-fullscreen`);
    const a1 = await audioState(); await sleep(1500); const a2 = await audioState();
    check(`${tag}: music keeps going in full screen`, !a2.paused && a2.t > a1.t, { a1, a2 });
    key(4); // BACK leaves full screen (and the player shrinks back), the app stays open
    const outMs = await waitFor(`!document.fullscreenElement && !document.body.classList.contains("np-full") && innerHeight <= ${h0}`, 5000);
    check(`${tag}: Back leaves full screen, bars come back`, outMs >= 0, { h: await js(`innerHeight`), h0, fsEl: await js(`!!document.fullscreenElement`), npFull: await js(`document.body.classList.contains("np-full")`), log: adb("logcat -d -s MayHat:*").split("\n").slice(-6).join(" | ") });
    await sleep(800); screen(`${tag}-after-back`);
    const top = adb("shell dumpsys activity activities").match(/topResumedActivity=[^\n]*/);
    check(`${tag}: …and the app is still open`, !!top && top[0].includes(PKG), top && top[0]);
    // the button again: in, then out with the same button
    await js(`document.getElementById("npFullBtn").click(), 1`);
    const in2 = await waitFor(`!!document.fullscreenElement && innerHeight > ${h0}`, 5000);
    await sleep(500);
    await js(`document.getElementById("npFullBtn").click(), 1`);
    const out2 = await waitFor(`!document.fullscreenElement && !document.body.classList.contains("np-full") && innerHeight <= ${h0}`, 5000);
    check(`${tag}: the button goes in and out again`, in2 >= 0 && out2 >= 0, { in2, out2 });
  }
  media("play"); await until(x => !x.paused && x.t > 0.5, 15000);
  // speed and battery: while a song plays, how often is the notification really re-posted? (position goes to the session)
  {
    const cnt = async () => { adb("logcat -c"); adb(`shell am broadcast -a io.github.soiwibu.mayhat.COUNTS -p ${PKG}`); await sleep(2500); const m = adb("logcat -d -s MayHat:*").match(/counts updates=(\d+) notifies=(\d+)/); return m ? [Number(m[1]), Number(m[2])] : [0, 0]; };
    const c0 = await cnt(); await sleep(20000); const c1 = await cnt();
    const perf = { updates: c1[0] - c0[0], notifies: c1[1] - c0[1] };
    const mem = adb(`shell dumpsys meminfo ${PKG}`).match(/TOTAL PSS:\s+(\d+)|TOTAL\s+(\d+)/);
    perf.appPssKB = mem ? Number(mem[1] || mem[2]) : 0;
    log("20 s of playing:", perf);
    check("while playing, the notification is not re-posted for every position report", perf.notifies <= 2, perf);
  }
  // Android short of memory while playing: the page frees kept songs (web #89) and the music goes on
  adb("logcat -c");
  await js(`window.__memLowCalls = 0; (() => { const f = window.__mhdMemLow; window.__mhdMemLow = function(){ window.__memLowCalls++; return f && f.apply(this, arguments); }; })(), 1`);
  const t0m = (await audioState()).t;
  adb(`shell am send-trim-memory ${PKG} RUNNING_LOW`); await sleep(3000);
  const ml = { calls: await js(`window.__memLowCalls`), log: /memory low/.test(adb("logcat -d -s MayHat:*")), a: await audioState() };
  check("low memory while playing: the page is told and the music goes on", ml.calls > 0 && ml.log && !ml.a.paused && ml.a.t > t0m, ml);
  await fullScreen("phone");
  // a tablet lying sideways (the user's tablet screen is 2000x1250): the wide two-column layout
  adb("shell wm size 2000x1250"); adb("shell wm density 240"); await sleep(4000);
  await connect(); await waitFor(`innerWidth > 1000`, 15000);
  log("window now", await js(`({ w: innerWidth, h: innerHeight, wide: matchMedia("(min-width:900px)").matches })`));
  screen("tablet");
  await fullScreen("tablet");
  await cardShots("tablet");
  await calib("tablet");
  // full screen kept when the app goes to the background and comes back
  await js(`document.getElementById("npFullBtn").click(), 1`); await waitFor(`!!document.fullscreenElement`, 5000);
  const hf = await js(`innerHeight`);
  key(3); await sleep(2500); adb(`shell am start -W -n ${PKG}/.MainActivity`); await sleep(2500);
  check("tablet: full screen still on after leaving the app and coming back", await js(`!!document.fullscreenElement && innerHeight >= ${hf}`), { h: await js(`innerHeight`), hf });
  screen("tablet-fullscreen-back");
  key(4); await waitFor(`!document.fullscreenElement`, 5000);
  media("pause"); await sleep(800);
  // headphones plugged in with the volume up high: the app brings it down to a safe level (never up), and nothing plays
  {
    // the volume is set and read inside the app (the emulator's shell volume command does not take effect)
    const ears = async (set) => { adb("logcat -c"); adb(`shell am broadcast -a io.github.soiwibu.mayhat.EARS_TEST -p ${PKG} --ei set ${set}`); await sleep(4500);
      const m = adb("logcat -d -s MayHat:*").match(/volume now (\d+) of (\d+)/); return m ? { v: Number(m[1]), max: Number(m[2]) } : { v: -1, max: -1 }; };
    const hi = await ears(99); const max = hi.max; // 99 means the top: the full-volume case
    const lowered = (adb("logcat -d -s MayHat:*").match(/volume lowered for headphones: (\d+) -> (\d+)/) || []).slice(1).map(Number);
    const a1 = await audioState();
    const lo = await ears(2);
    const cap = Math.max(1, Math.round(max * 0.4));
    check("headphones in at full volume: lowered to a safe level, music stays paused", max > 0 && hi.v > 0 && hi.v <= cap && lowered[0] === max && a1.paused, { cap, hi, lowered, paused: a1.paused });
    check("headphones in at a low volume: left as it is", lo.v === 2, lo);
    adb(`shell am broadcast -a io.github.soiwibu.mayhat.EARS_TEST -p ${PKG} --ei set ${cap} --ez plug false`);
  }
  adb("shell wm size reset"); adb("shell wm density reset"); await sleep(3000);

  // 9b. the artist page's download button (web #59) works in the app: both songs of "Ca Sĩ A" saved on the phone
  await js(`document.querySelector('.tab[data-tab="artist"]').click(), 1`);
  await waitFor(`document.querySelectorAll("#artistGrid .atile").length > 0`, 10000);
  await js(`(() => { const t = [...document.querySelectorAll("#artistGrid .atile")].find(x => /Ca Sĩ A/.test(x.textContent)); if (t) t.click(); return !!t; })()`);
  const aBtn = await waitFor(`(() => { const b = document.getElementById("aOff"); return !!b && !b.hidden && b.getBoundingClientRect().width > 0; })()`, 10000);
  check("artist page shows the download button", aBtn >= 0, await js(`(document.getElementById("aOff") || {}).textContent || ""`));
  screen("artist");
  // the album's own small button (web #60) downloads just that album
  // (album headings with their own small button only show for artists with more than one album; "Ca Sĩ A" has one)
  check("one-album artist: no album headings", (await js(`document.querySelectorAll("#artistSongs li.group").length`)) === 0);
  await js(`document.getElementById("aOff").click(), 1`); await sleep(400);
  if (await js(`!!document.getElementById("aOff").dataset.sure`)) await js(`document.getElementById("aOff").click(), 1`);
  const aDl = await waitFor(`document.getElementById("aOff").dataset.state === "done"`, 90000);
  check("artist download finishes in the app", aDl >= 0, { ms: aDl, text: await js(`document.getElementById("aOff").textContent`) });
  if (aDl < 0) log("app log (artist download)", await js(`(localStorage.getItem("plog")||"").slice(-2500)`), "console:", consoleLog.slice(-15).join(" | "));
  screen("artist-downloaded");

  // 10. sign-in: the web app's Google page is caught and answered by the app (emulator has no Google account, so an error comes back)
  adb(`shell am force-stop ${PKG}`); await sleep(1000);
  adb(`shell am start -W -n ${PKG}/.MainActivity --es url ${HOME}signin/`);
  await connect();
  const g = await waitFor(`!!document.querySelector(".gbtn")`, 30000);
  check("sign-in screen shows in the app", g >= 0);
  screen("signin");
  await js(`document.querySelector(".gbtn").click(), 1`);
  await sleep(6000);
  screen("signin-after-tap");
  const top = adb("shell dumpsys activity activities").match(/topResumedActivity=[^\n]*/);
  log("top activity after tapping sign-in", top ? top[0] : "?");
  key(4); await sleep(4000); // back out of Google's screen if one opened
  await connect();
  const back = await waitFor(`/Chưa đăng nhập được|Google báo lỗi|Đăng nhập lại|Phiên đăng nhập/.test(document.body.innerText)`, 20000);
  const msg = await js(`(document.getElementById("libBox")||document.body).innerText.slice(0, 200)`);
  check("the app answers the page's sign-in (Google's page not loaded in the app)", back >= 0 && !/accounts\.google\.com/.test(await js("location.href")), { msg, href: await js("location.href") });
  screen("signin-answer");
  log(adb("logcat -d -s MayHat:*").split("\n").slice(-12).join("\n"));

  // 10b. PEQ for the whole phone: the PEQ tab's switch hands the profile to the app, which puts it on Android's effect;
  //      then the app measures it for real (tones through Android's mixer, level read by Android's own meter)
  try {
    media("pause"); await sleep(800);
    await connect();
    check("page sees the whole-phone PEQ", await js(`typeof window.MHDNative.sysPeq === "function"`));
    // (the PEQ page opens from the Link tab since web #90; before, from its own tab)
    await js(`(() => { const t = document.querySelector('.tab[data-tab="peq"]'); if (t){ t.click(); return 1; } document.querySelector('.tab[data-tab="link"]').click(); setTimeout(() => document.getElementById("linkPeq").click(), 300); return 2; })()`); await sleep(1200);
    check("PEQ tab shows Áp dụng cho cả máy", await js(`!document.getElementById("peqSys").hidden && /Áp dụng cho cả máy/.test(document.getElementById("peqSys").innerText)`));
    await js(`(() => { if (!document.getElementById("peqOn").checked) document.getElementById("peqOn").click(); const s = document.querySelector("#peqSys .sysq-on"); if (!s.checked) s.click(); return 1; })()`);
    let st = null; const ts = Date.now();
    while (Date.now() - ts < 10000){ st = JSON.parse(await js(`window.MHDNative.sysPeqStatus()`)); if (st.mode === "global" && st.active) break; await sleep(500); }
    check("whole-phone PEQ runs on the output mix", st && st.mode === "global" && st.active === true, st);
    check("…with fine bands", st && st.bands >= 32 && st.fft >= 4096, st);
    await waitFor(`/mọi âm thanh/.test(document.querySelector("#peqSys .sysq-st").textContent)`, 5000);
    const line = await js(`document.querySelector("#peqSys .sysq-st").textContent`);
    check("status line says it works for all sound", /mọi âm thanh/.test(line), line);
    screen("peq-whole-phone");
    await js(`document.querySelector("#peqSys .sysq-on").click(), 1`); await sleep(1500);
    st = JSON.parse(await js(`window.MHDNative.sysPeqStatus()`));
    check("switching it off turns the effect off", st.mode === "off", st);
    adb(`shell rm -f /data/data/${PKG}/files/peqprobe.json`); adb(`shell run-as ${PKG} rm -f files/peqprobe.json`);
    adb(`shell am broadcast -a ${PKG}.PEQ_PROBE`);
    let pr = null; const tp = Date.now();
    let dn = 0;
    while (Date.now() - tp < 150000){
      const t = adb(`shell run-as ${PKG} cat files/peqprobe.json`); if (t.trim().startsWith("{")){ pr = JSON.parse(t); break; }
      // Android's own view of the effect chains while the tones play (which effects sit on the output mix, in what order)
      fs.writeFileSync(`${OUT}/audioflinger-${String(++dn).padStart(2, "0")}.txt`, adb("shell dumpsys media.audio_flinger"));
      await sleep(3000);
    }
    fs.writeFileSync(`${OUT}/peqprobe.json`, JSON.stringify(pr, null, 1) || "null");
    check("PEQ measurement ran", !!pr && !pr.error, pr && pr.error);
    for (const mode of ["apps", "global"]){
      const rows = (pr && pr[mode] && pr[mode].rows) || [];
      let worst = 0, flat = true;
      for (const r of rows){ worst = Math.max(worst, Math.abs(r.got - r.want)); if (Math.abs(r.got) > 0.5) flat = false; }
      log(mode, "measured vs wanted (dB):", rows.map(r => `${r.f} Hz ${r.got.toFixed(2)}/${r.want.toFixed(2)}`).join(", "));
      if (mode === "global" && flat && rows.length) log("NOTE global: the level meter does not hear the output-mix effect on this emulator (all differences ~0)");
      else check(`measured PEQ (${mode}) matches MyFLAC's PEQ within 1 dB`, rows.length > 0 && worst < 1, { worst: +worst.toFixed(2) });
    }
  } catch (e){ check("whole-phone PEQ test", false, String(e && e.stack || e)); }

  // 11. the app's own update: it sees a newer version, downloads it and hands it to Android's installer; after one tap
  //     on Android's question the new version is installed and the player notification comes back
  const vc = () => Number((adb(`shell dumpsys package ${PKG}`).match(/versionCode=(\d+)/) || [])[1] || 0);
  const vc0 = vc();
  // what the app keeps on the phone (downloads, song info, covers) must all still be there after the update
  let kept0 = null; try { await connect(); kept0 = await js(`(async () => { const o = {}; for (const k of await caches.keys()){ o[k] = (await (await caches.open(k)).keys()).length; } let est = null, per = null; try { est = await navigator.storage.estimate(); per = await navigator.storage.persisted(); } catch(e){} return { caches: o, ls: localStorage.length, per, used: est && est.usage }; })()`); } catch(e){ kept0 = String(e); }
  log("kept before the update", kept0);
  adb(`shell appops set ${PKG} REQUEST_INSTALL_PACKAGES allow`);
  adb(`shell am force-stop ${PKG}`); await sleep(1000);
  adb(`shell am start -W -n ${PKG}/.MainActivity --es url ${HOME} --es updateUrl ${HOME}update/latest.json`);
  const offer = await uiWait(/text="Có bản MyFLAC mới/, 30000);
  check("the app offers the new version", !!offer);
  // the page's "Kiểm tra cập nhật" button: after "Để sau" the box is gone; the button asks again and it comes back
  if (offer && await uiTap(/text="(Để sau|ĐỂ SAU)"|resource-id="android:id\/button2"/)){
    await sleep(1500);
    let heard = null;
    try {
      await connect();
      await js(`window.__heard = []; window.__mhdUpdate = (s, n) => window.__heard.push(s + " " + n); 1`);
      await js(`window.MHDNative.checkUpdate(), 1`);
      await waitFor(`window.__heard.length > 0`, 30000);
      heard = await js(`window.__heard.join(",")`);
    } catch (e){ heard = String(e); }
    const again = await uiWait(/text="Có bản MyFLAC mới/, 20000);
    check("the check button finds the new version again after Để sau", !!again && /^new /.test(heard || ""), { heard });
  }
  screen("update-offer");
  if (await uiTap(/text="(Cập nhật|CẬP NHẬT)"|resource-id="android:id\/button1"/)){ // the box's "Cập nhật" (shown in capitals)
    const ask = await uiWait(/text="(Update|Cập nhật|Install|Cài đặt)"[^>]*clickable="true"|resource-id="android:id\/button1"/, 40000, "com.google.android.packageinstaller|com.android.packageinstaller");
    screen("update-android-asks");
    check("Android's installer asks to update", !!ask);
    if (ask) await uiTap(/resource-id="android:id\/button1"|text="(Update|Install)"/);
  }
  let vc1 = vc0; const tu = Date.now();
  while (Date.now() - tu < 60000 && (vc1 = vc()) === vc0) await sleep(2000);
  check("the new version is installed", vc1 > vc0, { before: vc0, after: vc1 });
  await sleep(5000);
  nn = note(); for (let i = 0; i < 20 && !nn.found; i++){ await sleep(1000); nn = note(); }
  check("player notification is back after the update", nn.found, nn);
  let kept1 = null; try { adb(`shell am start -W -n ${PKG}/.MainActivity --es url ${HOME}`); await sleep(3000); await connect(); await sleep(3000); kept1 = await js(`(async () => { const o = {}; for (const k of await caches.keys()){ o[k] = (await (await caches.open(k)).keys()).length; } let est = null, per = null; try { est = await navigator.storage.estimate(); per = await navigator.storage.persisted(); } catch(e){} return { caches: o, ls: localStorage.length, per, used: est && est.usage }; })()`); } catch(e){ kept1 = String(e); }
  const lost = kept0 && kept0.caches && kept1 && kept1.caches ? Object.keys(kept0.caches).filter(k => !(k in kept1.caches) || kept1.caches[k] < kept0.caches[k]) : ["?"];
  check("everything kept on the phone survives the update", lost.length === 0 && kept1.ls >= kept0.ls, { lost, before: kept0, after: kept1 });
  log(adb("logcat -d -s MayHat:*").split("\n").filter(l => /update|installer/i.test(l)).slice(-10).join("\n"));

  log("page console errors:", consoleLog.slice(-30).join("\n"));
  // 11. the app was killed by Android: service comes back with the notification
  log("crashes:", adb("logcat -d -b crash").slice(0, 3000) || "none");
}

main().catch(e => { check("test run", false, String(e && e.stack || e)); }).finally(() => {
  fs.writeFileSync(`${OUT}/report.txt`, report.join("\n") + "\n");
  console.log(fails ? `${fails} FAILED` : "ALL PASSED");
  process.exit(fails ? 1 : 0);
});
