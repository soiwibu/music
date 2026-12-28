/* MyFLAC: service worker.
   Google Drive labels FLAC files "application/x-flac" and tells the browser not to guess,
   so Safari and iPhone refuse to play them. The app asks for songs at ./stream/<file id>;
   this worker fetches the same bytes from Drive (still streaming, nothing is stored)
   and hands them to the player with the right type, e.g. audio/flac.
   For FLAC it also turns embedded picture blocks into empty padding (same size, music untouched):
   some files carry a broken picture that makes Chrome refuse the whole song.
   When the app asks people to sign in with Google, songs are downloaded with that sign-in (the page hands over the pass;
   after the worker restarts it asks the page again). Without a pass it uses the API key, as before.
   Opus songs on iPhone (?w=caf or ?w=1 for WebM): the worker puts the same Opus sound into Apple's CAF box (or WebM) and
   keeps the last 3 songs in memory (nothing is stored on the phone). As CAF the song starts while it downloads (#110).
   iPhone shows the wrong length for Ogg Opus and seeks wrong, and its Ogg/WebM player can't be reached by the EQ.
   FLAC for Apple's player (?w=fcaf, #74): the same FLAC sound in Apple's CAF box, which it seeks exactly. */
const API = "https://www.googleapis.com/drive/v3/files/";
const maps = new Map(); // FLAC file id -> { pics: offsets of picture block headers, end: where the music starts }
const PIECE = 16 * 1024 * 1024;
const oggs = new Map(); // Opus song id -> Promise of the whole Ogg file (last 3 kept)
const boxed = new Map(); // "caf:" / "webm:" + id -> the converted bytes (last 3 kept)

// The Google sign-in pass, from the page
let tok = "", tokExp = 0, askedAt = 0;
self.addEventListener("message", e => {
  const d = e.data || {};
  if (d.type === "token"){ tok = d.tok || ""; tokExp = Number(d.exp) || 0; }
  if (d.type === "caps" && e.ports && e.ports[0]) e.ports[0].postMessage({ cover: 1, warm: 1 }); // what this worker can do
});
async function bearer(){
  if (tok && tokExp > Date.now() + 30000) return tok;
  if (Date.now() - askedAt < 20000) return ""; // asked a moment ago and got nothing
  askedAt = Date.now();
  try {
    for (const c of await self.clients.matchAll({ type: "window" })){
      const a = await new Promise(res => {
        const ch = new MessageChannel(), t = setTimeout(() => res(null), 700);
        ch.port1.onmessage = e => { clearTimeout(t); res(e.data); };
        c.postMessage({ type: "needToken" }, [ch.port2]);
      });
      if (a && a.tok && a.exp > Date.now() + 30000){ tok = a.tok; tokExp = a.exp; askedAt = 0; return tok; }
    }
  } catch (e){}
  return "";
}
// Songs of the person's own Navidrome server (ids "nv-…"): their address on it, sent by the page with each song
const srcs = new Map();
// Download from Drive: as the signed-in person when there is a pass, else with the API key
async function drive(id, key, headers, tk){
  if (id.startsWith("nv-")) return srcs.has(id) ? fetch(srcs.get(id), { headers, cache: "no-store" }) : new Response("", { status: 404 });
  const url = API + id + "?alt=media&supportsAllDrives=true";
  if (tk){
    const r = await fetch(url, { headers: Object.assign({ Authorization: "Bearer " + tk }, headers), cache: "no-store" });
    if (r.status !== 401 && r.status !== 404) return r;
    if (r.status === 401 && tok === tk){ tok = ""; tokExp = 0; }
  }
  return fetch(url + "&key=" + encodeURIComponent(key), { headers, cache: "no-store" });
}

// "Nghe offline": songs (and album pictures) the page downloaded into the app's own storage.
// Kept in the cache "mhd-off" at ./off/<file id> and ./offcover/<picture id>-s|-l. Made only by devices that can download songs.
const OFF = "mhd-off"; // NEVER delete or rename this cache in an update: it holds the songs the person downloaded
const offBase = () => self.registration.scope;
let offKnown = null; // Promise<boolean>: is there an offline cache at all (false on iPhone, so nothing is looked up)
const offThere = () => offKnown || (offKnown = caches.has(OFF).catch(() => false));
self.addEventListener("message", e => { const d = e.data || {}; if (d.type === "off") offKnown = Promise.resolve(!!d.on); });
/* Downloading while the app is closed or the screen is off (Android Chrome's "Background Fetch", with its own
   notification). When the app goes out of sight with songs still to download, the page starts one batch (Chrome
   downloads it on its own, signed in) and leaves a small note in "mhd-off" (./offplan: which songs, their size and
   library). Only the page may start a batch; this worker keeps what arrived whole when the batch ends, so those songs
   play offline like any other download. The page takes over again when it is opened. */
async function offBgTake(bg, ok){
  const c = await caches.open(OFF);
  let plan = null; try { const r = await c.match(offBase() + "offplan"); plan = r ? await r.json() : null; } catch (e){}
  if (!plan || plan.id !== bg.id) return { kept: 0 };
  const info = new Map((plan.items || []).map(x => [x.id, x]));
  let kept = 0;
  for (const rec of await bg.matchAll()){
    const m = rec.request.url.match(/\/files\/([A-Za-z0-9_-]{10,})\?/), x = m && info.get(m[1]);
    if (!x) continue;
    try {
      const r = await rec.responseReady;
      if (!r.ok) continue;
      const b = await r.blob();
      if (x.size && b.size !== x.size) continue;
      await c.put(offBase() + "off/" + x.id, new Response(b, { headers: { "Content-Type": x.type || "audio/flac", "X-Lib": x.lib || "" } }));
      kept++;
    } catch (e){}
  }
  offKnown = Promise.resolve(true);
  plan.done = 1; plan.kept = kept; plan.ok = !!ok; plan.why = bg.failureReason || "";
  await c.put(offBase() + "offplan", new Response(JSON.stringify(plan), { headers: { "Content-Type": "application/json" } }));
  for (const w of await self.clients.matchAll({ type: "window" })) w.postMessage({ type: "offbg", kept });
  return { kept, total: info.size };
}
self.addEventListener("backgroundfetchsuccess", e => e.waitUntil(offBgTake(e.registration, true).then(r => e.updateUI({ title: "Đã tải xong " + r.kept + " bài nhạc offline" })).catch(() => {})));
self.addEventListener("backgroundfetchfail", e => e.waitUntil(offBgTake(e.registration, false).then(r => e.updateUI({ title: "Đã tải " + r.kept + "/" + (r.total || 0) + " bài. Mở app để tải tiếp." })).catch(() => {})));
self.addEventListener("backgroundfetchabort", e => e.waitUntil(offBgTake(e.registration, false).catch(() => {}))); // the app was opened: it takes over
self.addEventListener("backgroundfetchclick", e => e.waitUntil(self.clients.openWindow(offBase())));

async function offFile(path){
  if (!(await offThere())) return null;
  try { const c = await caches.open(OFF); return (await c.match(offBase() + path)) || null; } catch (e){ return null; }
}

self.addEventListener("install", e => {
  self.skipWaiting();
  // keep a copy of the app right away, so the next opening is already instant
  e.waitUntil(caches.open(SHELL).then(c => c.match(shellKey()).then(hit => hit || fetch(shellKey(), { cache: "no-cache", credentials: "same-origin" })
    .then(r => { if (r.ok && !r.redirected) return c.put(shellKey(), r); }))).catch(() => {}));
});
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));

/* ---------- The app itself, kept on this device (a few hundred KB) ---------- */
const SHELL = "shell-v1";
const shellKey = () => self.registration.scope; // ".../music/"
function isShell(u){
  const s = new URL(self.registration.scope);
  return u.origin === s.origin && (u.pathname === s.pathname || u.pathname === s.pathname + "index.html");
}
async function shellOpen(e){
  let c = null, hit = null;
  try { c = await caches.open(SHELL); hit = await c.match(shellKey()); } catch (err){}
  let saving = null;
  const was = hit && hit.clone(); // (cloned now: the page reads hit itself)
  const net = fetch(shellKey(), { cache: "no-cache", credentials: "same-origin" }).then(r => {
    if (r.ok && !r.redirected && c) saving = keepShell(c, r.clone(), was);
    return r;
  });
  e.waitUntil(net.then(() => saving).catch(() => {}));
  if (hit) return hit;
  try { return await net; } catch (err){ return fetch(e.request); }
}
async function keepShell(c, r, hit){
  const fresh = await r.clone().text();
  const old = hit ? await hit.text().catch(() => "") : "";
  if (fresh === old) return;
  await c.put(shellKey(), r);
  if (hit) tellNew();
}
// the page that just opened (and any other open window) hears about the new version; told a few times,
// since a page that is still starting may not be listening yet (it ignores repeats)
function tellNew(){
  const say = async () => { for (const w of await self.clients.matchAll({ type: "window" })) w.postMessage({ type: "shell-new" }); };
  say(); setTimeout(say, 1500); setTimeout(say, 5000);
}
// Google's font: kept too (also lets the app open with no network)
async function font(req){
  try {
    const c = await caches.open(SHELL), hit = await c.match(req.url);
    if (hit) return hit;
    const r = await fetch(req.url, { mode: "cors", credentials: "omit" });
    if (r.ok) c.put(req.url, r.clone()).catch(() => {});
    return r;
  } catch (err){ return fetch(req); }
}

/* ---------- Album pictures (Drive's small copies, a few KB each), kept on this device by file ----------
   The page asks for ./cover/<picture id>?s=<px>&z=<file size>&u=<Drive's link>. Drive's links change every few hours,
   the picture does not: kept by id + size + px, it shows at once on the next opening and never needs a new link.
   The page also keeps its Local folder pictures here (./lcover/<key>-s|-l, never fetched, only looked up)
   and, as ./lcover/drive-…, those of a Drive folder shared with nobody, which it downloads with the sign-in (#102).
   Room: big Drive pictures (player 1200 px, album page 600 px, ~100-250 KB each) are the last BIG_MAX used;
   the rest (list 144 px, grids 300 px, Local 240 + 600 px, 5-60 KB) up to 3000. */
const COVERS = "covers-v1", BIG_MAX = 80;
let coverPuts = 0;
const touched = new Set();
const isBig = url => /\/lcover\/drive-.*-l$/.test(url) || /\/cover\//.test(url) && +(url.match(/-(\d+)$/) || [0, 0])[1] >= 500;
async function cover(id, p){
  const key = self.registration.scope + "cover/" + id + "-" + (p.get("z") || "0") + "-" + (p.get("s") || "0");
  const u = p.get("u") || "";
  let c = null;
  try {
    c = await caches.open(COVERS); const hit = await c.match(key);
    if (hit){
      // a big picture in use moves to the back of the line, so the ones played often are not the first let go
      if (isBig(key) && !touched.has(key)){ touched.add(key); c.put(key, hit.clone()).catch(() => {}); }
      return hit;
    }
  } catch (err){}
  if (!/^https:\/\/[a-z0-9.-]+\.googleusercontent\.com\//.test(u)) return new Response(null, { status: 404 });
  let r;
  try { r = await fetch(u, { mode: "cors", credentials: "omit" }); }
  catch (err){
    try { return await fetch(u, { mode: "no-cors", credentials: "omit" }); } // shown, just not kept
    catch (err2){ return new Response(null, { status: 503 }); }
  }
  if (r.ok && c && /^image\//.test(r.headers.get("content-type") || "")){
    const body = await r.blob();
    const keep = new Response(body, { headers: { "Content-Type": body.type || "image/jpeg", "Cache-Control": "no-store" } });
    try { touched.add(key); await c.put(key, keep.clone()); if (++coverPuts % 25 === 0 || isBig(key)) trimCovers(c); } catch (err){}
    return keep;
  }
  return r;
}
let trimming = null;
function trimCovers(c){ // oldest first (a picture used again moved to the back)
  if (!trimming) trimming = (async () => {
    try {
      let ks = await c.keys();
      const old = ks.filter(k => /\/cover\/.*-72$/.test(k.url)); // the colour pictures before #69 (the 144 one is used now)
      if (old.length){ for (const k of old) await c.delete(k); ks = ks.filter(k => !old.includes(k)); }
      const big = ks.filter(k => isBig(k.url));
      for (const k of big.slice(0, Math.max(0, big.length - BIG_MAX))) await c.delete(k);
      if (ks.length > 3000) for (const k of ks.filter(k => !isBig(k.url)).slice(0, ks.length - 2500)) await c.delete(k);
    } catch (err){}
    trimming = null;
  })();
  return trimming;
}
self.addEventListener("message", e => {
  if (e.data && e.data.type === "trimCovers") e.waitUntil(caches.open(COVERS).then(trimCovers).catch(() => {}));
});

self.addEventListener("fetch", e => {
  const u = new URL(e.request.url);
  if (e.request.method === "GET" && (u.hostname === "fonts.googleapis.com" || u.hostname === "fonts.gstatic.com")){ e.respondWith(font(e.request)); return; }
  if (u.origin !== self.location.origin || e.request.method !== "GET") return;
  // Opening the app: the copy kept on this device shows at once (no waiting on GitHub, also with no network);
  // the newest version is fetched meanwhile, and when it is new the page is told (it reloads if no music plays).
  if (e.request.mode === "navigate"){
    if (isShell(u)) e.respondWith(shellOpen(e));
    else e.respondWith(fetch(e.request.url, { cache: "no-cache", credentials: "same-origin" })
      .then(r => (r.ok && !r.redirected) ? r : fetch(e.request))
      .catch(() => fetch(e.request)));
    return;
  }
  const oc = u.pathname.match(/\/offcover\/([A-Za-z0-9_-]{10,}-[sl])$/);
  if (oc){ e.respondWith(offFile("offcover/" + oc[1]).then(r => r || new Response("", { status: 404 }))); return; }
  const cv = u.pathname.match(/\/cover\/([A-Za-z0-9_-]{10,})$/);
  if (cv){ e.respondWith(cover(cv[1], u.searchParams)); return; }
  const m = u.pathname.match(/\/stream\/([A-Za-z0-9_-]{10,})$/);
  if (!m) return;
  e.respondWith(stream(m[1], u.searchParams, e.request, e));
});

// The part of a song a player asks for ("Range"): null = all of it, false = outside the song; to = where it asked to stop
function spanOf(range, size){
  const m = range && /^bytes=(\d*)-(\d*)$/.exec(range.trim()); if (!m) return null;
  let start = 0, end = size - 1;
  if (m[1] === "" && m[2] !== "") start = Math.max(0, size - Number(m[2]));
  else { start = Number(m[1] || 0); if (m[2] !== "") end = Math.min(Number(m[2]), size - 1); }
  return start >= size || start > end ? false : { start, end, to: m[2] === "" ? Infinity : Number(m[2]) };
}
const outside = size => new Response(null, { status: 416, headers: { "Content-Range": "bytes */" + size } });
const soundHead = type => new Headers({ "Content-Type": type, "Accept-Ranges": "bytes", "Cache-Control": "no-store" });
function partial206(body, type, start, end, size){
  const h = soundHead(type);
  h.set("Content-Range", "bytes " + start + "-" + end + "/" + size); h.set("Content-Length", String(end - start + 1));
  return new Response(body, { status: 206, headers: h });
}
// a song (or its box) that is all here: the whole of it, or the part asked for. get(start, end) gives the bytes
async function answer(range, size, type, get){
  const at = spanOf(range, size);
  if (at === false) return outside(size);
  if (at) return partial206(await get(at.start, at.end), type, at.start, at.end, size);
  const h = soundHead(type); h.set("Content-Length", String(size));
  return new Response(await get(0, size - 1), { status: 200, headers: h });
}
// Drive's key for older shared links, when the song has one
const rkHead = rk => rk ? { "X-Goog-Drive-Resource-Keys": rk } : {};
// FLAC on its way to the player: broken pictures become empty padding (audioAt: where the music starts, if known)
async function patched(body, id, start, audioAt, key, rk, tk){
  try {
    if (start === 0) return body.pipeThrough(liveFlac(id));
    if (audioAt && start >= audioAt) return body;
    const map = maps.get(id) || await walkFlac(id, key, rk, tk).catch(() => null);
    if (map && map.pics.length && start < map.end) return body.pipeThrough(knownFlac(map.pics, start));
  } catch (e){}
  return body;
}

async function stream(id, p, req, e){
  const key = p.get("k") || "", size = Number(p.get("n")) || 0, type = p.get("t") || "audio/mpeg", rk = p.get("rk") || "";
  const src = p.get("src"); // only a Tailscale address, and only for a server song
  if (src && id.startsWith("nv-") && /^https:\/\/[a-z0-9.-]+\.ts\.net\/rest\/stream\?/.test(src)) srcs.set(id, src);
  if (!p.get("w")){ // downloaded on this phone: play the copy, no network needed
    const off = await offFile("off/" + id);
    if (off && req.headers.get("x-mhd-warm") === "1") return new Response(null, { status: 204 }); // already here, nothing to warm
    if (off) try { return await offStream(id, await off.blob(), type, req.headers.get("range"), p.get("f") === "1"); } catch (e){}
  }
  const tk = p.get("au") === "1" ? await bearer() : "";
  const range = req.headers.get("range");
  const w = p.get("w");
  if (w === "caf" && p.get("q") === "1" && size >= QUICK_MIN && !odds.has(id)){
    try { return await quickStream(e, id, key, rk, range, size, p); }
    // (a player already past the start holds the quick kind of CAF: it must not get bytes of the other one, it loads the song again)
    catch (err){ if (err !== ODD || !/^bytes=0-/.test(range || "bytes=0-")) return new Response("network", { status: 503, headers: { "Content-Type": "text/plain" } }); }
  }
  if (w === "1" || w === "caf") return boxStream(id, key, rk, tk, range, w === "caf" ? "caf" : "webm");
  if (w === "fcaf") return fcafStream(id, key, rk, tk, range, size, p);
  if (req.headers.get("x-mhd-warm") === "1"){ warmUp(id, key, rk, tk, size); return new Response(null, { status: 204 }); }
  const at = size ? spanOf(range, size) : null, partial = !!at;
  if (at === false) return outside(size);
  const start = at ? at.start : 0;
  // Answer at most 16 MB at a time; the player asks again for the rest when it needs it.
  // Short answers keep the phone light and let a stuck download recover.
  const end = at ? Math.min(at.end, start + PIECE - 1) : size - 1;
  const flac = p.get("f") === "1", audioAt = Number(p.get("a")) || 0;
  const wp = partial && start === 0 ? warms.get(id) : null;
  const head = wp ? await wp : null;
  // the song kept in memory (see memFor): any part already here, or arriving within a moment, comes from there (a new one
  // only for a player or a real part of the song, not for the page's short checks. Apple's player first asks for 2 bytes:
  // the download starts right there, one trip to Drive less before the sound, #110)
  const mem = partial ? memFor(id, size, key, rk, p, head, /^(audio|video)$/.test(req.destination) || at.to - start >= 1048576) : null;
  if (mem && memServe(mem, start)){
    return partial206(memStream(mem, start, end), type, start, end, size); // (FLAC pictures are already padding there, see memPics)
  }
  if (head && head.length){
    const ask = again(id, key, rk, p);
    const body = withHead(head.length > end ? head.subarray(0, end + 1) : head,
      head.length > end ? null : keepOn(ask(head.length, end), head.length, end, ask));
    return partial206(flac ? await patched(body, id, 0) : body, type, 0, end, size);
  }
  const headers = rkHead(rk);
  if (partial) headers.Range = "bytes=" + start + "-" + end;
  else if (range) headers.Range = range;
  let up;
  try {
    up = await drive(id, key, headers, tk);
  } catch (e){
    return new Response("network", { status: 503, headers: { "Content-Type": "text/plain" } });
  }
  if (!up.ok){
    return new Response(await up.text(), { status: up.status, headers: { "Content-Type": "application/json" } });
  }
  let body = up.body;
  // read ahead, and pick the song up again where it stopped if the connection drops or hangs (see keepOn)
  if (partial && body) body = keepOn(up, start, end, again(id, key, rk, p));
  if (partial && body && mem) body = memTee(mem, body, start, end); // a seek past the song memory (#88)
  if (flac && body) body = await patched(body, id, start, audioAt, key, rk, tk);
  if (partial) return partial206(body, type, start, end, size);
  const h = soundHead(type), len = up.headers.get("content-length");
  if (len) h.set("Content-Length", len);
  return new Response(body, { status: up.status, headers: h });
}

// A downloaded song, any part of it (the copy is the file exactly as on Drive; pictures are patched on the way out, as above)
function offStream(id, blob, type, range, flac){
  return answer(range, blob.size, type, async (start, end) => {
    const body = blob.slice(start, end + 1).stream();
    if (!flac) return body;
    const map = maps.get(id) || await walkBlob(id, blob).catch(() => null);
    return map && map.pics.length && start < map.end ? body.pipeThrough(knownFlac(map.pics, start)) : body;
  });
}
const walkBlob = (id, blob) => walk(id, async (a, b) => new Uint8Array(await blob.slice(a, b + 1).arrayBuffer()));
/* The next song's first 1.5 MB, fetched about 40 s before the current one ends (the page asks), kept in memory
   (last 2 only, nothing stored): the next song then starts at once instead of waiting for Drive to answer.
   The rest of it is asked from Drive the moment the player wants the song, while the start already plays. */
const WARM = 1536 * 1024;
const warms = new Map(); // song id -> Promise of its first bytes (or null)
function warmUp(id, key, rk, tk, size){
  if (warms.has(id) || mems.has(id) || !(size > 0)) return;
  const pr = drive(id, key, { Range: "bytes=0-" + (Math.min(WARM, size) - 1), ...rkHead(rk) }, tk).then(r => r.status === 206 ? r.arrayBuffer().then(b => new Uint8Array(b)) : null).catch(() => null);
  pr.then(b => { if (!b && warms.get(id) === pr) warms.delete(id); });
  warms.set(id, pr);
  while (warms.size > 2) warms.delete(warms.keys().next().value);
}
// the kept start, then the rest from Drive (already being asked for, read when the start has been handed over)
function withHead(head, rest){
  const reader = rest ? rest.getReader() : null;
  let sent = false;
  return new ReadableStream({
    async pull(ctl){
      if (!sent){ sent = true; ctl.enqueue(head.slice()); if (!reader) ctl.close(); return; } // (a copy: the kept start stays whole)
      try {
        const { done, value } = await reader.read();
        if (done) ctl.close(); else ctl.enqueue(value);
      } catch (e){ ctl.error(e); }
    },
    cancel(){ if (reader) reader.cancel().catch(() => {}); }
  });
}
/* A song's bytes from..to (both included) coming from Drive, made sturdy (#63):
   - read ahead up to 8 MB into memory, so a short slow moment on the network is not heard as a stutter
   - if the connection drops, ends early or sends nothing for 8 s, the rest is asked for again from the byte where it
     stopped (up to 5 tries in a row, waiting a little longer each time), so the player never notices.
   Before, any drop reached the player as an error: a short stop, and after 2 drops the song started over. */
const AHEAD = 8 * 1024 * 1024, HANG = 8000, TRIES = 5;
const again = (id, key, rk, p) => async (a, b) =>
  drive(id, key, { Range: "bytes=" + a + "-" + b, ...rkHead(rk) }, p.get("au") === "1" ? await bearer() : "");
function keepOn(first, from, to, ask, ahead = AHEAD){
  let pos = from, tries = 0, reader = null, up = first, done = false;
  const wait = ms => new Promise(r => setTimeout(r, ms));
  async function open(){ // a reader that starts exactly at pos
    for (;;){
      let r = null, hard = false;
      try {
        r = await up;
        if (r.status === 206 && r.body){
          const cr = /bytes (\d+)-/.exec(r.headers.get("content-range") || "");
          if (!cr || Number(cr[1]) === pos) return r.body.getReader();
          if (Number(cr[1]) < pos) return slice(r.body, pos - Number(cr[1]), to - pos + 1).getReader();
        } else if (r.status === 200 && r.body) return slice(r.body, pos, to - pos + 1).getReader(); // Drive sent the whole file
        else if (r.status >= 400 && r.status !== 429 && r.status < 500) hard = true; // refused (blocked, gone): no point asking again
        if (r.body) r.body.cancel().catch(() => {});
      } catch (e){}
      up = null;
      if (hard || ++tries > TRIES) throw new Error("drive " + (r ? r.status : "gone"));
      await wait(Math.min(4000, 600 * tries));
      if (done) throw new Error("cancelled");
      up = ask(pos, to);
    }
  }
  return new ReadableStream({
    async pull(ctl){
      for (;;){
        if (pos > to){ ctl.close(); return; }
        try {
          if (!reader) reader = await open();
          let timer;
          const res = await Promise.race([reader.read(), new Promise((_, no) => { timer = setTimeout(() => no(new Error("hang")), HANG); })]);
          clearTimeout(timer);
          if (res.done) throw new Error("short");
          let v = res.value;
          if (!v || !v.length) continue;
          if (pos + v.length - 1 > to) v = v.subarray(0, to - pos + 1);
          pos += v.length; tries = 0;
          ctl.enqueue(v); return;
        } catch (e){
          if (done) return;
          if (reader){ reader.cancel().catch(() => {}); reader = null; }
          if (/^drive/.test(e && e.message) || ++tries > TRIES){ ctl.error(e); return; }
          await wait(Math.min(4000, 600 * tries));
          up = ask(pos, to);
        }
      }
    },
    cancel(){ done = true; if (reader) reader.cancel().catch(() => {}); else if (up) Promise.resolve(up).then(r => r && r.body && r.body.cancel()).catch(() => {}); }
  }, { highWaterMark: ahead, size: c => c.byteLength });
}
/* Song memory (#63, #88): once a song is asked for, the worker downloads ALL of it into memory (RAM only, nothing is
   stored on the device; the playing song and the next one). The player's requests are answered from there, so a seek
   to any part already here is instant, and a network drop is picked up where it stopped (keepOn).
   #88 (user, 11/12: "bấm vô bài nào thì nguyên bài tải về RAM, tua cho lẹ"): a seek past what has arrived no longer goes
   to Drive on the side (a second download of the same bytes, slow): the download itself jumps to the seek point, goes
   on to the end from there, then comes back for the part it skipped. Bigger songs fit now (hi-res ones were left out on
   iPhone at 60 MB), within a total for all kept songs; when a new song needs room, the one used longest ago goes. */
const SAFARI = /AppleWebKit/.test(self.navigator.userAgent) && !/Chrome|Chromium|Android|CriOS|FxiOS/.test(self.navigator.userAgent);
const MEM_MAX = (SAFARI ? 160 : 200) * 1024 * 1024, MEM_ALL = (SAFARI ? 240 : 300) * 1024 * 1024, MEM_KEEP = 2, MEM_NEAR = 3 * 1024 * 1024;
const MEM_BIG = 300 * 1024 * 1024, MEM_BIG_ALL = 600 * 1024 * 1024; // the Mac app (?mm=1): plenty of memory, and hi-res songs are big (KILLA: 65 MB)
const mems = new Map(); // song id -> { size, buf, segs (parts here: [from, to) sorted), got (here from the start), cur, segEnd, wants (seek points, newest first), done, failed, stop, wake }, the newest last
function memFor(id, size, key, rk, p, head, make){
  let m = mems.get(id);
  if (m && m.size === size && m.buf){
    mems.delete(id); mems.set(id, m); // the newest last
    if (m.failed){ m.failed = false; memRun(m, key, rk, p); } // gave up earlier: go on from where it stopped
    return m;
  }
  const big = p && p.get("mm") === "1";
  if (!make || !(size > 0) || size > (big ? MEM_BIG : MEM_MAX)) return null;
  // room: the songs used longest ago go first (at most MEM_KEEP kept, and all of them together within the total)
  const all = big ? MEM_BIG_ALL : MEM_ALL;
  let used = size; for (const x of mems.values()) used += x.size;
  while (mems.size && (mems.size >= MEM_KEEP || used > all)){
    const [k, old] = mems.entries().next().value; used -= old.size; memDrop(k);
  }
  m = { id, size, buf: null, segs: [], got: 0, cur: -1, segEnd: 0, wants: [], jump: false, rd: null, done: false, failed: false, stop: false, wake: [],
    walk: p.get("f") === "1" ? { p: 0, pics: [] } : null, pre: null };
  try { m.buf = new Uint8Array(size); } catch (e){ return null; }
  if (head && head.length){ const n = Math.min(head.length, size); m.buf.set(head.subarray(0, n)); memAdd(m, 0, n); }
  const audioAt = Number(p.get("a")) || 0; // (known from the song's tags)
  if (m.walk && audioAt > 2 * TEE && audioAt < size){ const from = audioAt - 65536; m.pre = { from, to: audioAt, up: again(id, key, rk, p)(from, size - 1) }; m.pre.up.catch(() => {}); } // (a little before: other blocks may follow the picture)
  memPics(m);
  mems.set(id, m); warms.delete(id);
  memRun(m, key, rk, p);
  return m;
}
function memDrop(id){ // let go of a song kept in memory
  const m = mems.get(id); if (!m) return;
  mems.delete(id); m.stop = true; m.buf = null;
  if (m.rd) m.rd.cancel().catch(() => {});
  memPre(m); memPing(m); if (fcafSaid.delete(id)) fcafTell("fcafGone", id);
}
function memAdd(m, a, b){ // bytes a..b-1 are here now
  const s = m.segs; s.push([a, b]); s.sort((x, y) => x[0] - y[0]);
  const out = [];
  for (const x of s){ const l = out[out.length - 1]; if (l && x[0] <= l[1]){ if (x[1] > l[1]) l[1] = x[1]; } else out.push([x[0], x[1]]); }
  m.segs = out; m.got = out.length && out[0][0] === 0 ? out[0][1] : 0;
}
function memAvail(m, pos){ for (const x of m.segs){ if (x[0] <= pos && pos < x[1]) return x[1]; if (x[0] > pos) break; } return -1; } // end of the part here that holds pos
/* Album pictures inside a FLAC (often several MB, before the music) are turned into empty padding right in the memory: they
   count as here at once, and the download goes on after them (#110). When the page knows where the music starts, that part
   is asked for together with the song's first bytes (pre). m.walk: how far the file's blocks were followed */
function memPics(m){
  for (let w; (w = m.walk) && memAvail(m, w.p) >= w.p + 4;){
    const b = m.buf, p = w.p;
    if (!p){ if (isFlac(b)) w.p = 4; else m.walk = null; continue; }
    const last = b[p] & 0x80, next = p + 4 + ((b[p + 1] << 16) | (b[p + 2] << 8) | b[p + 3]);
    if ((b[p] & 0x7f) === 6){
      b[p] = last | 1; w.pics.push(p);
      if (next < m.size) memAdd(m, p + 4, next);
      if (next > m.cur + TEE){ m.jump = true; if (m.rd) m.rd.cancel().catch(() => {}); }
    }
    w.p = next;
    if (last){ maps.set(m.id, { pics: w.pics, end: next }); m.walk = null; if (!m.jump) memPre(m); }
  }
}
function memPre(m, pos){ // the part asked for early, if it can go on from pos (keepOn passes over the bytes before); else it is dropped
  const x = m.pre;
  if (x && pos < x.from) return null; // the song's first bytes: not yet
  m.pre = null;
  if (x && pos <= x.to) return x.up;
  if (x) x.up.then(r => r.body && r.body.cancel()).catch(() => {});
}
function memGap(m){ // the next part to download: from where the player asked last (a seek), the seek before, …, else from the start
  for (const from of m.wants.concat(0)){
    let pos = from;
    for (const x of m.segs) if (x[0] <= pos && pos < x[1]) pos = x[1];
    if (pos < m.size){ let to = m.size; for (const x of m.segs) if (x[0] > pos){ to = x[0]; break; } return [pos, to]; }
  }
  return null;
}
// a request for the song from byte pos can be answered from memory: that part is here, or arriving in a moment
function memServe(m, pos){
  if (!m.buf || m.failed) return false;
  if (m.done || memAvail(m, pos) > pos) return true;
  // "a moment": what the download brings in about half a second at the speed it is going (#88; a fixed 3 MB could be
  // several seconds of waiting on a slow network)
  return m.cur >= 0 && m.cur <= pos && pos < m.segEnd && pos - m.cur <= Math.min(MEM_NEAR, Math.max(262144, (m.bps || 0) * 0.6));
}
// the download goes to pos now (then on to the end, then back for what it skipped)
function memJump(m, pos){
  if (!m.buf || m.stop || memServe(m, pos)) return;
  m.wants = [pos].concat(m.wants.filter(x => x !== pos)).slice(0, 4); m.jump = true;
  if (m.rd) m.rd.cancel().catch(() => {});
  if (m.failed){ m.failed = false; m.restart && m.restart(); }
}
/* A seek past what the song memory has: the first 1 MB comes straight from Drive (a player looking for the right spot
   asks for many short bits, each answered at once, without moving the download), and is kept in memory too. A request
   that goes on past that 1 MB is real playing: the download jumps there and the rest comes from memory, so the same
   bytes are never downloaded twice and every later seek into this part is instant. */
const TEE = 1048576;
function memTee(m, body, start, end){
  const rd = body.getReader(); let pos = start, src = rd;
  return new ReadableStream({
    async pull(ctl){
      if (src !== rd){ try { const r = await src.read(); if (r.done) ctl.close(); else ctl.enqueue(r.value); } catch (e){ ctl.error(e); } return; }
      let r; try { r = await rd.read(); } catch (e){ ctl.error(e); return; }
      if (r.done){ ctl.close(); return; }
      const v = r.value, n = Math.min(v.length, m.size - pos);
      if (m.buf && !m.stop && n > 0){ m.buf.set(n < v.length ? v.subarray(0, n) : v, pos); memAdd(m, pos, pos + n); memPing(m); }
      pos += v.length; ctl.enqueue(v);
      if (pos - start >= TEE && pos <= end && m.buf && !m.stop){
        rd.cancel().catch(() => {});
        memJump(m, pos);
        src = memStream(m, pos, end).getReader();
      }
    },
    cancel(){ rd.cancel().catch(() => {}); if (src !== rd) src.cancel().catch(() => {}); }
  });
}
async function memRun(m, key, rk, p){
  m.restart = () => memRun(m, key, rk, p);
  if (m.running) return;
  m.running = true;
  try {
    const ask = again(m.id, key, rk, p);
    for (;;){
      if (m.stop || !m.buf) return;
      const gap = memGap(m);
      if (!gap) break;
      m.jump = false; m.cur = gap[0]; m.segEnd = gap[1]; m.rt0 = 0;
      const rd = keepOn(memPre(m, gap[0]) || ask(gap[0], gap[1] - 1), gap[0], gap[1] - 1, ask, 0).getReader();
      m.rd = rd;
      try {
        for (;;){
          if (m.stop || m.jump){ rd.cancel().catch(() => {}); break; }
          const { done, value } = await rd.read();
          if (done || !m.buf) break;
          const n = Math.min(value.length, m.segEnd - m.cur); if (n <= 0) break;
          m.buf.set(n < value.length ? value.subarray(0, n) : value, m.cur); memAdd(m, m.cur, m.cur + n); m.cur += n;
          memPics(m);
          const now = Date.now(); if (!m.rt0){ m.rt0 = now; m.rn = 0; } m.rn += n; // download speed, for memServe
          if (now - m.rt0 >= 1000){ const r = m.rn * 1000 / (now - m.rt0); m.bps = m.bps ? 0.6 * m.bps + 0.4 * r : r; m.rt0 = now; m.rn = 0; }
          memPing(m);
        }
      } catch (e){ if (!m.stop && !m.jump){ m.failed = true; m.cur = -1; m.rd = null; memPing(m); return; } }
      m.rd = null; m.cur = -1;
    }
    if (!m.buf) return;
    m.done = true;
  } finally { m.running = false; memPre(m); }
  memPing(m);
  if (m.done && p && p.get("ap") === "1") fcafReady(m.id, m.size, p);
}
// The phone is short of memory (the Android app says so, #88): keep only the playing song (the page names it), free the rest.
self.addEventListener("message", e => {
  const d = e.data || {}; if (d.type !== "memLow") return;
  for (const k of Array.from(mems.keys())) if (k !== d.keep) memDrop(k);
  warms.clear();
});
// A song file just changed on Drive (#91, a heart written into it): forget everything known about its old bytes
self.addEventListener("message", e => {
  const d = e.data || {}; if (d.type !== "forget" || !d.id) return;
  const id = String(d.id);
  maps.delete(id); oggs.delete(id); boxed.delete("caf:" + id); boxed.delete("webm:" + id); warms.delete(id); fcafs.delete(id);
  odds.delete(id); // (quicks stays: only its tags changed, and a player may be in the middle of it)
  memDrop(id);
});
function memPing(m){ const w = m.wake; m.wake = []; for (const f of w) f(); }
function memStream(m, start, end){ // bytes start..end from memory, waiting for the download where they have not arrived yet
  let pos = start;
  return new ReadableStream({
    async pull(ctl){
      for (;;){
        if (pos > end){ ctl.close(); return; }
        const e = m.buf ? memAvail(m, pos) : -1;
        if (e > pos){ const n = Math.min(e, end + 1, pos + 262144); ctl.enqueue(m.buf.slice(pos, n)); pos = n; return; }
        if (!m.buf || m.failed || m.done){ ctl.error(new Error("song memory")); return; }
        await new Promise(r => m.wake.push(r));
      }
    }
  });
}

// Opus as CAF or WebM: made once from the whole song, then any part of it can be handed out
const lru = (m, k, v) => { m.delete(k); m.set(k, v); while (m.size > 3) m.delete(m.keys().next().value); return v; };
function oggFor(id, key, rk, tk){
  const had = oggs.get(id);
  if (had) return lru(oggs, id, had);
  const pr = (async () => {
    const r = await drive(id, key, rkHead(rk), tk);
    if (!r.ok) throw { status: r.status, text: await r.text().catch(() => "") };
    return new Uint8Array(await r.arrayBuffer());
  })();
  pr.catch(() => { if (oggs.get(id) === pr) oggs.delete(id); });
  return lru(oggs, id, pr);
}
async function boxFor(id, key, rk, tk, kind){
  const k = kind + ":" + id, had = boxed.get(k);
  if (had) return lru(boxed, k, had);
  const d = await oggFor(id, key, rk, tk);
  return lru(boxed, k, kind === "caf" ? oggToCaf(d) : oggToWebm(d));
}
async function boxStream(id, key, rk, tk, range, kind){
  let w;
  try { w = await boxFor(id, key, rk, tk, kind); }
  catch (e){
    if (e && e.status) return new Response(e.text || "", { status: e.status, headers: { "Content-Type": "application/json" } });
    return new Response(String((e && e.message) || "convert"), { status: e instanceof TypeError ? 503 : 415, headers: { "Content-Type": "text/plain" } });
  }
  return answer(range, w.length, kind === "caf" ? "audio/x-caf" : "audio/webm", (start, end) => w.slice(start, end + 1));
}

/* ---------- Opus on Apple's player, started at once (?w=caf&q=1, #110) ----------
   A CAF says in its first bytes how big every packet is, which is only known once the whole song is here: that is why the
   first tap on an Opus song used to wait for all of it. Opus allows a packet to be padded (the player throws the padding
   away, the sound stays the same to the bit), so here every packet is padded to the same size. How many packets there are
   and the exact length stand in the last two pages of the file. So: ask for the start and the end of the song at the same
   time, make the CAF's header, and hand out the rest while it downloads. The padding is made on this device, never
   downloaded or kept. A file laid out in any other way (ODD) is converted whole, as before. */
const PAD = 1280; // a 20 ms packet is at most 1276 bytes
const OGG_FULL = 27 + 255 + 65025; // a full Ogg page, in bytes
const TAIL = 2 * OGG_FULL, QUICK_MIN = 4 * TAIL; // (shorter songs come down in a moment anyway)
const quicks = new Map(); // song id -> the song as it comes in (see quickNew), last 3 kept
const odds = new Set(); // songs that need the whole conversion
const ODD = new Error("odd opus");

const isOgg = (d, p) => d[p] === 0x4F && d[p + 1] === 0x67 && d[p + 2] === 0x67 && d[p + 3] === 0x53;
function oggPage(d, p){ // the page at p, or null when it is not all here yet
  if (p + 27 > d.length || p + 27 + d[p + 26] > d.length) return null;
  if (!isOgg(d, p)) throw ODD;
  const v = new DataView(d.buffer, d.byteOffset + p, 27), lace = d.subarray(p + 27, p + 27 + d[p + 26]);
  const at = p + 27 + lace.length, end = lace.reduce((x, y) => x + y, at);
  return end > d.length ? null : { serial: v.getUint32(14, true), gp: v.getInt32(10, true) * 4294967296 + v.getUint32(6, true), goesOn: !!(d[p + 5] & 1), lace, at, end };
}
// from the end of the file: { gp: the last sample, prev: the last sample of the page before, more: packets that end in the
// last page, at: the last sample before the packets in list (the song's last few seconds) }
function oggTail(b){
  const pages = [];
  for (let i = b.length - 27, end = b.length; i >= 0; i--){
    const g = isOgg(b, i) && oggPage(b, i);
    if (g && g.end === end){ pages.unshift(g); end = i; }
  }
  const last = pages[pages.length - 1], prev = pages[pages.length - 2];
  if (!prev || pages.some(g => g.serial !== last.serial)) throw ODD;
  const first = pages.findIndex(g => g.gp >= 0 && g.lace[g.lace.length - 1] < 255), list = [];
  let part = new Uint8Array(0);
  if (first >= 0) for (const g of pages.slice(first + 1)) part = oggPackets(b, g, part, x => list.push(x));
  return { serial: last.serial, gp: last.gp, prev: prev.gp, more: last.lace.filter(x => x < 255).length, at: first < 0 ? 0 : pages[first].gp, list };
}
// the packets of page g, each handed to take; part: the start of one that goes on from the page before. Gives back the part left over
function oggPackets(d, g, part, take){
  let at = g.at, from = at;
  for (const L of g.lace){
    at += L;
    if (L === 255) continue;
    let b = d.subarray(from, at);
    if (part.length){ const o = new Uint8Array(part.length + b.length); o.set(part); o.set(b, part.length); b = o; part = o.subarray(0, 0); }
    take(b); from = at;
  }
  if (from === at) return part;
  const o = new Uint8Array(part.length + at - from); o.set(part); o.set(d.subarray(from, at), part.length); return o;
}
// A big album picture inside the song's tags is not worth waiting for: how far into the tags the first one goes that runs
// off their first page (b), or else the last one
function tagsEnd(b){
  const v = new DataView(b.buffer, b.byteOffset, b.length);
  let p = 12 + v.getUint32(8, true); // (after "OpusTags" and the encoder's name: how many there are, then each with its size)
  if (p + 4 > b.length) return p;
  let left = v.getUint32(p, true); p += 4;
  for (; left > 0 && p + 4 <= b.length; left--) p += 4 + v.getUint32(p, true);
  return p;
}
function quickNew(id, key, rk, size, p){
  // data: the packets one after the other, offs: where each one starts (and the last one ends), part: one not whole yet
  // end: the song's last packets (from packet endAt on), here from the start: Apple's player looks at the end first
  const q = { size, data: new Uint8Array(size), offs: [0], rest: new Uint8Array(0), part: new Uint8Array(0), end: [], endAt: Infinity, headers: 0, spp: 0, head: null, skip: 0, failed: null, wake: [] };
  const ask = again(id, key, rk, p), a = size - TAIL;
  const tail = new Response(keepOn(ask(a, size - 1), a, size - 1, ask)).arrayBuffer().then(b => oggTail(new Uint8Array(b)));
  q.whole = quickRun(q, ask).catch(e => {
    q.failed = e;
    if (e === ODD) odds.add(id);
    if (quicks.get(id) === q) quicks.delete(id); // asked for again: from the start
    memPing(q);
  });
  q.ready = (async () => {
    const { serial, gp, prev, more, at, list } = await tail;
    await quickWait(q, () => q.offs.length > 1);
    const n = prev / q.spp + more, total = n * q.spp;
    if (serial !== q.serial || !(prev >= 0) || !Number.isInteger(n) || total <= q.pre) throw ODD;
    const table = []; for (let i = 0; i < n; i++) vlq(PAD, table);
    if (list.length && at / q.spp + list.length === n){ list.forEach(b => quickCheck(q, b)); q.end = list; q.endAt = n - list.length; }
    q.n = n; q.head = opusCafHead(q.ch, q.pre, gp, n, total, q.spp, table, n * PAD);
    return q;
  })();
  q.ready.catch(e => { q.failed = e; });
  return q;
}
async function quickWait(q, here){ // until here() is so
  while (!here()){ if (q.failed) throw q.failed; await new Promise(r => q.wake.push(r)); }
}
const quickPacket = (q, k) => k < q.offs.length - 1 ? q.data.subarray(q.offs[k], q.offs[k + 1]) : q.end[k - q.endAt]; // undefined: not here yet
function quickCheck(q, b){ // only packets of one frame, all of the same length
  const spp = opusFrames(b);
  if (!q.spp) q.spp = spp;
  if (!spp || spp !== q.spp || b[0] & 3 || b.length > 1276) throw ODD;
}
async function quickRun(q, ask){
  for (let pos = 0; pos < q.size;){
    const rd = keepOn(ask(pos, q.size - 1), pos, q.size - 1, ask, 0).getReader();
    for (;;){
      const { done, value } = await rd.read();
      if (q.failed){ rd.cancel().catch(() => {}); throw q.failed; }
      if (done) break;
      pos += value.length;
      quickFeed(q, value);
      memPing(q);
      if (q.skip > pos + 1048576){ rd.cancel().catch(() => {}); pos = q.skip; q.skip = 0; q.rest = new Uint8Array(0); break; }
    }
  }
  await q.ready;
  if (q.offs.length !== q.n + 1) throw ODD;
}
function quickFeed(q, v){ // bytes that just came in: takes the packets out of every page that is whole
  const d = new Uint8Array(q.rest.length + v.length); d.set(q.rest); d.set(v, q.rest.length);
  let p = 0;
  for (let g; (g = oggPage(d, p)); p = g.end) quickPage(q, d, p, g);
  q.rest = d.slice(p);
}
function quickPage(q, d, p, g){
  if (!q.headers){ // the first page: the song's kind
    const h = d.subarray(g.at, g.end);
    if (String.fromCharCode(...h.subarray(0, 8)) !== "OpusHead" || h.length < 19 || h[9] < 1 || h[9] > 2 || h[18] !== 0) throw ODD;
    q.serial = g.serial; q.ch = h[9]; q.pre = h[10] | h[11] << 8; q.headers = 1; q.fed = g.end - p;
    return;
  }
  if (g.serial !== q.serial) throw ODD;
  if (q.headers === 1){ // the tags, on pages of their own
    if (!g.goesOn && g.end - p === OGG_FULL) q.skip = q.fed + Math.floor((tagsEnd(d.subarray(g.at, g.end)) - 1) / 65025) * OGG_FULL;
    if (g.lace[g.lace.length - 1] < 255) q.headers = 2;
    return;
  }
  q.part = oggPackets(d, g, q.part, b => {
    quickCheck(q, b);
    const at = q.offs[q.offs.length - 1];
    q.data.set(b, at); q.offs.push(at + b.length);
  });
  // the times written in the file must match what was counted (the last page's may be cut a little short)
  const at48 = (q.offs.length - 1) * q.spp;
  if (g.gp >= 0 && (g.gp > at48 || g.gp <= at48 - g.lace.length * q.spp)) throw ODD;
}
// packet b padded to PAD bytes, into out at o (which holds zeros): "one frame, padded", how much padding, the frame, zeros
function padInto(b, out, o){
  let pad = PAD - 1 - b.length;
  out[o++] = b[0] | 3; out[o++] = 0x41;
  for (pad--; pad >= 255; pad -= 255) out[o++] = 255;
  out[o++] = pad;
  out.set(b.subarray(1), o);
}
function quickBody(q, start, end){ // bytes start..end of the CAF, waiting for the download where it has not arrived yet
  const H = q.head.length; let pos = start;
  return new ReadableStream({
    async pull(ctl){
      if (pos > end){ ctl.close(); return; }
      if (pos < H){ const to = Math.min(H, end + 1); ctl.enqueue(q.head.slice(pos, to)); pos = to; return; }
      const k = Math.floor((pos - H) / PAD), from = H + k * PAD;
      await quickWait(q, () => quickPacket(q, k));
      const list = [], most = Math.min(200, Math.floor((end - H) / PAD) + 1 - k);
      for (let b; list.length < most && (b = quickPacket(q, k + list.length)); ) list.push(b);
      const out = new Uint8Array(list.length * PAD);
      list.forEach((b, i) => padInto(b, out, i * PAD));
      const part = out.subarray(pos - from, end + 1 - from);
      ctl.enqueue(part); pos += part.length;
    }
  });
}
async function quickStream(e, id, key, rk, range, size, p){
  const q = lru(quicks, id, quicks.get(id) || quickNew(id, key, rk, size, p));
  e.waitUntil(q.whole);
  await q.ready;
  return answer(range, q.head.length + q.n * PAD, "audio/x-caf", (start, end) => quickBody(q, start, end));
}

/* #74 FLAC for Apple's player (?w=fcaf): the same song in Apple's CAF box, which it seeks exactly (see flacToCaf).
   That needs the whole file: the copy downloaded to the device, or the song memory once all of it is there. The page
   starts a song as FLAC (at once) and moves to this on a seek once told it is ready ("fcaf"); the next song waits in
   this box from the start. */
const fcafs = new Map(); // song id -> { size, head, audio, end, m (song memory) or blob (downloaded copy) }, last 3
const fcafSaid = new Set(); // songs the pages were told about
function fcafTell(type, id){
  self.clients.matchAll({ type: "window" }).then(ws => { for (const w of ws) w.postMessage({ type, id }); }).catch(() => {});
}
async function fcafFor(id, key, rk, tk, size, p){
  const had = fcafs.get(id);
  if (had && had.bad) throw new Error("not a plain FLAC");
  if (had && (had.blob || (had.m && had.m.buf && mems.get(id) === had.m))) return lru(fcafs, id, had);
  const off = await offFile("off/" + id);
  if (off){
    const blob = await off.blob(), c = flacToCaf(new Uint8Array(await blob.arrayBuffer()));
    if (!c){ lru(fcafs, id, { bad: true }); throw new Error("not a plain FLAC"); }
    return lru(fcafs, id, { size: blob.size, head: c.head, audio: c.audio, end: c.end, blob });
  }
  const m = memFor(id, size, key, rk, p, null, true);
  if (!m) throw new Error("too big to keep");
  while (!m.done){ if (m.failed || !m.buf) throw new TypeError("download"); await new Promise(r => m.wake.push(r)); }
  if (!m.buf) throw new TypeError("download");
  const c = flacToCaf(m.buf);
  if (!c){ lru(fcafs, id, { bad: true }); throw new Error("not a plain FLAC"); }
  fcafSaid.add(id); fcafTell("fcaf", id);
  return lru(fcafs, id, { size, head: c.head, audio: c.audio, end: c.end, m });
}
function fcafReady(id, size, p){ fcafFor(id, p.get("k") || "", p.get("rk") || "", "", size, p).catch(() => {}); }
async function fcafStream(id, key, rk, tk, range, size, p){
  let x;
  try { x = await fcafFor(id, key, rk, tk, size, p); }
  catch (e){ return new Response(String((e && e.message) || "fcaf"), { status: e instanceof TypeError ? 503 : 415, headers: { "Content-Type": "text/plain" } }); }
  if (x.m){ mems.delete(id); mems.set(id, x.m); } // the playing song stays in memory
  const H = x.head.length;
  return answer(range, H + x.end - x.audio, "audio/x-caf", (start, end) => fcafBody(x, start, end));
}
function fcafBody(x, start, end){
  const H = x.head.length;
  // the header, then the music bytes straight from memory / the downloaded copy
  const a = x.audio + Math.max(0, start - H), b = x.audio + end - H;
  const rest = b >= a ? (x.blob ? x.blob.slice(a, b + 1).stream() : memStream(x.m, a, b)) : null;
  const rd = rest ? rest.getReader() : null;
  let first = start < H ? x.head.slice(start, Math.min(end + 1, H)) : null;
  return new ReadableStream({
    async pull(ctl){
      if (first){ ctl.enqueue(first); first = null; if (!rd) ctl.close(); return; }
      if (!rd){ ctl.close(); return; }
      try { const { done, value } = await rd.read(); if (done) ctl.close(); else ctl.enqueue(value); } catch (e){ ctl.error(e); }
    },
    cancel(){ if (rd) rd.cancel().catch(() => {}); }
  });
}
// ===== FLAC2CAF START (same code in index.html and sw.js) =====
const cafChunk = (type, len) => { const h = new Uint8Array(12), v = new DataView(h.buffer); for (let k = 0; k < 4; k++) h[k] = type.charCodeAt(k); v.setUint32(4, Math.floor(len / 4294967296)); v.setUint32(8, len >>> 0); return h; }; // a CAF chunk's header
/* #74 Apple's player (Safari, iPhone, the Mac app) seeks a FLAC file by guessing from its size: it lands seconds off
   (5 s at the 18 s mark in tests) while the time shows where it was asked to go, so lyrics run off, and the song
   "ends early" by its own clock. Its SEEKTABLE does not help (tested). The same FLAC sound in Apple's CAF box, with a table
   of where each frame starts, seeks exactly (tested, like a WAV). This finds every frame (each one says which sample it
   starts at, so a stray 0xFFF8 inside the music never counts) and writes that box's header; the music bytes stay as they are.
   b: the whole file. Returns { head, audio, end }: play head + b[audio..end), or null (left as FLAC). */
const FLAC_CRC8 = (() => { const t = new Uint8Array(256); for (let i = 0; i < 256; i++){ let c = i; for (let k = 0; k < 8; k++) c = c & 0x80 ? ((c << 1) ^ 7) & 255 : (c << 1) & 255; t[i] = c; } return t; })();
function flacToCaf(b){
  if (!b || b.length < 64 || b[0] !== 0x66 || b[1] !== 0x4C || b[2] !== 0x61 || b[3] !== 0x43) return null; // "fLaC"
  let p = 4, si = null;
  for (let g = 0; g < 1024 && p + 4 <= b.length; g++){
    const type = b[p] & 0x7f, last = b[p] & 0x80, len = (b[p + 1] << 16) | (b[p + 2] << 8) | b[p + 3];
    if (type === 0 && len === 34) si = b.subarray(p + 4, p + 4 + 34);
    p += 4 + len;
    if (last) break;
  }
  if (!si || p >= b.length) return null;
  const audio = p;
  let end = b.length; // without an ID3v1 or APE tag at the very end
  if (end - 128 > audio && b[end - 128] === 0x54 && b[end - 127] === 0x41 && b[end - 126] === 0x47) end -= 128;
  if (end - 32 > audio && String.fromCharCode(...b.subarray(end - 32, end - 24)) === "APETAGEX"){
    const n = b[end - 20] | (b[end - 19] << 8) | (b[end - 18] << 16) | (b[end - 17] << 24), hdr = b[end - 9] & 0x80;
    if (n > 0 && end - n - (hdr ? 32 : 0) > audio) end -= n + (hdr ? 32 : 0);
  }
  const minBs = (si[0] << 8) | si[1], maxBs = (si[2] << 8) | si[3], minFr = (si[4] << 16) | (si[5] << 8) | si[6];
  const rate = (si[10] << 12) | (si[11] << 4) | (si[12] >> 4), ch = ((si[12] >> 1) & 7) + 1, bits = (((si[12] & 1) << 4) | (si[13] >> 4)) + 1;
  const total = (si[13] & 15) * 4294967296 + ((si[14] << 24) >>> 0) + (si[15] << 16) + (si[16] << 8) + si[17];
  const flag = { 16: 1, 20: 2, 24: 3, 32: 4 }[bits];
  if (!rate || !total || !flag || ch > 2) return null;
  const RATES = [0, 88200, 176400, 192000, 8000, 16000, 22050, 24000, 32000, 44100, 48000, 96000], BITS = [0, 8, 12, 0, 16, 20, 24, 32];
  function frame(i){ // a frame header at i: { s: its first sample, bs: samples in it } or null
    if (b[i] !== 0xFF || i + 6 > end || (b[i + 1] & 0xFE) !== 0xF8) return null;
    const vary = b[i + 1] & 1, bc = b[i + 2] >> 4, rc = b[i + 2] & 15, ca = b[i + 3] >> 4, sc = (b[i + 3] >> 1) & 7;
    if (!bc || rc === 15 || ca > 10 || b[i + 3] & 1 || sc === 3 || (ca < 8 ? ca + 1 : 2) !== ch) return null;
    if ((rc && rc < 12 && RATES[rc] !== rate) || (sc && BITS[sc] !== bits)) return null;
    let q = i + 4, c = b[q++], num, more;
    if (c < 0x80){ num = c; more = 0; } else if (c >= 0xC0 && c < 0xE0){ num = c & 0x1F; more = 1; }
    else if (c >= 0xE0 && c < 0xF0){ num = c & 0x0F; more = 2; } else if (c >= 0xF0 && c < 0xF8){ num = c & 0x07; more = 3; }
    else if (c >= 0xF8 && c < 0xFC){ num = c & 0x03; more = 4; } else if (c >= 0xFC && c < 0xFE){ num = c & 0x01; more = 5; }
    else if (c === 0xFE && vary){ num = 0; more = 6; } else return null;
    for (let k = 0; k < more; k++){ const x = b[q++]; if ((x & 0xC0) !== 0x80) return null; num = num * 64 + (x & 0x3F); }
    let bs;
    if (bc === 1) bs = 192; else if (bc <= 5) bs = 576 << (bc - 2); else if (bc === 6) bs = b[q++] + 1;
    else if (bc === 7){ bs = ((b[q] << 8) | b[q + 1]) + 1; q += 2; } else bs = 256 << (bc - 8);
    if (rc === 12) q++; else if (rc === 13 || rc === 14) q += 2;
    if (q >= end) return null;
    let crc = 0; for (let k = i; k < q; k++) crc = FLAC_CRC8[crc ^ b[k]];
    return crc === b[q] ? { s: vary ? num : num * (minBs === maxBs ? maxBs : (minBs || bs)), bs } : null;
  }
  // every frame, one after the other
  const offs = [], fr = [];
  let f = frame(audio), at = audio;
  if (!f || f.s !== 0) return null;
  const skip = Math.max(8, minFr || 0);
  for (;;){
    offs.push(at); fr.push(f.bs);
    const s = f.s + f.bs;
    if (s >= total) break;
    let i = at + skip, g = null;
    for (; i + 6 <= end; i++){ if (b[i] === 0xFF && (g = frame(i)) && g.s === s) break; g = null; }
    if (!g) return null; // something odd in the file: it plays as FLAC, as before
    at = i; f = g;
  }
  const n = offs.length, sum = fr.reduce((x, y) => x + y, 0);
  if (sum < total || sum - fr[n - 1] >= total) return null;
  // the CAF header, as Apple's own converter writes it for FLAC (desc, chan, kuki = dfLa box, pakt, data)
  const same = fr.every((x, k) => x === fr[0] || (k === n - 1 && x <= fr[0])), fpp = same ? fr[0] : 0;
  const table = [];
  for (let k = 0; k < n; k++){ vlq((k + 1 < n ? offs[k + 1] : end) - offs[k], table); if (!same) vlq(fr[k], table); }
  const desc = new Uint8Array(32), dv = new DataView(desc.buffer);
  dv.setFloat64(0, rate); dv.setUint32(8, 0x666C6163); dv.setUint32(12, flag); dv.setUint32(16, 0); dv.setUint32(20, fpp); dv.setUint32(24, ch); dv.setUint32(28, 0);
  const chan = new Uint8Array(12); new DataView(chan.buffer).setUint32(0, ch === 2 ? (101 << 16) | 2 : (100 << 16) | 1);
  const kuki = new Uint8Array(50); new DataView(kuki.buffer).setUint32(0, 50); kuki.set([0x64, 0x66, 0x4C, 0x61], 4); kuki.set([0x80, 0, 0, 34], 12); kuki.set(si, 16);
  const pakt = new Uint8Array(24 + table.length), pv = new DataView(pakt.buffer);
  pv.setUint32(0, Math.floor(n / 4294967296)); pv.setUint32(4, n >>> 0);
  pv.setUint32(8, Math.floor(total / 4294967296)); pv.setUint32(12, total >>> 0);
  pv.setInt32(16, 0); pv.setInt32(20, same ? n * fpp - total : 0);
  pakt.set(table, 24);
  const parts = [Uint8Array.from([0x63, 0x61, 0x66, 0x66, 0, 1, 0, 0]), cafChunk("desc", 32), desc, cafChunk("chan", 12), chan, cafChunk("kuki", 50), kuki,
    cafChunk("pakt", pakt.length), pakt, cafChunk("data", 4 + end - audio), new Uint8Array(4)];
  const head = new Uint8Array(parts.reduce((x, y) => x + y.length, 0));
  let k = 0; for (const x of parts){ head.set(x, k); k += x.length; }
  return { head, audio, end, len: total / rate };
}
// ===== FLAC2CAF END =====
// ===== OGG2WEBM START =====
/* Ogg Opus -> WebM, same sound (the Opus packets are copied as they are, only the box around them changes).
   iPhone guesses the length of an Ogg Opus song from its size, so the time shown is wrong and seeking lands
   in the wrong place (past the end it jumps to the next song). In WebM the length and the times are written down. */
function opusFrames(b){ // how many samples an Opus packet holds
  if (!b.length) return 0;
  const c = b[0] >> 3, k = b[0] & 3, n = k === 0 ? 1 : k === 3 ? (b.length > 1 ? b[1] & 63 : 0) : 2;
  return n * (c < 12 ? [480, 960, 1920, 2880][c & 3] : c < 16 ? [480, 960][c & 1] : [120, 240, 480, 960][c & 3]);
}
function readOgg(d){
  const pk = [];
  let p = 0, part = [], partLen = 0, serial = null, lastGp = -1;
  const join = (a, n) => { if (a.length === 1) return a[0]; const o = new Uint8Array(n); let k = 0; for (const x of a){ o.set(x, k); k += x.length; } return o; };
  while (p + 27 <= d.length){
    if (d[p] !== 0x4F || d[p + 1] !== 0x67 || d[p + 2] !== 0x67 || d[p + 3] !== 0x53) throw new Error("not ogg");
    const ns = d[p + 26], segAt = p + 27;
    let q = segAt + ns, body = 0;
    for (let s = 0; s < ns; s++) body += d[segAt + s];
    if (q + body > d.length) break; // file cut short: keep what is whole
    const ser = (d[p + 14] | d[p + 15] << 8 | d[p + 16] << 16 | d[p + 17] << 24) >>> 0;
    if (serial === null) serial = ser; else if (ser !== serial) throw new Error("chained ogg");
    const lo = (d[p + 6] | d[p + 7] << 8 | d[p + 8] << 16 | d[p + 9] << 24) >>> 0, hi = d[p + 10] | d[p + 11] << 8 | d[p + 12] << 16 | d[p + 13] << 24;
    if (!(lo === 0xFFFFFFFF && hi === -1)) lastGp = hi * 4294967296 + lo;
    for (let s = 0; s < ns; s++){
      const L = d[segAt + s];
      if (L){ part.push(d.subarray(q, q + L)); partLen += L; }
      q += L;
      if (L < 255){ pk.push(join(part, partLen)); part = []; partLen = 0; }
    }
    p = q;
  }
  const head = pk[0];
  const tag = (b, s) => b && b.length >= s.length && Array.from(s).every((c, i) => b[i] === c.charCodeAt(0));
  if (!tag(head, "OpusHead") || head.length < 19 || !tag(pk[1], "OpusTags")) throw new Error("not opus");
  const ch = head[9], pre = head[10] | head[11] << 8;
  return { head, ch, pre, pk, lastGp };
}
function oggToWebm(d){
  const { head, ch, pre, pk, lastGp } = readOgg(d);
  // EBML pieces
  const idB = n => n > 0xFFFFFF ? [n >>> 24, n >> 16 & 255, n >> 8 & 255, n & 255] : n > 0xFFFF ? [n >> 16, n >> 8 & 255, n & 255] : n > 0xFF ? [n >> 8, n & 255] : [n];
  const sizeB = (n, w) => {
    w = w || (n < 127 ? 1 : n < 16383 ? 2 : n < 2097151 ? 3 : n < 268435455 ? 4 : 8);
    const o = new Array(w); let v = n;
    for (let i = w - 1; i >= 0; i--){ o[i] = v % 256; v = Math.floor(v / 256); }
    o[0] |= 0x80 >> (w - 1);
    return o;
  };
  const uintB = (v, w) => { const o = []; do { o.unshift(v % 256); v = Math.floor(v / 256); } while (v > 0); while (w && o.length < w) o.unshift(0); return o; };
  const cat = list => { let n = 0; for (const x of list) n += x.length; const o = new Uint8Array(n); let k = 0; for (const x of list){ o.set(x, k); k += x.length; } return o; };
  const E = (id, body) => cat([Uint8Array.from(idB(id)), Uint8Array.from(sizeB(body.length)), body]);
  const U = (id, v, w) => E(id, Uint8Array.from(uintB(v, w)));
  const S = (id, s) => E(id, Uint8Array.from(Array.from(s, c => c.charCodeAt(0))));
  const F = (id, v) => { const b = new Uint8Array(8); new DataView(b.buffer).setFloat64(0, v); return E(id, b); };

  // the music in clusters of about a second
  const clusters = [];
  let at = 0, cl = null;
  for (let i = 2; i < pk.length; i++){
    const b = pk[i], n = opusFrames(b);
    if (!b.length){ at += n; continue; }
    const ms = Math.round(at / 48);
    if (!cl || ms - cl.tc >= 1000){ cl = { tc: ms, parts: [], len: 0 }; clusters.push(cl); }
    const rel = ms - cl.tc;
    const hd = Uint8Array.from([0xA3].concat(sizeB(b.length + 4), [0x81, rel >> 8 & 255, rel & 255, 0x80]));
    cl.parts.push(hd, b); cl.len += hd.length + b.length;
    at += n;
  }
  if (!clusters.length) throw new Error("no audio");
  const dur = (lastGp > pre ? (lastGp - pre) : Math.max(0, at - pre)) / 48;

  const ebml = E(0x1A45DFA3, cat([U(0x4286, 1), U(0x42F7, 1), U(0x42F2, 4), U(0x42F3, 8), S(0x4282, "webm"), U(0x4287, 4), U(0x4285, 2)]));
  const info = E(0x1549A966, cat([U(0x2AD7B1, 1000000), S(0x4D80, "MayHatDrive"), S(0x5741, "MayHatDrive"), F(0x4489, dur)]));
  const tracks = E(0x1654AE6B, E(0xAE, cat([
    U(0xD7, 1), U(0x73C5, 1), U(0x83, 2), S(0x86, "A_OPUS"), E(0x63A2, head),
    U(0x56AA, Math.round(pre * 1e9 / 48000)), U(0x56BB, 80000000),
    E(0xE1, cat([F(0xB5, 48000), U(0x9F, ch)]))
  ])));
  const clHead = clusters.map(c => { const tc = U(0xE7, c.tc); return cat([Uint8Array.from(idB(0x1F43B675)), Uint8Array.from(sizeB(tc.length + c.len)), tc]); });
  const cues = pos => E(0x1C53BB6B, cat(clusters.map((c, i) => E(0xBB, cat([U(0xB3, c.tc), E(0xB7, cat([U(0xF7, 1), U(0xF1, pos[i], 8)]))])))));
  const seekHead = (a, b, c) => E(0x114D9B74, cat([[0x1549A966, a], [0x1654AE6B, b], [0x1C53BB6B, c]].map(([id, v]) => E(0x4DBB, cat([E(0x53AB, Uint8Array.from(idB(id))), U(0x53AC, v, 8)])))));
  // sizes first (fixed-width numbers, so the sizes do not change once the real positions go in)
  const shLen = seekHead(0, 0, 0).length, cuesLen = cues(clusters.map(() => 0)).length;
  const infoAt = shLen, tracksAt = infoAt + info.length, cuesAt = tracksAt + tracks.length;
  const pos = []; let x = cuesAt + cuesLen;
  clusters.forEach((c, i) => { pos.push(x); x += clHead[i].length + c.len; });
  const segBody = x;
  const out = [ebml, Uint8Array.from(idB(0x18538067).concat(sizeB(segBody, 8))), seekHead(infoAt, tracksAt, cuesAt), info, tracks, cues(pos)];
  clusters.forEach((c, i) => { out.push(clHead[i]); for (const y of c.parts) out.push(y); });
  return cat(out);
}
/* Ogg Opus -> CAF (Apple's own box). iPhone plays CAF with its main player, the one the EQ can listen to;
   WebM and Ogg go through another player that the EQ cannot reach. The packet table gives the exact length and seeking. */
const vlq = (v, o) => { const t = [v & 127]; v = Math.floor(v / 128); while (v > 0){ t.unshift((v & 127) | 128); v = Math.floor(v / 128); } for (const x of t) o.push(x); };
// everything of the CAF before the packets. n packets, total samples in them, spp: samples per packet when all the same
// (else 0), table: the size of each packet, bytes: all of them together
function opusCafHead(ch, pre, lastGp, n, total, spp, table, bytes){
  const valid = lastGp > pre ? Math.min(lastGp - pre, total - pre) : total - pre, remainder = total - pre - valid;
  const desc = new Uint8Array(32), dv = new DataView(desc.buffer);
  dv.setFloat64(0, 48000); dv.setUint32(8, 0x6F707573); dv.setUint32(12, 0); dv.setUint32(16, 0); dv.setUint32(20, spp); dv.setUint32(24, ch); dv.setUint32(28, 0);
  const chan = new Uint8Array(12); new DataView(chan.buffer).setUint32(0, ch === 2 ? (101 << 16) | 2 : (100 << 16) | 1);
  const pakt = new Uint8Array(24 + table.length), pv = new DataView(pakt.buffer);
  pv.setUint32(0, Math.floor(n / 4294967296)); pv.setUint32(4, n >>> 0);
  pv.setUint32(8, Math.floor(valid / 4294967296)); pv.setUint32(12, valid >>> 0);
  pv.setInt32(16, pre); pv.setInt32(20, remainder);
  pakt.set(table, 24);
  const parts = [Uint8Array.from([0x63, 0x61, 0x66, 0x66, 0, 1, 0, 0]), cafChunk("desc", 32), desc, cafChunk("chan", 12), chan, // "caff", version 1
    cafChunk("pakt", pakt.length), pakt, cafChunk("data", 4 + bytes), new Uint8Array(4)]; // edit count 0
  const out = new Uint8Array(parts.reduce((x, y) => x + y.length, 0));
  let k = 0; for (const x of parts){ out.set(x, k); k += x.length; }
  return out;
}
function oggToCaf(d){
  const { head, ch, pre, pk, lastGp } = readOgg(d);
  if (ch < 1 || ch > 2 || head[18] !== 0) throw new Error("channels");
  const list = [], fr = [];
  let total = 0, bytes = 0, same = true;
  for (let i = 2; i < pk.length; i++){ const b = pk[i], n = opusFrames(b); if (!n) continue; list.push(b); fr.push(n); total += n; bytes += b.length; if (n !== fr[0]) same = false; }
  if (!list.length || total <= pre) throw new Error("no audio");
  const table = [];
  for (let i = 0; i < list.length; i++){ vlq(list[i].length, table); if (!same) vlq(fr[i], table); }
  const caf = opusCafHead(ch, pre, lastGp, list.length, total, same ? fr[0] : 0, table, bytes);
  const out = new Uint8Array(caf.length + bytes);
  out.set(caf);
  let k = caf.length; for (const b of list){ out.set(b, k); k += b.length; }
  return out;
}
// ===== OGG2WEBM END =====

const isFlac = d => d.length >= 4 && d[0] === 0x66 && d[1] === 0x4C && d[2] === 0x61 && d[3] === 0x43;

// The stream starts at byte 0: follow the FLAC block headers as they pass by.
function liveFlac(id){
  let pos = 0, next = 4, hb = [], done = false, checked = false;
  const pics = [];
  return new TransformStream({
    transform(chunk, ctl){
      const from = pos; pos += chunk.length;
      let out = chunk;
      if (!checked && pos >= 4){ checked = true; if (from !== 0 || !isFlac(chunk)) done = true; }
      while (!done){
        if (!hb.length){
          if (next >= pos) break;
          const i = next - from, b0 = out[i];
          if ((b0 & 0x7f) === 6){ if (out === chunk) out = chunk.slice(); out[i] = (b0 & 0x80) | 1; pics.push(next); }
          hb.push(b0);
        }
        while (hb.length < 4 && next + hb.length < pos) hb.push(out[next + hb.length - from]);
        if (hb.length < 4) break;
        const last = hb[0] & 0x80, len = (hb[1] << 16) | (hb[2] << 8) | hb[3];
        next += 4 + len; hb = [];
        if (last){ done = true; maps.set(id, { pics, end: next }); }
      }
      ctl.enqueue(out);
    }
  });
}
// The stream starts later in the file: patch the picture headers we already know about.
function knownFlac(pics, start){
  let pos = start;
  return new TransformStream({
    transform(chunk, ctl){
      const from = pos; pos += chunk.length;
      let out = chunk;
      for (const h of pics) if (h >= from && h < pos){ if (out === chunk) out = chunk.slice(); out[h - from] = (out[h - from] & 0x80) | 1; }
      ctl.enqueue(out);
    }
  });
}
const walkFlac = (id, key, rk, tk) => walk(id, async (a, b) => {
  const r = await drive(id, key, { Range: "bytes=" + a + "-" + b, ...rkHead(rk) }, tk);
  return new Uint8Array(await r.arrayBuffer());
});
// where the picture blocks of a FLAC file are and where its music starts; get(a, b) reads bytes a..b
async function walk(id, get){
  const head = await get(0, 65535);
  const map = { pics: [], end: 0 };
  if (isFlac(head)){
    let p = 4;
    for (let g = 0; g < 64; g++){
      const hd = p + 4 <= head.length ? head.subarray(p, p + 4) : await get(p, p + 3);
      if (hd.length < 4) break;
      if ((hd[0] & 0x7f) === 6) map.pics.push(p);
      p += 4 + ((hd[1] << 16) | (hd[2] << 8) | hd[3]);
      if (hd[0] & 0x80) break;
    }
    map.end = p;
  }
  maps.set(id, map);
  return map;
}

function slice(body, skip, take){
  const reader = body.getReader();
  let seen = 0, sent = 0;
  return new ReadableStream({
    async pull(ctl){
      for (;;){
        const { done, value } = await reader.read();
        if (done){ ctl.close(); return; }
        let chunk = value;
        if (seen < skip){ const cut = Math.min(skip - seen, chunk.length); seen += cut; chunk = chunk.subarray(cut); if (!chunk.length) continue; }
        if (sent + chunk.length > take) chunk = chunk.subarray(0, take - sent);
        sent += chunk.length;
        ctl.enqueue(chunk);
        if (sent >= take){ ctl.close(); reader.cancel().catch(() => {}); }
        return;
      }
    },
    cancel(){ reader.cancel().catch(() => {}); }
  });
}
