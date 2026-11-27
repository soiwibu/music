/* Máy Hát Drive: service worker.
   Google Drive labels FLAC files "application/x-flac" and tells the browser not to guess,
   so Safari and iPhone refuse to play them. The app asks for songs at ./stream/<file id>;
   this worker fetches the same bytes from Drive (still streaming, nothing is stored)
   and hands them to the player with the right type, e.g. audio/flac. */
const API = "https://www.googleapis.com/drive/v3/files/";

self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));

self.addEventListener("fetch", e => {
  const u = new URL(e.request.url);
  if (u.origin !== self.location.origin || e.request.method !== "GET") return;
  const m = u.pathname.match(/\/stream\/([A-Za-z0-9_-]{10,})$/);
  if (!m) return;
  e.respondWith(stream(m[1], u.searchParams, e.request));
});

async function stream(id, p, req){
  const key = p.get("k") || "", size = Number(p.get("n")) || 0, type = p.get("t") || "audio/mpeg", rk = p.get("rk") || "";
  const range = req.headers.get("range");
  const m = range && /^bytes=(\d*)-(\d*)$/.exec(range.trim());
  let start = 0, end = size - 1, partial = false;
  if (m && size){
    partial = true;
    if (m[1] === "" && m[2] !== ""){ start = Math.max(0, size - Number(m[2])); }
    else { start = Number(m[1] || 0); if (m[2] !== "") end = Math.min(Number(m[2]), size - 1); }
    if (start >= size || start > end) return new Response(null, { status: 416, headers: { "Content-Range": "bytes */" + size } });
  }
  const headers = {};
  if (partial) headers.Range = "bytes=" + start + "-" + end;
  else if (range) headers.Range = range;
  if (rk) headers["X-Goog-Drive-Resource-Keys"] = rk;
  let up;
  try {
    up = await fetch(API + id + "?alt=media&supportsAllDrives=true&key=" + encodeURIComponent(key), { headers, cache: "no-store" });
  } catch (e){
    return new Response("network", { status: 503, headers: { "Content-Type": "text/plain" } });
  }
  if (!up.ok){
    return new Response(await up.text(), { status: up.status, headers: { "Content-Type": "application/json" } });
  }
  const h = new Headers({ "Content-Type": type, "Accept-Ranges": "bytes", "Cache-Control": "no-store" });
  if (partial){
    const take = end - start + 1;
    h.set("Content-Range", "bytes " + start + "-" + end + "/" + size);
    h.set("Content-Length", String(take));
    // Drive answers ranges with 206; if it ever sends the whole file, cut out the part that was asked for
    const body = up.status === 206 ? up.body : slice(up.body, start, take);
    return new Response(body, { status: 206, headers: h });
  }
  const len = up.headers.get("content-length");
  if (len) h.set("Content-Length", len);
  return new Response(up.body, { status: up.status, headers: h });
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
