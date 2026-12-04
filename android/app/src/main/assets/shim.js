/* MyFLAC Android: runs before the web app on every page load inside the Android app.
   The web app keeps doing everything itself; this only passes what it tells the phone (navigator.mediaSession) to the
   Android player notification, and the notification's buttons back to the web app's own handlers. */
(function(){
  "use strict";
  var N = window.MHDNative;
  if (!N || window.__mhd || window.top !== window) return;
  var handlers = {}, meta = null, state = "none", artKey = "", artJob = 0;
  function MediaMetadataShim(o){
    o = o || {};
    this.title = String(o.title || ""); this.artist = String(o.artist || ""); this.album = String(o.album || "");
    this.artwork = Array.isArray(o.artwork) ? o.artwork.slice() : [];
  }
  function bestArt(list){
    var best = null, bp = -1;
    for (var i = 0; i < list.length; i++){
      var a = list[i]; if (!a || !a.src) continue;
      var px = parseInt(String(a.sizes || "0").split("x")[0], 10) || 0;
      if (px > bp){ bp = px; best = a.src; }
    }
    return best;
  }
  // The picture goes over as a small JPEG: a link the phone could not open itself (blob:, the app's own ./cover/ pages)
  // still works because the page draws it.
  function sendArt(src){
    if (!src){ artKey = ""; N.art(""); return; }
    var abs; try { abs = new URL(src, location.href).href; } catch(e){ return; }
    if (abs === artKey) return;
    artKey = abs; var job = ++artJob;
    fetch(abs).then(function(r){ if (!r.ok) throw 0; return r.blob(); })
      .then(function(b){ return createImageBitmap(b); })
      .then(function(bm){
        if (job !== artJob){ bm.close && bm.close(); return; }
        var s = Math.min(512, Math.max(bm.width, bm.height)), sc = s / Math.max(bm.width, bm.height);
        var w = Math.max(1, Math.round(bm.width * sc)), h = Math.max(1, Math.round(bm.height * sc));
        var c = document.createElement("canvas"); c.width = w; c.height = h;
        c.getContext("2d").drawImage(bm, 0, 0, w, h); bm.close && bm.close();
        var d = c.toDataURL("image/jpeg", 0.86);
        if (job === artJob) N.art(d.slice(d.indexOf(",") + 1));
      })
      .catch(function(){ if (job === artJob) N.art(""); });
  }
  var ms = {
    get metadata(){ return meta; },
    set metadata(m){
      meta = m || null;
      if (!meta){ N.meta("", "", ""); sendArt(""); return; }
      N.meta(String(meta.title || ""), String(meta.artist || ""), String(meta.album || ""));
      sendArt(bestArt(meta.artwork || []));
    },
    get playbackState(){ return state; },
    set playbackState(s){ s = String(s); if (s !== "none" && s !== "paused" && s !== "playing") return; state = s; N.state(s); },
    setActionHandler: function(a, f){
      a = String(a);
      if (typeof f === "function") handlers[a] = f; else delete handlers[a];
      N.handlers(Object.keys(handlers).join(","));
    },
    setPositionState: function(p){
      if (!p){ N.pos(-1, 0, 1); return; }
      var d = Number(p.duration), x = Number(p.position || 0), r = p.playbackRate == null ? 1 : Number(p.playbackRate);
      if (!(d >= 0) || !isFinite(x) || x < 0 || x > d) throw new TypeError("bad position state");
      N.pos(d, x, r);
    },
    setMicrophoneActive: function(){}, setCameraActive: function(){}
  };
  try { window.MediaMetadata = MediaMetadataShim; } catch(e){}
  try { Object.defineProperty(Navigator.prototype, "mediaSession", { configurable: true, enumerable: true, get: function(){ return ms; } }); }
  catch(e){ try { Object.defineProperty(navigator, "mediaSession", { configurable: true, get: function(){ return ms; } }); } catch(e2){} }

  // Is sound really coming out? (any <audio>/<video> on the page playing). The phone stays awake for it, and the app
  // only lets go of its screen part when nothing plays.
  var playing = new Set();
  function media(){ N.media(playing.size > 0); }
  ["playing", "play"].forEach(function(ev){ document.addEventListener(ev, function(e){ var t = e.target; if (t && t.tagName && /^(AUDIO|VIDEO)$/.test(t.tagName) && !t.paused){ playing.add(t); media(); } }, true); });
  ["pause", "ended", "emptied", "error", "abort"].forEach(function(ev){ document.addEventListener(ev, function(e){ var t = e.target; if (t && playing.has(t) && (t.paused || t.ended || ev === "emptied" || ev === "error" || ev === "abort")){ playing.delete(t); media(); } }, true); });

  // Songs being saved for offline (or song info being read): the app keeps its screen part a while after each download
  // starts, so a download in the background is not cut. Nothing is read twice: only the time is noted.
  var of = window.fetch;
  if (of){
    window.fetch = function(input, init){
      try {
        var u = typeof input === "string" ? input : (input && input.url) || "";
        if (/[?&]alt=media/.test(u)){
          // whole songs only (offline saving); reading song info asks for a small closed range ("bytes=0-262143")
          var rg = "";
          try { rg = (init && init.headers ? new Headers(init.headers) : (input && input.headers) || new Headers()).get("Range") || ""; } catch(e){}
          if (!/^bytes=\d+-\d+/.test(rg)) N.net();
        }
      } catch(e){}
      return of.apply(this, arguments);
    };
  }

  // Full screen: the page's full screen button hides Android's own status and navigation bars (the phone's immersive
  // mode) instead of the browser's full screen, so there is no "drag from top to exit" message and nothing moves.
  // The page sees the usual full screen API: fullscreenElement, the fullscreenchange event, exitFullscreen.
  var fsNow = null;
  function fsFire(el){
    setTimeout(function(){
      var t = el && el.isConnected ? el : document;
      try { t.dispatchEvent(new Event("fullscreenchange", { bubbles: true })); } catch(e){}
    }, 0);
  }
  function fsReq(){
    var el = this;
    if (!(el instanceof Element)) return Promise.reject(new TypeError("not an element"));
    if (fsNow !== el){ var was = fsNow; fsNow = el; N.full(true); if (was !== el) fsFire(el); }
    return Promise.resolve();
  }
  function fsExit(){
    if (!fsNow) return Promise.resolve();
    var was = fsNow; fsNow = null; N.full(false); fsFire(was);
    return Promise.resolve();
  }
  if (typeof N.full === "function"){
    try {
      var EP = Element.prototype, DP = Document.prototype;
      EP.requestFullscreen = fsReq; EP.webkitRequestFullscreen = fsReq; EP.webkitRequestFullScreen = fsReq;
      DP.exitFullscreen = fsExit; DP.webkitExitFullscreen = fsExit; DP.webkitCancelFullScreen = fsExit;
      ["fullscreenEnabled", "webkitFullscreenEnabled"].forEach(function(k){ Object.defineProperty(DP, k, { configurable: true, get: function(){ return true; } }); });
      ["fullscreenElement", "webkitFullscreenElement", "webkitCurrentFullScreenElement"].forEach(function(k){ Object.defineProperty(DP, k, { configurable: true, get: function(){ return fsNow && fsNow.isConnected ? fsNow : null; } }); });
      Object.defineProperty(DP, "webkitIsFullScreen", { configurable: true, get: function(){ return !!fsNow; } });
    } catch(e){}
  }

  // Inside the app: no "add to home screen" tip (it is already an app)
  try {
    document.documentElement.classList.add("android-app");
    var st = document.createElement("style"); st.textContent = ".android-app p.tip{display:none!important}";
    (document.head || document.documentElement).appendChild(st);
  } catch(e){}

  window.__mhd = {
    has: function(a){ return typeof handlers[a] === "function"; },
    ready: function(){ return !!meta && typeof handlers.play === "function"; },
    act: function(a, arg){
      var btn = document.querySelector(".js-play");
      // a press of Play from outside the page (notification, lock screen, headset): the page's "only when the user
      // presses Play" guard counts it as the user's own
      if (a === "play") try { window.__mhdUserPlay = Date.now(); } catch(e){}
      if (a === "play" || a === "pause"){
        // The web app may use two players (the next song waits in the second one). "Loaded" = any has a real song.
        var els = Array.prototype.slice.call(document.querySelectorAll("audio"));
        var loaded = els.some(function(m){ var s = m.getAttribute("src") || ""; return s && !/^data:/.test(s); });
        if (a === "pause"){ if (handlers.pause && loaded) handlers.pause({ action: "pause" }); else els.forEach(function(m){ try { m.pause(); } catch(e){} }); return true; }
        // no song loaded yet (just opened, back on the last song): the app's own Play button starts it at the saved spot
        if (!loaded){ if (btn){ btn.click(); return true; } return false; }
        if (handlers.play){ try { handlers.play({ action: "play" }); } catch(e){} return true; }
        return false;
      }
      var f = handlers[a];
      if (typeof f !== "function") return false;
      var d = { action: a }; if (a === "seekto"){ d.seekTime = Number(arg) || 0; d.fastSeek = false; }
      try { f(d); } catch(e){}
      return true;
    },
    // the phone's Back button (or the screen part coming back) while the player is full screen
    exitFull: function(){ if (!fsNow) return false; fsExit(); return true; },
    back: function(){
      try { if (history.state && (history.state.artist || history.state.album)){ history.back(); return true; } } catch(e){}
      return false;
    }
  };
})();
