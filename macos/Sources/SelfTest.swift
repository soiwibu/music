import Cocoa
import WebKit

/// CI only (MYFLAC_SELFTEST=<file>): checks the app on a real Mac and writes what it found as JSON, then quits
/// (or lets the updater replace and reopen the app, when MYFLAC_UPDATE_URL is given).
final class SelfTest {
    unowned let app: AppDelegate
    let out: String
    private var r: [String: Any] = [:]
    /// the whole-Mac PEQ check (SysPeqTest.swift)
    var sysTest: AnyObject?

    init(app: AppDelegate, out: String) { self.app = app; self.out = out }
    func note(_ k: String, _ v: Any) { r[k] = v }
    func flush() {
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: URL(fileURLWithPath: out)) }
    }

    func pageReady() {
        note("build", Bundle.main.build)
        if ENV["MYFLAC_SCENARIO"] == "explore" { after(6) { self.explore() }; return }
        if ENV["MYFLAC_SCENARIO"] == "local" { after(6) { self.localKeep() }; return }
        if ENV["MYFLAC_SCENARIO"] == "full" { after(6) { self.fullCheck() }; return }
        if ENV["MYFLAC_SCENARIO"] == "dac" { after(5) { self.dacCheck(0) }; return }
        if ENV["MYFLAC_SCENARIO"] == "perf" { let t = PerfTest(self); sysTest = t; t.pageLoaded(); t.run(); return }
        if ENV["MYFLAC_SCENARIO"] == "syspeq" { after(5) { let t = SysPeqTest(self); self.sysTest = t; t.run() }; return }
        // give the page and its helper (service worker) time to start
        after(8) { self.pageChecks() }
    }

    func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

    func js(_ code: String, _ done: @escaping (Any?) -> Void) {
        if #available(macOS 11.0, *) {
            app.web.callAsyncJavaScript(code, arguments: [:], in: nil, in: .page) { res in
                switch res { case .success(let v): done(v); case .failure(let e): done("ERROR " + e.localizedDescription) }
            }
        } else { app.web.evaluateJavaScript(code) { v, e in done(v ?? e.map { "ERROR \($0)" }) } }
    }

    private func pageChecks() {
        let code = """
        const a = document.createElement("audio");
        let played = "no";
        try {
          // a short silent WAV made here: does sound start without a click (the app allows it)?
          const n = 8000, b = new ArrayBuffer(44 + n), v = new DataView(b), w = (o, s) => { for (let i = 0; i < s.length; i++) v.setUint8(o + i, s.charCodeAt(i)); };
          w(0, "RIFF"); v.setUint32(4, 36 + n, true); w(8, "WAVE"); w(12, "fmt "); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
          v.setUint32(24, 8000, true); v.setUint32(28, 8000, true); v.setUint16(32, 1, true); v.setUint16(34, 8, true); w(36, "data"); v.setUint32(40, n, true);
          for (let i = 0; i < n; i++) v.setUint8(44 + i, 128);
          const t = new Audio(URL.createObjectURL(new Blob([b], { type: "audio/wav" })));
          await t.play(); played = "yes"; t.pause();
        } catch (e) { played = "error " + e.name; }
        let reg = null; try { reg = await navigator.serviceWorker.getRegistration(); } catch(e){}
        return {
          href: location.href, title: document.title,
          appVer: (document.getElementById("appVer") || {}).textContent || "",
          sw: !!navigator.serviceWorker, swReg: !!reg, swControl: !!(navigator.serviceWorker && navigator.serviceWorker.controller),
          flac: a.canPlayType("audio/flac"), opus: a.canPlayType('audio/ogg; codecs="opus"'), caf: a.canPlayType("audio/x-caf"),
          mediaSession: "mediaSession" in navigator, worklet: typeof AudioWorkletNode !== "undefined",
          native: !!(window.MHDNative && window.MHDNative.mac), ua: navigator.userAgent, played,
          signInScreen: !!document.querySelector(".signin"), localStorage: (() => { try { localStorage.setItem("t", "1"); return true; } catch(e){ return false; } })(),
          fullscreen: !!document.fullscreenEnabled,
          tipHidden: [...document.querySelectorAll(".tip")].every(e => getComputedStyle(e).display === "none"),
          sat: document.documentElement.style.getPropertyValue("--sat")
        };
        """
        js(code) { v in
            self.note("page", v ?? "nil")
            let w = self.app.window!, box = w.contentView!.bounds, st = self.app.strip.frame
            self.note("titleBar", ["transparent": w.titlebarAppearsTransparent, "titleHidden": w.titleVisibility == .hidden,
                                   "fullSize": w.styleMask.contains(.fullSizeContentView), "bar": Int(self.app.barH),
                                   "strip": [Int(st.minX), Int(box.height - st.maxY), Int(st.width), Int(st.height)], "box": [Int(box.width), Int(box.height)],
                                   "web": [Int(self.app.web.frame.width), Int(self.app.web.frame.height)], "stripOnTop": w.contentView!.subviews.last === self.app.strip])
            self.signInChecks()
        }
    }

    private func signInChecks() {
        let home = AppDelegate.isOurs(app.web.url) ? (app.web.url?.absoluteString ?? AppDelegate.home.absoluteString) : AppDelegate.home.absoluteString
        let base = home.components(separatedBy: "#")[0].components(separatedBy: "?")[0]
        func ask(_ st: String, quiet: Bool) -> URL {
            var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            c.queryItems = [URLQueryItem(name: "redirect_uri", value: base), URLQueryItem(name: "state", value: st)] + (quiet ? [URLQueryItem(name: "prompt", value: "none")] : [])
            return c.url!
        }
        // 0. what a request leads to: [wanted, granted ("" = no key), quiet] -> plan
        let ro = Auth.scope, full = Auth.full
        let cases: [(Set<String>, Set<String>?, Bool)] = [
            ([ro], nil, true), ([ro], nil, false), ([ro], [ro], true), ([ro], [ro], false),
            ([full], [ro], false), ([full], [ro], true), ([full], [full], false), ([ro], [full], true), ([full], [ro, full], false),
        ]
        note("authPlans", cases.map { c in
            [c.0.sorted().joined(separator: " "), c.1.map { $0.sorted().joined(separator: " ") } ?? "", c.2 ? "quiet" : "asked",
             Auth.plan(wanted: c.0, granted: c.1, quiet: c.2).rawValue]
        })
        note("authAsks", [([full], [ro]), ([ro, full], nil), ([ro], nil), ([ro], [full])].map { (w: Set<String>, g: Set<String>?) in
            Auth.asking(wanted: w, granted: g).sorted().joined(separator: " ")
        })
        KeyStore.save("TEST-KEPT", scope: "\(ro) \(full)")
        note("keptScope", KeyStore.grantedScopes.sorted())
        KeyStore.refreshToken = "TEST-KEPT" // same key again: keeps what it carries
        note("keptScopeAgain", KeyStore.grantedScopes.sorted())
        KeyStore.refreshToken = "TEST-OLD" // a key from before: read-only
        note("oldKeyScope", KeyStore.grantedScopes.sorted())
        KeyStore.refreshToken = nil
        // 1. no key yet, quiet renewal: the page must hear "login_required" (no window may open)
        app.auth.start(ask("T1", quiet: true))
        after(4) {
            self.note("quietNoKey", self.app.auth.lastFragment)
            self.js("return location.href") { v in self.note("hrefAfterQuiet", v ?? "") }
            // 2. with a key: a new pass at once (the test's own token server)
            KeyStore.refreshToken = "TEST-REFRESH"
            // the page itself only takes an answer to a question it asked (same "state")
            self.js("localStorage.removeItem('gauth'); localStorage.setItem('gstate', JSON.stringify({ s: 'T2', quiet: true, resume: null })); return 1") { _ in
                self.app.auth.start(ask("T2", quiet: true))
            }
            self.after(5) {
                self.note("quietWithKey", self.app.auth.lastFragment)
                self.js("return JSON.parse(localStorage.getItem('gauth') || 'null')") { v in
                    self.note("gauthAfter", v ?? "nil")
                    // 3. the key was refused (token server answers 400 the 2nd time): key dropped, quiet says login_required
                    self.app.auth.start(ask("T3", quiet: true))
                    self.after(4) {
                        self.note("quietRefused", self.app.auth.lastFragment)
                        self.note("keyAfterRefused", KeyStore.refreshToken ?? "nil")
                        self.navChecks()
                    }
                }
            }
        }
    }

    private func navChecks() {
        // a link to another site must not open inside the app
        js("location.assign('https://example.com/'); await new Promise(r => setTimeout(r, 1500)); return location.host") { v in
            self.note("externalStayed", v ?? "")
            self.js("return document.title") { t in
                self.note("titleEnd", t ?? "")
                self.flush()
                if ENV["MYFLAC_UPDATE_URL"] != nil {
                    self.app.updater.check(manual: false, autoAccept: true)
                    self.after(60) { self.note("updateTimeout", true); self.flush(); NSApp.terminate(nil) }
                } else { NSApp.terminate(nil) }
            }
        }
    }

    // MARK: explore (CI): plays the test library from the fake Drive, records what the page shows over time and takes pictures

    private var shotDir: String { (out as NSString).deletingLastPathComponent }
    func shot(_ name: String, _ done: @escaping () -> Void) {
        app.web.takeSnapshot(with: nil) { img, _ in
            if let img = img, let t = img.tiffRepresentation, let b = NSBitmapImageRep(data: t), let png = b.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: self.shotDir + "/" + name + ".png"))
            }
            done()
        }
    }
    /// a real mouse click (or drag) at a spot in the page, as macOS would deliver it
    func mouse(_ x: Double, _ y: Double, to x2: Double? = nil) {
        let w = app.window!, v = app.web!
        func pt(_ x: Double, _ y: Double) -> NSPoint { v.convert(NSPoint(x: x, y: v.isFlipped ? y : v.bounds.height - y), to: nil) }
        func ev(_ t: NSEvent.EventType, _ p: NSPoint) {
            if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) { w.sendEvent(e) }
        }
        ev(.leftMouseDown, pt(x, y))
        if let x2 = x2 { for i in 1...10 { ev(.leftMouseDragged, pt(x + (x2 - x) * Double(i) / 10, y)) } }
        ev(.leftMouseUp, pt(x2 ?? x, y))
    }
    /// a real Esc key press, through the app like a keyboard's
    func esc() {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: app.window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
            NSApp.sendEvent(e)
        }
    }
    private func openSheets(_ done: @escaping (Any?) -> Void) {
        js("return ['lyrSheet','qSheet','eqSheet','actSheet'].filter(id => !document.getElementById(id).hidden).join(',') || 'none'", done)
    }
    private func rect(_ sel: String, _ done: @escaping ([Double]) -> Void) {
        js("const e = document.querySelector(\(jsString(sel))); if (!e) return []; const r = e.getBoundingClientRect(); return [r.left, r.top, r.width, r.height];") { v in
            done((v as? [NSNumber])?.map { $0.doubleValue } ?? [])
        }
    }
    func explore() {
        let steps = """
        const S = ms => new Promise(r => setTimeout(r, ms)), $ = id => document.getElementById(id);
        window.__trace = []; let last = "";
        window.__ev = [];
        const evs = ["seeking", "seeked", "playing", "waiting", "pause", "ended", "loadstart", "durationchange", "error", "stalled"];
        const hook = a => { if (a.__h) return; a.__h = 1; for (const n of evs) a.addEventListener(n, () => window.__ev.push([Math.round(performance.now()), n, [...document.querySelectorAll("audio")].indexOf(a), Math.round(a.currentTime * 100) / 100, Math.round((a.duration || 0) * 100) / 100])); };
        document.querySelectorAll("audio").forEach(hook); setInterval(() => document.querySelectorAll("audio").forEach(hook), 500);
        window.addEventListener("pointerup", e => window.__ev.push([Math.round(performance.now()), "pointerup", e.target.className || e.target.id || e.target.tagName]), true);
        window.addEventListener("pointerdown", e => window.__ev.push([Math.round(performance.now()), "pointerdown", e.target.className || e.target.id || e.target.tagName]), true);
        window.__tr = setInterval(() => {
          const els = [...document.querySelectorAll("audio")].map(a => [(a.currentSrc || "").split("/stream/")[1] ? (a.currentSrc.split("/stream/")[1] || "").slice(0, 12) : (a.currentSrc ? "other" : ""), Math.round(a.currentTime * 10) / 10, Math.round((a.duration || 0) * 10) / 10, a.paused ? "P" : ">"]);
          const r = [$("npTitle").textContent, $("tCur").textContent, $("tDur").textContent, $("seek").value, els];
          const k = JSON.stringify(r); if (k !== last){ last = k; window.__trace.push([Math.round(performance.now()), ...r]); }
        }, 100);
        for (let i = 0; i < 50 && !document.querySelector(".row"); i++) await S(200);
        const rows = [...document.querySelectorAll(".row")];
        window.__rows = rows.map(r => r.textContent.replace(/\\s+/g, " ").trim());
        rows[0].click();
        await S(5000);
        return window.__rows;
        """
        js(steps) { v in
            self.note("rows", v ?? "nil")
            self.shot("1-playing") {
                self.rect("#seek") { r in
                    guard r.count == 4 else { self.note("seekRect", "none"); self.exploreEnd(); return }
                    self.note("seekRect", r)
                    // a click on the bar at 85% (real mouse), then watch the song run out and the next one start
                    self.mouse(r[0] + r[2] * 0.85, r[1] + r[3] / 2)
                    self.after(14) {
                        self.shot("2-next-song") {
                            // a drag from 10% to 90% on the second song, then to its end and into the third
                            self.mouse(r[0] + r[2] * 0.1, r[1] + r[3] / 2, to: r[0] + r[2] * 0.9)
                            self.after(12) { self.lyricsAndSheets() }
                        }
                    }
                }
            }
        }
    }
    private func lyricsAndSheets() {
        let code = """
        const S = ms => new Promise(r => setTimeout(r, ms)), $ = id => document.getElementById(id);
        const rows = [...document.querySelectorAll(".row")]; rows[0].click(); await S(4000);
        return { lc: !$("lcWrap").hidden, lines: $("lcLines").children.length, plain: ($("lcPlain").textContent || "").slice(0, 80), title: $("npTitle").textContent };
        """
        js(code) { v in
            self.note("lyricsCard", v ?? "nil")
            self.shot("3-lyrics-card") {
                self.js("document.getElementById('lyrBtn').click(); await new Promise(r => setTimeout(r, 1500)); return document.getElementById('lyrLines').children.length") { n in
                    self.note("lyricsSheetLines", n ?? "nil")
                    self.shot("4-lyrics-sheet") {
                        self.esc()
                        self.after(0.8) { self.openSheets { o in
                            self.note("escLyrics", o ?? "nil")
                            self.js("document.getElementById('eqBtn').click(); await new Promise(r => setTimeout(r, 1200)); return 1") { _ in
                                self.shot("5-peq") {
                                    self.esc()
                                    self.after(0.8) { self.openSheets { o in
                                        self.note("escPeq", o ?? "nil")
                                        self.js("document.getElementById('qBtn').click(); await new Promise(r => setTimeout(r, 1200)); return 1") { _ in
                                            self.shot("6-queue") {
                                                self.esc()
                                                self.after(0.8) { self.openSheets { o in
                                                    self.note("escQueue", o ?? "nil")
                                                    self.js("const r = [...document.querySelectorAll('.row')]; const o = r.find(x => /Opus/.test(x.textContent)); if (o) o.click(); await new Promise(r => setTimeout(r, 8000)); return getComputedStyle(document.documentElement).overscrollBehaviorY + '/' + getComputedStyle(document.body).overscrollBehaviorY") { ob in
                                                        self.note("overscroll", ob ?? "nil")
                                                        self.shot("7-opus") { self.flacCheck() }
                                                    }
                                                } }
                                            }
                                        }
                                    } }
                                }
                            }
                        } }
                    }
                }
            }
        }
    }
    /// JS: play the song whose row matches, put it at `at` seconds, and time how long it takes to run out: a song that
    /// really went to `at` ends (len - at) seconds later. Gives where the player truly landed (WebKit guesses for FLACs
    /// without a SEEKTABLE).
    static let seekMeasureJS = """
    const S = ms => new Promise(r => setTimeout(r, ms));
    const playingEl = () => [...document.querySelectorAll("audio")].find(x => !x.paused && x.currentTime > 0.5);
    async function seekMeasure(match, at, len){
      const r = [...document.querySelectorAll(".row")].find(x => match.test(x.textContent)); if (!r) return "no row";
      r.click(); await S(600);
      for (let i = 0; i < 50 && !playingEl(); i++) await S(200);
      const a = playingEl(); if (!a) return "not playing";
      const d0 = a.duration; await S(1500);
      const t0 = performance.now(); let tsk = 0, tend = 0, curEnd = 0, durEnd = 0, curSk = 0;
      const p = new Promise(res => {
        a.addEventListener("seeked", () => { if (!tsk){ tsk = performance.now(); curSk = a.currentTime; } }, { once: true });
        a.addEventListener("ended", () => { tend = performance.now(); curEnd = a.currentTime; durEnd = a.duration; res(); }, { once: true });
        setTimeout(res, len * 1000 + 8000);
      });
      a.currentTime = at;
      await p;
      const r2 = x => Math.round(x * 100) / 100;
      return { song: match.source, at, d0: r2(d0), seekMs: tsk ? Math.round(tsk - t0) : -1, curAtSeeked: r2(curSk),
               landing: tend && tsk ? r2(len - (tend - tsk) / 1000) : null, curEnd: r2(curEnd), durEnd: r2(durEnd) };
    }
    """
    /// JS: plain players (not the app's), muted, each put at `at` seconds; the time from "seeked" to the real end says
    /// where the sound truly went (the WAV, which seeks exactly everywhere, is the yardstick)
    static let seekLabJS = """
    const S = ms => new Promise(r => setTimeout(r, ms));
    async function lab(name, url, at, len){
      const a = new Audio(); a.muted = true; a.preload = "auto"; a.src = url;
      const r = { name, at };
      try { await a.play(); } catch(e){ return { name, at, err: "play " + e.name + " " + (a.error ? a.error.code : "") }; }
      await S(1500);
      r.d0 = Math.round(a.duration * 100) / 100;
      let tsk = 0, tend = 0;
      const p = new Promise(res => {
        a.addEventListener("seeked", () => { if (!tsk){ tsk = performance.now(); r.curSk = Math.round(a.currentTime * 100) / 100; } }, { once: true });
        a.addEventListener("ended", () => { tend = performance.now(); r.curEnd = Math.round(a.currentTime * 100) / 100; r.durEnd = Math.round(a.duration * 100) / 100; res(); }, { once: true });
        setTimeout(res, (len - at) * 1000 + 10000);
      });
      const t0 = performance.now(); a.currentTime = at; await p;
      r.seekMs = tsk ? Math.round(tsk - t0) : -1;
      r.landing = tend && tsk ? Math.round((len - (tend - tsk) / 1000) * 100) / 100 : null;
      a.pause(); a.removeAttribute("src"); a.load();
      return r;
    }
    const url = id => "/drive/v3/files/" + id + "?alt=media";
    async function blobUrl(id){ const b = await (await fetch(url(id))).blob(); return URL.createObjectURL(b); }
    async function batch(list){ return Promise.all(list.map(([n, u, at]) => lab(n, u, at, 24))); }
    """
    /// JS: play the song whose row matches, click the seek bar at `frac` like a mouse, then time until it really ends
    static let appSeekJS = """
    const playingEl = () => [...document.querySelectorAll("audio")].find(x => !x.paused && x.currentTime > 0.3);
    async function appSeek(match, frac, len){
      const row = [...document.querySelectorAll(".row")].find(x => match.test(x.textContent)); if (!row) return "no row";
      row.click(); await S(600);
      for (let i = 0; i < 50 && !playingEl(); i++) await S(200);
      await S(3500); // by now the whole song is in the worker's memory and the CAF is ready
      const hit = document.querySelector(".seek-hit"), rc = document.getElementById("seek").getBoundingClientRect();
      const x = rc.left + rc.width * frac, y = rc.top + rc.height / 2, want = frac * len, t0 = performance.now();
      for (const type of ["pointerdown", "pointerup"]) hit.dispatchEvent(new PointerEvent(type, { clientX: x, clientY: y, pointerId: 7, pointerType: "mouse", button: 0, buttons: type === "pointerdown" ? 1 : 0, bubbles: true }));
      let a = null;
      for (let i = 0; i < 200; i++){ await S(25); a = playingEl(); if (a && !a.seeking && Math.abs(a.currentTime - want) < 1.5) break; a = null; }
      if (!a) return { song: match.source, err: "not playing at the spot" };
      const tPlay = performance.now(), c = a.currentTime;
      const r = { song: match.source, want: Math.round(want * 100) / 100, readyMs: Math.round(tPlay - t0), box: (a.currentSrc.match(/[?&]w=(\\w+)/) || [, a.currentSrc.startsWith("blob:") ? "blob" : "flac"])[1], cur: Math.round(c * 100) / 100 };
      const tEnd = await new Promise(res => { a.addEventListener("ended", () => res(performance.now()), { once: true }); setTimeout(() => res(0), (len - want) * 1000 + 8000); });
      r.realAt = tEnd ? Math.round((len - (tEnd - tPlay) / 1000) * 100) / 100 : null; // where the sound really was when cur was read
      r.off = r.realAt === null ? null : Math.round((c - r.realAt) * 100) / 100;
      r.dur = document.getElementById("tDur").textContent;
      return r;
    }
    """
    /// Songs shaped like big real FLACs (loudness changes a lot): what length the player shows, what the app does when one
    /// runs out by itself, and where a seek really lands, with no SEEKTABLE / a full one / a thin one
    private func flacCheck() {
        let natural = """
        const S = ms => new Promise(r => setTimeout(r, ms));
        const r = [...document.querySelectorAll(".row")].find(x => /K1/.test(x.textContent)); if (!r) return "no row";
        window.__ev.push([Math.round(performance.now()), "K1-NATURAL"]);
        r.click(); await S(33000);
        return document.getElementById("npTitle").textContent;
        """
        js(natural) { v in
            self.note("k1Natural", v ?? "nil")
            // the app's own seek (a mouse click on the bar) on a FLAC: once the song is whole in the worker's memory it moves to
            // the CAF box; how far from the asked spot the sound really is shows in when it ends (no gapless start meanwhile)
            let appRun = """
            localStorage.setItem("gapBad", String(Date.now())); window.__ev.push([Math.round(performance.now()), "K-APPSEEK"]);
            const out = [await appSeek(/K1/, 0.5, 24), await appSeek(/K3/, 0.75, 24)];
            const sz = (await (await fetch("/drive/v3/files/songK1000000")).json()).size;
            out.push(...await batch([["K0wav", url("songK0000000"), 12], ["K1-sw-fcaf", "stream/songK1000000?k=test-key&n=" + sz + "&t=audio%2Fx-caf&w=fcaf&ap=1", 12]]));
            localStorage.removeItem("gapBad");
            return out;
            """
            self.js(SelfTest.seekLabJS + SelfTest.appSeekJS + appRun) { m in
                self.note("kSeeks", m ?? "nil")
                self.localSeek()
            }
        }
    }
    /// Local songs: picked "files" (made here from the fake Drive's songs), then clicks on the seek bar; the timeline shows
    /// how long each click takes to reach the new spot
    private func localSeek() {
        let code = """
        const S = ms => new Promise(r => setTimeout(r, ms));
        const ids = [["songA1000000", "01 Bai Mot.flac"], ["songA2000000", "02 Bai Hai.flac"], ["songB1000000", "01 Bai Opus.opus"], ["songK1000000", "01 Bai K1.flac"]];
        const dt = new DataTransfer();
        for (const [id, name] of ids){ const b = await (await fetch("/drive/v3/files/" + id + "?alt=media")).blob(); dt.items.add(new File([b], name, { type: b.type })); }
        const inp = document.getElementById("localFiles"); inp.files = dt.files; inp.dispatchEvent(new Event("change", { bubbles: true }));
        await S(3000);
        const rows = [...document.querySelectorAll(".row")]; window.__ev.push([Math.round(performance.now()), "LOCAL", rows.length]);
        const r = rows.find(x => /Hai/.test(x.textContent)) || rows[0]; if (r) r.click();
        await S(3000);
        return rows.map(x => x.textContent.replace(/\\s+/g, " ").trim().slice(0, 60));
        """
        js(code) { v in
            self.note("localRows", v ?? "nil")
            self.rect("#seek") { r in
                guard r.count == 4 else { self.exploreEnd(); return }
                let y = r[1] + r[3] / 2
                self.mouse(r[0] + r[2] * 0.3, y)
                self.after(2) {
                    self.mouse(r[0] + r[2] * 0.7, y)
                    self.after(2) {
                        self.mouse(r[0] + r[2] * 0.5, y)
                        self.after(2) {
                            self.shot("8-local") {
                                self.app.window.setContentSize(NSSize(width: 640, height: 820))
                                self.after(2) { self.shot("9-narrow") {
                                    self.js(SelfTest.seekLabJS + SelfTest.appSeekJS + "localStorage.setItem('gapBad', String(Date.now())); const r = await appSeek(/K1/, 0.5, 24); localStorage.removeItem('gapBad'); return r;") { m in self.note("kLocalSeek", m ?? "nil"); self.exploreEnd() }
                                } }
                            }
                        }
                    }
                }
            }
        }
    }
    // MARK: local (CI): a music folder picked in the app stays after the web update, ⌘R and a new start, on the same song
    // and second, paused; "Bỏ danh sách Local" forgets it

    private func localState(_ done: @escaping (Any?) -> Void) {
        js("""
        const S = ms => new Promise(r => setTimeout(r, ms)), $ = id => document.getElementById(id);
        for (let i = 0; i < 48 && !document.querySelector(".row"); i++) await S(250);
        await S(1000);
        return { folder: localStorage.getItem("folder"), rows: document.querySelectorAll(".row").length, title: $("npTitle").textContent,
                 tCur: $("tCur").textContent, playing: [...document.querySelectorAll("audio")].some(a => !a.paused && a.currentTime > 0),
                 last: JSON.parse(localStorage.getItem("last") || "null"), reopened: !!sessionStorage.getItem("toneFix"), empty: (document.querySelector(".empty strong") || {}).textContent || "",
                 log: JSON.parse(localStorage.getItem("plog") || "[]").slice(-14) };
        """, done)
    }
    /// plays the song with the page's PEQ on: 25 s as it is (the pitch check must stay quiet), then with its engine's clock
    /// made to run like 44.1 kHz music at 48 kHz: the app must reopen on its own, with the Local music still there
    /// (the made-up clock follows the real time: this busy test Mac's own clock runs up to 3% slow, run 52251009541)
    private static let toneJS = """
        const S = ms => new Promise(r => setTimeout(r, ms)), $ = id => document.getElementById(id);
        const log = () => JSON.parse(localStorage.getItem("plog") || "[]").filter(l => /đồng hồ âm thanh/.test(l));
        const n0 = log().length, on = $("eqOn"); if (!on.checked) on.click();
        const start = () => { const a = [...document.querySelectorAll("audio")].find(x => !x.paused); if (a) a.currentTime = 1; }; // (a 40 s song)
        document.querySelector(".js-play").click(); await S(1500); start(); await S(25000);
        $("diagOpen").click(); await S(500);
        const res = { clock: ($("diagText").textContent.match(/EQ: bật[^\\n]*/) || [""])[0], odd: log().slice(n0), reopened: !!sessionStorage.getItem("toneFix"),
                      playing: [...document.querySelectorAll("audio")].some(a => !a.paused && a.currentTime > 0) };
        const P = BaseAudioContext.prototype, d = Object.getOwnPropertyDescriptor(P, "currentTime"), o0 = new WeakMap();
        Object.defineProperty(P, "currentTime", { configurable: true, get(){ if (!o0.has(this)) o0.set(this, { o: d.get.call(this), t: performance.now() }); const z = o0.get(this); return z.o + (performance.now() - z.t) / 1000 * 48 / 44.1; } });
        start(); return res;
        """
    private func toneCheck(_ done: @escaping () -> Void) {
        js(SelfTest.toneJS) { v in
            self.note("tone", v ?? "nil")
            self.after(32) { self.localState { v in self.note("localAfterTone", v ?? "nil"); done() } }
        }
    }

    func localKeep() {
        let play = """
        const S = ms => new Promise(r => setTimeout(r, ms)), $ = id => document.getElementById(id);
        for (let i = 0; i < 40 && !document.querySelector(".row"); i++) await S(250);
        const rows = [...document.querySelectorAll(".row")];
        const r = rows.find(x => /Hai/.test(x.textContent)) || rows[0];
        if (!r) return { rows: 0, empty: (document.querySelector(".empty strong") || {}).textContent || "", log: JSON.parse(localStorage.getItem("plog") || "[]").slice(-14) };
        r.click(); await S(3000);
        const a = [...document.querySelectorAll("audio")].find(x => !x.paused);
        if (a) a.currentTime = 12;
        await S(1500);
        document.querySelectorAll("audio").forEach(x => x.pause()); await S(800);
        return { rows: rows.length, title: $("npTitle").textContent, tCur: $("tCur").textContent, played: !!a,
                 folder: localStorage.getItem("folder"), last: JSON.parse(localStorage.getItem("last") || "null") };
        """
        app.window.setContentSize(NSSize(width: 1180, height: 780)) // the big player shows its time (the explore run left it narrow)
        // 1. the person picks the folder ("Chọn cả thư mục"); the click comes through the app, like a real one
        app.web.evaluateJavaScript("document.getElementById('localDir').click(); 1") { _, _ in
            self.after(5) { self.js(play) { v in
                self.note("localPlayed", v ?? "nil")
                // 2. "Cập nhật" in the app's update box
                self.app.web.evaluateJavaScript("window.__mhdWebUpdateGo && window.__mhdWebUpdateGo(); 1") { _, _ in
                    self.after(8) { self.localState { v in
                        self.note("localAfterUpdate", v ?? "nil")
                        self.shot("L1-after-update") {
                            // 3. ⌘R (Xem > Tải lại)
                            self.app.reload()
                            self.after(8) { self.localState { v in
                                self.note("localAfterReload", v ?? "nil")
                                // 4. the pitch check, on this Mac's own sound engine
                                self.toneCheck {
                                // 5. "Bỏ danh sách Local": forgotten, so the next start shows the screen to pick music
                                self.js("const b = document.getElementById('localClear'); b.click(); await new Promise(r => setTimeout(r, 400)); if (b.dataset.sure) b.click(); await new Promise(r => setTimeout(r, 1500)); return 1") { _ in
                                    self.app.reload()
                                    self.after(8) { self.localState { v in
                                        self.note("localAfterForget", v ?? "nil")
                                        self.note("localPicksLeft", (UserDefaults.standard.array(forKey: AppDelegate.picksKey) ?? []).count)
                                        self.note("dacLog", self.app.dac.log)
                                        self.shot("L2-after-forget") { self.flush(); NSApp.terminate(nil) }
                                    } }
                                }
                                }
                            } }
                        }
                    } }
                }
            } }
        }
    }

    // MARK: dac (CI): when the output device changes its sample rate, music keeps its speed (no pitch change): plain players
    // at 44.1k and 96k, a player through an AudioContext made before the change (the PEQ case), and the contexts' own clocks

    static let speedJS = """
    const S = ms => new Promise(r => setTimeout(r, ms));
    function wav(sr, sec){ const n = sr * sec, b = new ArrayBuffer(44 + n * 2), v = new DataView(b), w = (o, s) => { for (let i = 0; i < s.length; i++) v.setUint8(o + i, s.charCodeAt(i)); };
      w(0, "RIFF"); v.setUint32(4, 36 + n * 2, true); w(8, "WAVE"); w(12, "fmt "); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
      v.setUint32(24, sr, true); v.setUint32(28, sr * 2, true); v.setUint16(32, 2, true); v.setUint16(34, 16, true); w(36, "data"); v.setUint32(40, n * 2, true);
      for (let i = 0; i < n; i++) v.setInt16(44 + i * 2, Math.round(Math.sin(i * 440 * 2 * Math.PI / sr) * 1500), true);
      return b; }
    const r3 = x => Math.round(x * 1000) / 1000;
    async function elSpeed(sr, ctx){
      const a = new Audio(URL.createObjectURL(new Blob([wav(sr, 8)], { type: "audio/wav" }))); a.volume = 0.2;
      if (ctx){ try { ctx.createMediaElementSource(a).connect(ctx.destination); } catch(e){ return "route " + e.name; } }
      try { await a.play(); } catch(e){ return "play " + e.name; }
      await S(1000); const m0 = a.currentTime, w0 = performance.now(); await S(4000);
      const r = (a.currentTime - m0) / ((performance.now() - w0) / 1000); a.pause(); a.removeAttribute("src"); a.load(); return r3(r);
    }
    async function ctxSpeed(ctx){ const c0 = ctx.currentTime, w0 = performance.now(); await S(3000); return r3((ctx.currentTime - c0) / ((performance.now() - w0) / 1000)); }
    async function newCtx(){ const c = new AudioContext(), o = c.createOscillator(), g = c.createGain(); g.gain.value = 0.001; o.connect(g).connect(c.destination); o.start(); try { await c.resume(); } catch(e){} await S(400); return c; }
    async function speeds(){
      if (!window.__ctx0) window.__ctx0 = await newCtx();
      const c1 = await newCtx();
      const out = { el44: await elSpeed(44100), el96: await elSpeed(96000), peq44: await elSpeed(44100, window.__ctx0), oldCtx: await ctxSpeed(window.__ctx0),
                    oldRate: window.__ctx0.sampleRate, oldState: window.__ctx0.state, newCtx: await ctxSpeed(c1), newRate: c1.sampleRate };
      c1.close(); return out;
    }
    """
    private var dacRes: [[String: Any]] = []
    func dacCheck(_ k: Int) {
        let rates: [Double] = [0, 96000, 48000, 44100, 192000, 48000]
        guard k < rates.count else { note("dacSpeeds", dacRes); note("dacLog", app.dac.log); flush(); NSApp.terminate(nil); return }
        let r = rates[k]
        DispatchQueue.global().async {
            let msg = r > 0 ? DacRate.apply(r) : "start"
            let d = DacRate.outputDevice()
            let nominal = d.map { DacRate.nominal($0) } ?? 0
            let avail = d.map { DacRate.available($0).map { [$0.mMinimum, $0.mMaximum] } } ?? []
            // right after a switch, the CI Mac's sound system now and then stalls for a few seconds (the contexts' own
            // clocks then read far below 1, e.g. 0.09) and a player measures off: such a reading is taken again, up to
            // 3 more times 3 s apart; a real wrong speed (a pitch change) stays wrong, so this cannot hide one.
            // The first reading is kept.
            func measure(_ tries: Int, _ first: Any?) {
                let again = tries >= 3
                self.js(SelfTest.speedJS + "return await speeds();") { v in
                    let sp = v as? [String: Any] ?? [:]
                    let off = ["el44", "el96", "peq44"].contains { k in
                        guard let x = (sp[k] as? NSNumber)?.doubleValue else { return true }
                        return x < 0.97 || x > 1.03
                    }
                    if off && !again { self.after(3) { measure(tries + 1, first ?? v) }; return }
                    var row: [String: Any] = ["asked": r, "msg": msg, "nominal": nominal, "available": avail, "speeds": v ?? "nil"]
                    if tries > 0 { row["firstTry"] = first ?? "nil"; row["tries"] = tries + 1 }
                    self.dacRes.append(row)
                    self.dacCheck(k + 1)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { measure(0, nil) }
        }
    }

    /// the full screen player (FullWindow.swift): in and out twice; the window must cover the screen and come back as it was
    func fullCheck() {
        let setup = """
        const S = ms => new Promise(r => setTimeout(r, ms)), mm = matchMedia.bind(window);
        window.matchMedia = q => /reduced-motion/.test(q) ? { matches: false, addEventListener(){} } : mm(q); // CI Macs ask for no motion
        for (let i = 0; i < 50 && !document.querySelector(".row"); i++) await S(200);
        document.querySelector(".row").click(); await S(3000);
        // where the cover is on every frame of the next four seconds
        window.__path = () => { const o = [], s = performance.now(), f = () => { const r = document.getElementById("cover").getBoundingClientRect(); o.push([performance.now() - s, r.x, r.y, r.width].map(Math.round)); if (performance.now() - s < 4000) requestAnimationFrame(f); }; window.__p = o; f(); };
        return document.querySelectorAll(".row").length;
        """
        func state(_ k: String, _ done: @escaping () -> Void) {
            js("return { page: document.body.className, see: document.documentElement.className, size: [innerWidth, innerHeight], sat: document.documentElement.style.getPropertyValue('--sat'), path: window.__p || [] }") { v in
                let w = self.app.window!, f = w.frame, s = w.screen?.frame ?? .zero
                self.note(k, ["page": v ?? "nil", "frame": [f.minX, f.minY, f.width, f.height], "screen": [s.minX, s.minY, s.width, s.height], "titled": w.styleMask.contains(.titled),
                              "level": w.level.rawValue, "alpha": w.alphaValue, "opaque": w.isOpaque, "key": w.isKeyWindow, "keysToPage": w.firstResponder === self.app.web,
                              "strip": !self.app.strip.isHidden, "windows": NSApp.windows.filter { $0.isVisible }.count] as [String: Any])
                done()
            }
        }
        func settled(_ into: Bool, _ tries: Int, _ done: @escaping () -> Void) { // (a CI Mac can stand still for seconds)
            after(1) { self.app.full.on == into && self.app.window.level == .normal || tries == 0 ? self.after(3, done) : settled(into, tries - 1, done) }
        }
        func press(_ k: String, _ done: @escaping () -> Void) {
            js("window.__path(); document.getElementById('npFullBtn').click(); return 1") { _ in settled(k.hasPrefix("in"), 8) { state(k, done) } }
        }
        func lost(_ done: @escaping () -> Void) { // the app's answers never reach the page: both must end up in the normal window
            js("window.__p = 0; window.__mhdFull = () => {}; document.getElementById('npFullBtn').click(); return 1") { _ in self.after(8) { state("lost", done) } }
        }
        js(setup) { v in
            self.note("rows", v ?? "nil")
            state("start") { press("in1") { press("out1") { press("in2") { press("out2") { lost { self.flush(); NSApp.terminate(nil) } } } } } }
        }
    }

    private func exploreEnd() {
        // the page's "new version" message reaches the app's own box (in a test run the box only notes it)
        js("window.webkit.messageHandlers.mhd.postMessage({ type: 'webUpdate', ver: 'CI' }); return 1") { _ in self.after(1) { self.exploreFinish() } }
    }
    private func exploreFinish() {
        js("clearInterval(window.__tr); return { trace: window.__trace, ev: window.__ev, log: JSON.parse(localStorage.getItem('plog') || '[]') }") { v in
            self.note("explore", v ?? "nil")
            self.note("dacLog", self.app.dac.log)
            self.flush()
            NSApp.terminate(nil)
        }
    }
}
