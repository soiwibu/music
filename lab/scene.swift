import Cocoa
extension SelfTest {
    func resizeLab() {
        let setup = """
        if (!localStorage.getItem('gauth')) { localStorage.setItem('gauth', JSON.stringify({tok:'T',exp:Date.now()+18e6,had:1,w:1,email:'t@example.com',name:'Test'})); }
        return 1;
        """
        let go = """
        const S = ms => new Promise(r => setTimeout(r, ms)), mm = matchMedia.bind(window);
        window.matchMedia = q => /reduced-motion/.test(q) ? { matches: false, addEventListener(){} } : mm(q);
        for (let i = 0; i < 80 && document.querySelectorAll('#libBox .row').length < 50; i++) await S(250);
        document.querySelectorAll('#libBox .row')[1].click(); await S(2500);
        const p = document.getElementById('songView'); p.value = 'album'; p.dispatchEvent(new Event('change', {bubbles:true})); await S(1200); scrollTo(0, 300);
        window.__f = []; const f = t => { const k = document.querySelector('.altile'); __f.push([Math.round(t*10)/10, innerWidth]); requestAnimationFrame(f); }; requestAnimationFrame(f);
        return document.querySelectorAll('.altile').length;
        """
        js(setup) { _ in self.app.web.reload(); self.after(4) { self.js(go) { v in
            self.note("tiles", v ?? "nil")
            let s = self.app.window.screen!.frame
            self.app.window.setFrame(NSRect(x: 40, y: s.height - 60 - 760, width: 940, height: 760), display: true)
            NSApp.activate(ignoringOtherApps: true)
            self.note("screen", [s.width, s.height]); self.flush()
            FileManager.default.createFile(atPath: ENV["LAB_READY"]!, contents: nil)
            func w(_ x: CGFloat) { let f = self.app.window.frame; self.app.window.setFrame(NSRect(x: 40, y: f.minY, width: x, height: f.height), display: true) }
            self.after(6) { w(890) }; self.after(14) { w(940) }
            self.after(34) { self.js("return { f: __f, v: document.getElementById('appVer') ? document.getElementById('appVer').textContent : '' }") { v in
                self.note("edge", "\(self.app.window.backgroundColor!) theme \(String(describing: self.app.web.themeColor))"); self.note("frames", v ?? "nil"); self.note("live", self.app.labLive); self.flush(); NSApp.terminate(nil) } }
        } } }
    }
}
