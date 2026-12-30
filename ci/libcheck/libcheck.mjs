// Default-library check. MODE=chromium (stub of the Android bridge) or MODE=android (real app on an emulator, live page).
// Google Drive, Google sign-in and the Navidrome server are all fake: requests are answered here through DevTools.
import { execSync, spawn } from "node:child_process";
import fs from "node:fs";
const PORT = process.env.PORT || "9333", PART = process.env.PART || "all", on = p => PART === "all" || PART.split(",").includes(p);
const AND = process.env.MODE === "android", OUT = process.env.OUT || "out"; fs.mkdirSync(OUT, { recursive: true });
const HOME = "https://soiwibu.github.io/music/", PKG = "io.github.soiwibu.mayhat", NAV = "https://may.test-only.ts.net";
const pages = { blank: "<title>x</title>", old: fs.readFileSync(process.env.OLD, "utf8"), new: fs.readFileSync(process.env.NEW, "utf8"), v147: process.env.V147 ? fs.readFileSync(process.env.V147, "utf8") : "" };
const shim = process.env.SHIM && fs.readFileSync(process.env.SHIM, "utf8");
const sleep = ms => new Promise(r => setTimeout(r, ms));
const sh = c => { try { return execSync(c, { encoding: "utf8", timeout: 90000, stdio: ["ignore", "pipe", "pipe"] }); } catch (e) { return (e.stdout || "") + (e.stderr || ""); } };
let fails = 0; const sum = []; const rep = [];
const say = s => { console.log(s); rep.push(s); fs.writeFileSync(OUT + "/report.txt", rep.join("\n") + "\n"); };
const check = (n, ok, info) => { say((ok ? "PASS " : "FAIL ") + n + "  " + JSON.stringify(info)); sum.push((ok ? "PASS " : "FAIL ") + n + (ok && !/^1a|^3z/.test(n) ? "" : " " + JSON.stringify(info))); if (!ok) fails++; };
const D = { "1F9qxmhqOJ2t0LB0zU37pTcRWF96P8JwL": ["MUSIC (FLAC)", "flac"], "1MoGBc5I72nZx8k01zZSiL0OV73OX1NvY": ["MUSIC (OPUS)", "opus"], "1sqHjE4kz6FfBQxkegZ6OCik32z3PniQG": ["USUK (FLAC)", "flac"], "1jv9pRUnhbuCxSHHioR0v7eWPoydlDdfP": ["USUK (OPUS)", "opus"] };
const [JF, JO, UF, UO] = Object.keys(D);
let ver = "new", ws, id = 0, chrome, driveNavi = false; const wait = new Map(), missed = new Set();
const J = o => ({ code: 200, type: "application/json", body: JSON.stringify(o) });
function answer(url, method){
  const u = new URL(url);
  if (method === "OPTIONS") return { code: 204, body: "" };
  if (url.split(/[?#]/)[0] === HOME && ver !== "live") return { code: 200, type: "text/html; charset=utf-8", body: pages[ver] };
  if (u.host === "accounts.google.com"){
    const q = u.searchParams, to = q.get("redirect_uri") + "#" + new URLSearchParams({ access_token: "fake", token_type: "Bearer", expires_in: "3600", state: q.get("state"), scope: q.get("scope") });
    return { code: 302, body: "", loc: to };
  }
  if (u.host === "may.test-only.ts.net"){
    const cmd = u.pathname.split("/").pop(), ok = x => J({ "subsonic-response": Object.assign({ status: "ok", version: "1.16.1" }, x) });
    if (cmd === "getMusicFolders") return ok({ musicFolders: { musicFolder: [{ id: 1, name: "J-pop FLAC" }, { id: 2, name: "J-pop OPUS" }, { id: 3, name: "US-UK FLAC" }, { id: 4, name: "US-UK OPUS" }] } });
    if (cmd === "search3"){ const n = +u.searchParams.get("musicFolderId"), e = n % 2 ? "flac" : "opus";
      return ok({ searchResult3: { song: [1, 2].map(i => ({ id: `n${n}s${i}`, title: `Navi${n} Bai ${i}`, suffix: e, path: `Album/Navi${n} Bai ${i}.${e}`, size: 1000, artist: "Test", displayAlbumArtist: "Test", created: "2026-01-01T00:00:00Z" })) } }); }
    if (cmd === "getPlaylists") return ok({ playlists: {} });
    return ok({});
  }
  if (u.host === "www.googleapis.com" && u.pathname.startsWith("/drive/v3")){
    const p = u.pathname.replace(/^\/drive\/v3\/?/, "").split("/"), q = u.searchParams.get("q") || "";
    if (p[0] === "about") return J({ user: { displayName: "Test", emailAddress: "test@example.com" } });
    if (p[1] === "navifile") return J(u.searchParams.get("alt") ? { v: 1, url: NAV, user: "test", salt: "ab", token: "cd", at: 5 } : { id: "navifile" });
    if (p[1] && D[p[1]]) return J({ id: p[1], name: D[p[1]][0], mimeType: "application/vnd.google-apps.folder" });
    if (p[1]) return { code: 404, body: "{}", type: "application/json" };
    if (/MyFLAC-navidrome/.test(q)) return J({ files: driveNavi ? [{ id: "navifile" }] : [] });
    const f = Object.keys(D).find(k => q.includes(k));
    return J({ files: f ? [1, 2, 3].map(i => ({ id: `${f.slice(0, 8)}s${i}`, name: `${D[f][0]} Bai ${i}.${D[f][1]}`, mimeType: "audio/" + (D[f][1] === "flac" ? "flac" : "ogg"), size: "1000", parents: [f], modifiedTime: "2026-01-01T00:00:00Z" })) : [] });
  }
  if (u.origin + "/" !== new URL(HOME).origin + "/" && !AND){ missed.add(u.host); return { code: 404, body: "" }; }
  if (!AND) return { code: 404, body: "" };
  return null;
}
const cdp = (m, p = {}) => new Promise((res, rej) => { const n = ++id, t = setTimeout(() => rej(new Error("timeout " + m)), 25000); wait.set(n, d => { clearTimeout(t); d.error ? rej(new Error(m + " " + d.error.message)) : res(d.result); }); ws.send(JSON.stringify({ id: n, method: m, params: p })); });
async function attach(intercept = true){
  for (let i = 0; i < 120; i++){
    if (AND){ const pid = sh(`adb shell pidof ${PKG}`).trim().split(/\s+/)[0]; if (pid) sh(`adb forward tcp:${PORT} localabstract:webview_devtools_remote_${pid}`); }
    try {
      const t = (await (await fetch(`http://127.0.0.1:${PORT}/json`)).json()).find(x => x.type === "page");
      if (t){ if (ws) ws.close(); ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; }); break; }
    } catch (e){} await sleep(500);
  }
  ws.onmessage = async m => {
    const d = JSON.parse(m.data);
    if (d.id){ const f = wait.get(d.id); wait.delete(d.id); return f && f(d); }
    if (d.method === "Runtime.exceptionThrown") say("page error: " + JSON.stringify(d.params.exceptionDetails).slice(0, 300));
    if (d.method === "Fetch.requestPaused"){
      const r = d.params, a = answer(r.request.url + (r.request.urlFragment || ""), r.request.method);
      try {
        if (!a) return await cdp("Fetch.continueRequest", { requestId: r.requestId });
        const h = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*", "Access-Control-Allow-Methods": "*", "Cache-Control": "no-store" };
        if (a.type) h["Content-Type"] = a.type; if (a.loc) h.Location = a.loc;
        if (/authorization/i.test(Object.keys(r.request.headers).join() + (r.request.headers["Access-Control-Request-Headers"] || ""))) h["Access-Control-Allow-Headers"] = "Authorization, Content-Type, *";
        await cdp("Fetch.fulfillRequest", { requestId: r.requestId, responseCode: a.code, responseHeaders: Object.entries(h).map(([name, value]) => ({ name, value })), body: Buffer.from(a.body).toString("base64") });
      } catch (e){}
    }
  };
  await cdp("Runtime.enable"); await cdp("Page.enable");
  if (intercept) await icept();
}
async function icept(){ await cdp("Network.enable"); await cdp("Network.setBypassServiceWorker", { bypass: true }); await cdp("Fetch.enable", { patterns: [{ urlPattern: "*" }] }); }
const js = async e => { const r = await cdp("Runtime.evaluate", { expression: e, returnByValue: true, awaitPromise: true }); if (r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails).slice(0, 300)); return r.result.value; };
const LINK = `(() => { const b = [...document.querySelectorAll('[data-tab="link"]')]; const x = b.find(e => e.getClientRects().length) || b[0]; if (x && !document.getElementById("libPick").getClientRects().length) x.click(); })();`;
const state = () => js(LINK + `(() => { const g = k => JSON.parse(localStorage.getItem(k) || "null"), s = document.getElementById("libPick"), f = document.getElementById("naviForm"), v = e => !!e && e.getClientRects().length > 0;
  return { ver: (document.documentElement.innerHTML.match(/APP_VERSION = "([^"]*)"/) || [])[1], saved: (g("folder") || {}).id || null, shown: s && s.selectedOptions[0] ? s.selectedOptions[0].textContent : "", head: document.getElementById("folderName").textContent,
    rows: [...document.querySelectorAll("#libBox .row")].length, song: (document.querySelector("#libBox .row") || { innerText: "" }).innerText.split("\\n").find(x => /Bai/.test(x)) || "", form: v(f), login: !!g("navi"), google: !!(g("gauth") || {}).had }; })()`);
async function settle(f = s => s.rows > 0, ms = 15000){ const t = Date.now(); let s = {}; while (Date.now() - t < ms){ try { s = await state(); if (f(s)) break; } catch (e){} await sleep(200); } await sleep(700); try { s = await state(); } catch (e){} return s; }
const load = async v => { ver = v; await cdp("Page.navigate", { url: "about:blank" }); await sleep(200); await cdp("Page.navigate", { url: HOME }); await sleep(900); };
const wipe = async () => { await cdp("Page.navigate", { url: "about:blank" }); await sleep(200); await cdp("Storage.clearDataForOrigin", { origin: new URL(HOME).origin, storageTypes: "all" }); await sleep(200); };
const pick = async (i, f = s => s.saved === i && s.rows > 0) => { await js(LINK); await js(`(() => { const s = document.getElementById("libPick"); s.value = ${JSON.stringify(i)}; s.dispatchEvent(new Event("change", { bubbles: true })); })()`); return settle(f); };
const world = async w => js(`(() => { const b = [...document.querySelectorAll('[data-world="${w}"]')]; (b.find(x => x.getClientRects().length) || b[0]).click(); })()`);
const seed = o => js(Object.entries(o).map(([k, v]) => `localStorage.setItem(${JSON.stringify(k)}, ${JSON.stringify(JSON.stringify(v))})`).join(";"));
const gauth = (exp = 3e6) => ({ had: 1, tok: "fake", exp: Date.now() + exp, w: 1, email: "test@example.com" });
const naviLogin = { url: NAV, user: "test", salt: "ab", token: "cd", at: 5, kept: 1 };
const shot = n => { if (AND) sh(`adb exec-out screencap -p > "${OUT}/${n}.png"`); };
// an app that people already have: its data made by the OLD page itself; o.before = storage, then o.act on the page
async function had(o, v = "old"){ await wipe(); ver = "blank"; await cdp("Page.navigate", { url: HOME }); await sleep(400); await seed(o); await load(v); }

async function main(){
  if (!AND){
    chrome = spawn("/opt/pw-browsers/chromium", ["--headless", "--no-sandbox", `--remote-debugging-port=${PORT}`, "--user-data-dir=/tmp/w/prof" + process.pid, "--window-size=412,915", "about:blank"], { stdio: "ignore" });
    await attach();
    await cdp("Page.addScriptToEvaluateOnNewDocument", { source: `window.MHDNative=Object.fromEntries("meta art state pos handlers media full checkUpdate net".split(" ").map(k=>[k,()=>{}]));MHDNative.sysPeq=()=>"{}";MHDNative.sysPeqStatus=()=>"{}";` + shim });
  }
  const NEW = process.env.NEWVER || "new"; let s;
  // 1 fresh
  if (AND){
    sh(`adb shell pm clear ${PKG}`); sh(`adb shell pm grant ${PKG} android.permission.POST_NOTIFICATIONS`); sh(`adb shell am start -W -n ${PKG}/.MainActivity`); await attach(false); // nothing touched: the live page as the app gets it
    s = await settle(x => x.form, 30000); shot("1-fresh-live"); say("live page in the app: " + s.ver);
    check("1a fresh install, live page untouched: Navidrome (FLAC) chosen", s.saved === "navi:J-pop:flac" && s.shown === "Navidrome (FLAC)" && s.form, s);
    await icept();
  }
  if (on("1")){ await wipe(); await load(NEW); s = await settle(x => x.form);
  check("1b fresh: Navidrome (FLAC) chosen, sign-in form open", s.saved === "navi:J-pop:flac" && s.shown === "Navidrome (FLAC)" && s.form, s);
  await js(`(() => { const v = (i, x) => { document.getElementById(i).value = x; }; v("naviUrlIn", "${NAV}"); v("naviUser", "test"); v("naviPass", "fake"); document.getElementById("naviForm").requestSubmit(); })()`);
  s = await settle(); check("1c fresh, signed in to the (fake) server: FLAC songs", s.saved === "navi:J-pop:flac" && s.rows === 2 && /Navi1/.test(s.song), s);
  await load(NEW); s = await settle(); check("1d opened again", s.saved === "navi:J-pop:flac" && s.rows === 2, s);
  }
  // 2 update
  const upd = async (name, before, act, want) => { if (!on(name.split(" ")[0])) return;
    await had(before); const a = await (act ? act() : settle()); await load(NEW); const b = await settle(undefined, 8000);
    check(name, a.shown === want && b.shown === want && b.rows > 0 && b.song === a.song, { before: a, after: b }); shot(name.split(" ")[0]);
  };
  const G = { gauth: gauth() }, GN = { gauth: gauth(), navi: naviLogin };
  await upd("2a picked MUSIC (OPUS)", G, async () => { await settle(); return pick(JO); }, "MUSIC (OPUS)");
  await upd("2b picked MUSIC (FLAC) by hand (away and back)", G, async () => { await settle(); await pick(JO); return pick(JF); }, "MUSIC (FLAC)");
  await upd("2c never picked: on the old default MUSIC (FLAC)", G, null, "MUSIC (FLAC)");
  await upd("2d never picked, Navidrome login also saved", GN, null, "MUSIC (FLAC)");
  await upd("2e picked USUK (FLAC)", G, async () => { await settle(); await world("US-UK"); return settle(x => x.saved === UF); }, "USUK (FLAC)");
  await upd("2f picked Navidrome (OPUS)", GN, async () => { await settle(); return pick("navi:J-pop:opus"); }, "Navidrome (OPUS)");
  let a; if (on("2g")){ await had(G); await settle(); a = await pick("local", x => x.saved === "local"); await load(NEW); s = await settle(x => x.saved, 4000);
  check("2g picked Local", a.shown === "Local" && s.shown === "Local" && s.saved === "local", { before: a, after: s });
  } if (on("2h")){ await had(G); a = await settle(); await seed({ gauth: gauth(-1000) }); await load(NEW); s = await settle(undefined, 8000);
  check("2h never picked, Google pass run out (over an hour later)", a.shown === "MUSIC (FLAC)" && s.shown === "MUSIC (FLAC)" && s.rows > 0, { before: a, after: s }); shot("2h");
  }
  if (on("2i")){ // signed out of Google, but songs were played here before
    await had({ last: { id: "x", folder: JF, lib: JF } }); a = await settle(x => x.ver, 3000); await load(NEW); s = await settle(x => x.ver, 3000);
    check("2i signed out, played before: still the old library", a.saved === null && s.saved === null && s.shown === a.shown, { before: a, after: s });
  }
  if (on("4")){ // from #147
    await had({}, "v147"); a = await settle(x => x.form); await load(NEW); s = await settle(x => x.form);
    check("4a fresh on #147, then updated", a.saved === "navi:J-pop:flac" && s.saved === a.saved && s.form, { before: a, after: s });
    await had(GN, "v147"); await settle(); a = await pick(JO); await load(NEW); s = await settle();
    check("4b picked MUSIC (OPUS) on #147, then updated", a.saved === JO && s.saved === JO && s.rows > 0, { before: a, after: s });
    await had(GN, "v147"); await settle(); a = await pick(JF); await load(NEW); s = await settle();
    check("4c moved by #147, picked MUSIC (FLAC) back, then updated", a.saved === JF && s.saved === JF && s.rows > 0, { before: a, after: s });
  }
  // 3 switching
  if (on("3")){
  await wipe(); ver = "blank"; await cdp("Page.navigate", { url: HOME }); await sleep(400); await seed(GN); await load(NEW); await settle();
  for (const [i, n, w] of [[JO, "MUSIC (OPUS)"], ["navi:J-pop:opus", "Navidrome (OPUS)"], [JF, "MUSIC (FLAC)"], ["navi:J-pop:flac", "Navidrome (FLAC)"], ["navi:US-UK:flac", "Navidrome (FLAC)", "US-UK"], [UO, "USUK (OPUS)"], [UF, "USUK (FLAC)"], ["navi:US-UK:opus", "Navidrome (OPUS)"]]){
    if (w){ await world(w); await settle(x => /US-UK/.test(x.saved)); }
    a = await pick(i); await load(NEW); s = await settle();
    check("3 switch to " + n + (i.includes("US-UK") || i === UO || i === UF ? " [US-UK]" : "") + ", open again", a.saved === i && s.saved === i && s.shown === n && s.rows > 0 && s.song === a.song, { switched: a, reopened: s });
  }
  }
  if (AND){ // the app really closed and opened, nothing intercepted while it opens
    sh(`adb shell am force-stop ${PKG}`); await sleep(1500); sh(`adb shell am start -W -n ${PKG}/.MainActivity`); await attach(false); s = await settle(x => x.saved && x.ver, 20000);
    check("3z app force-stopped and opened again keeps the choice", s.saved === "navi:US-UK:opus" && s.shown === "Navidrome (OPUS)" && s.rows > 0, s); shot("3z");
  }
  if (missed.size) say("other hosts asked for (answered 404): " + [...missed].join(", "));
}
main().catch(e => { say("CRASH " + e.stack); sum.push("CRASH " + e.message); fails++; }).finally(() => { say(fails + " failed"); sum.push(fails + " failed"); if (AND) console.log("::notice title=libcheck::" + sum.join("%0A")); if (chrome) chrome.kill(); process.exit(fails ? 1 : 0); });
