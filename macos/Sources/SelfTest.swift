import Cocoa
import WebKit

/// CI only (MYFLAC_SELFTEST=<file>): checks the app on a real Mac and writes what it found as JSON, then quits
/// (or lets the updater replace and reopen the app, when MYFLAC_UPDATE_URL is given).
final class SelfTest {
    unowned let app: AppDelegate
    let out: String
    private var r: [String: Any] = [:]

    init(app: AppDelegate, out: String) { self.app = app; self.out = out }
    func note(_ k: String, _ v: Any) { r[k] = v }
    func flush() {
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: URL(fileURLWithPath: out)) }
    }

    func pageReady() {
        note("build", Bundle.main.build)
        // give the page and its helper (service worker) time to start
        after(8) { self.pageChecks() }
    }

    private func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

    private func js(_ code: String, _ done: @escaping (Any?) -> Void) {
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
          tipHidden: [...document.querySelectorAll(".tip")].every(e => getComputedStyle(e).display === "none")
        };
        """
        js(code) { v in
            self.note("page", v ?? "nil")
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
        KeyStore.refreshToken = nil
        // 1. no key yet, quiet renewal: the page must hear "login_required" (no window may open)
        app.auth.start(ask("T1", quiet: true))
        after(4) {
            self.note("quietNoKey", self.app.auth.lastFragment)
            self.js("return location.href") { v in self.note("hrefAfterQuiet", v ?? "") }
            // 2. with a key: a new pass at once (the test's own token server)
            KeyStore.refreshToken = "TEST-REFRESH"
            // the page itself only takes an answer to a question it asked (same "state")
            self.js("localStorage.setItem('gstate', JSON.stringify({ s: 'T2', quiet: true, resume: null })); return 1") { _ in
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
}
