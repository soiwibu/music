// drives the real app: tap a song, jump near its end, let the next one follow, then tap another one far down the list
(async () => {
  const S = ms => new Promise(r => setTimeout(r, ms)), NEW = location.port === "8080", $ = id => document.getElementById(id);
  const say = (n, v) => fetch("/report?" + n, { method: "POST", body: JSON.stringify(v) });
  if (!sessionStorage.lab){ sessionStorage.lab = 1; await S(6000); location.reload(); return; } // (the service worker takes over)
  const row = n => [...document.querySelectorAll(".row")].find(x => new RegExp(n).test(x.textContent));
  for (let i = 0; i < 200 && !row("short"); i++) await S(100);
  await S(5000);
  for (const n of ["onexx", "twoxx", "picxx", "short", "bigxx", "thinx"]) navigator.serviceWorker.controller.postMessage({ type: "forget", id: "song" + n + "000000" });
  const R = { trace: [] }, live = () => [...document.querySelectorAll("audio")].find(x => !x.paused && /stream/.test(x.currentSrc));
  const t00 = performance.now(); let last = "";
  setInterval(() => { const a = live(), k = [$("npTitle").textContent, a ? Math.floor(a.currentTime) : -1, $("tCur").textContent, $("tDur").textContent].join("|");
    if (k !== last){ last = k; R.trace.push(Math.round(performance.now() - t00) + " " + k); } }, 50);
  const tap = async n => { const t = performance.now(), was = live(); row(n).click();
    for (let i = 0; i < 1500; i++){ const a = live(); if (a && a !== was && a.currentTime > 0 || a && a.currentSrc.includes("song" + n) && a.currentTime > 0 && a.currentTime < 3) return Math.round(performance.now() - t); await S(20); } return -1; };
  try {
    R.tapOne = await tap("one"); await S(4000);
    R.via = live() && live().currentSrc.split("w=")[1]; R.dur = live() && live().duration;
    const a = live(), t = performance.now(); a.currentTime = a.duration - 33;
    await new Promise(r => { a.addEventListener("seeked", r, { once: true }); setTimeout(r, 15000); }); R.seekMs = Math.round(performance.now() - t);
    await S(41000); // the next song must have followed by itself
    R.after = $("npTitle").textContent + " " + (live() ? live().currentTime : "stopped");
    R.tapPic = await tap("pic"); await S(3000); R.pic = $("npTitle").textContent + " " + (live() ? live().currentTime + "/" + live().duration : "stopped");
    R.tapThin = await tap("thin"); await S(3000); R.tapBig = await tap("big"); await S(3000); R.big = live() ? live().currentTime + "/" + live().duration : "stopped";
  } catch (e){ R.err = String(e); }
  R.log = localStorage.getItem("plog"); R.noCaf = localStorage.getItem("noCaf");
  const el = live(); if (el) el.pause();
  await say("app", R);
  if (NEW) location.href = "http://localhost:8081/?lab";
})();

