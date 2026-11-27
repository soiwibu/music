/* Máy Hát Drive: service worker.
   Google Drive labels FLAC files "application/x-flac" and tells the browser not to guess,
   so Safari and iPhone refuse to play them. The app asks for songs at ./stream/<file id>;
   this worker fetches the same bytes from Drive (still streaming, nothing is stored)
   and hands them to the player with the right type, e.g. audio/flac.
   For FLAC it also turns embedded picture blocks into empty padding (same size, music untouched):
   some files carry a broken picture that makes Chrome refuse the whole song.
   When the app asks people to sign in with Google, songs are downloaded with that sign-in (the page hands over the pass;
   after the worker restarts it asks the page again). Without a pass it uses the API key, as before. */
const API = "https://www.googleapis.com/drive/v3/files/";
const maps = new Map(); // FLAC file id -> { pics: offsets of picture block headers, end: where the music starts }
const PIECE = 16 * 1024 * 1024;

// The Google sign-in pass, from the page
let tok = "", tokExp = 0, askedAt = 0;
self.addEventListener("message", e => {
  const d = e.data || {};
  if (d.type === "token"){ tok = d.tok || ""; tokExp = Number(d.exp) || 0; }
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
// Download from Drive: as the signed-in person when there is a pass, else with the API key
async function drive(id, key, headers, tk){
  const url = API + id + "?alt=media&supportsAllDrives=true";
  if (tk){
    const r = await fetch(url, { headers: Object.assign({ Authorization: "Bearer " + tk }, headers), cache: "no-store" });
    if (r.status !== 401 && r.status !== 404) return r;
    if (r.status === 401 && tok === tk){ tok = ""; tokExp = 0; }
  }
  return fetch(url + "&key=" + encodeURIComponent(key), { headers, cache: "no-store" });
}

self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));

self.addEventListener("fetch", e => {
  const u = new URL(e.request.url);
  if (u.origin !== self.location.origin || e.request.method !== "GET") return;
  // Opening the app always checks GitHub for the newest version
  // (otherwise the phone keeps showing an old copy for up to 10 minutes after an update).
  if (e.request.mode === "navigate"){
    e.respondWith(fetch(e.request.url, { cache: "no-cache", credentials: "same-origin" })
      .then(r => (r.ok && !r.redirected) ? r : fetch(e.request))
      .catch(() => fetch(e.request)));
    return;
  }
  const m = u.pathname.match(/\/stream\/([A-Za-z0-9_-]{10,})$/);
  if (!m) return;
  e.respondWith(stream(m[1], u.searchParams, e.request));
});

async function stream(id, p, req){
  const key = p.get("k") || "", size = Number(p.get("n")) || 0, type = p.get("t") || "audio/mpeg", rk = p.get("rk") || "";
  const tk = p.get("au") === "1" ? await bearer() : "";
  const range = req.headers.get("range");
  const m = range && /^bytes=(\d*)-(\d*)$/.exec(range.trim());
  let start = 0, end = size - 1, partial = false;
  if (m && size){
    partial = true;
    if (m[1] === "" && m[2] !== ""){ start = Math.max(0, size - Number(m[2])); }
    else { start = Number(m[1] || 0); if (m[2] !== "") end = Math.min(Number(m[2]), size - 1); }
    if (start >= size || start > end) return new Response(null, { status: 416, headers: { "Content-Range": "bytes */" + size } });
    // Answer at most 16 MB at a time; the player asks again for the rest when it needs it.
    // Short answers keep the phone light and let a stuck download recover.
    if (end - start + 1 > PIECE) end = start + PIECE - 1;
  }
  const headers = {};
  if (partial) headers.Range = "bytes=" + start + "-" + end;
  else if (range) headers.Range = range;
  if (rk) headers["X-Goog-Drive-Resource-Keys"] = rk;
  let up;
  try {
    up = await drive(id, key, headers, tk);
  } catch (e){
    return new Response("network", { status: 503, headers: { "Content-Type": "text/plain" } });
  }
  if (!up.ok){
    return new Response(await up.text(), { status: up.status, headers: { "Content-Type": "application/json" } });
  }
  const h = new Headers({ "Content-Type": type, "Accept-Ranges": "bytes", "Cache-Control": "no-store" });
  let body = up.body;
  // Drive answers ranges with 206; if it ever sends the whole file, cut out the part that was asked for
  if (partial && up.status !== 206) body = slice(body, start, end - start + 1);
  if (p.get("f") === "1" && body){
    const audioAt = Number(p.get("a")) || 0;
    try {
      if (start === 0) body = body.pipeThrough(liveFlac(id));
      else if (!(audioAt && start >= audioAt)){
        const map = maps.get(id) || await walkFlac(id, key, rk, tk).catch(() => null);
        if (map && map.pics.length && start < map.end) body = body.pipeThrough(knownFlac(map.pics, start));
      }
    } catch (e){}
  }
  if (partial){
    h.set("Content-Range", "bytes " + start + "-" + end + "/" + size);
    h.set("Content-Length", String(end - start + 1));
    return new Response(body, { status: 206, headers: h });
  }
  const len = up.headers.get("content-length");
  if (len) h.set("Content-Length", len);
  return new Response(body, { status: up.status, headers: h });
}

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
async function walkFlac(id, key, rk, tk){
  const get = async (a, b) => {
    const r = await drive(id, key, Object.assign({ Range: "bytes=" + a + "-" + b }, rk ? { "X-Goog-Drive-Resource-Keys": rk } : {}), tk);
    return new Uint8Array(await r.arrayBuffer());
  };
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
