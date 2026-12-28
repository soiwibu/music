import Cocoa
import WebKit

extension Bundle {
    var build: Int { Int(object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }
    var shortVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
}

let ENV = ProcessInfo.processInfo.environment
/// Test switches (only the CI test run sets MYFLAC_SELFTEST; a normal start never has it)
let SELFTEST = !(ENV["MYFLAC_SELFTEST"] ?? "").isEmpty

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static let home = URL(string: "https://soiwibu.github.io/music/")!
    static let frameName = "MyFLACMain"
    var window: MainWindow!
    var web: WKWebView!
    let auth = Auth()
    let updater = Updater()
    let dac = DacRate()
    /// "Áp dụng cho cả máy Mac": the whole Mac's sound through MyFLAC's PEQ (SysPeq.swift)
    let sysPeq = SysPeq()
    /// no loud jump in the ears when the sound moves to headphones (OutputGuard.swift)
    let outGuard = OutputGuard()
    /// the full screen player (FullWindow.swift)
    var full: FullWindow!
    var selfTest: SelfTest?
    var firstLoad = true
    /// No grey title bar: the page's own background runs up to the top edge, the three window buttons sit on it,
    /// and this strip where the bar was still moves the window (the page keeps that much room free: --sat)
    var strip: DragStrip!
    /// what shows at the window's edge while it grows faster than the page is drawn: the page's own colour there (its theme-color)
    var edge: NSColor { web.themeColor ?? .windowBackgroundColor }
    private var edgeSeen: NSKeyValueObservation?
    let barH: CGFloat = {
        let r = NSRect(x: 0, y: 0, width: 600, height: 400), h = NSWindow.frameRect(forContentRect: r, styleMask: [.titled]).height - r.height
        return h >= 20 && h <= 60 ? h : 28
    }()

    var startURL: URL {
        if SELFTEST, let s = ENV["MYFLAC_START_URL"], let u = URL(string: s) { return u }
        return AppDelegate.home
    }

    /// pages that open inside the app: the web app itself (anything else opens in the normal browser)
    static func isOurs(_ u: URL?) -> Bool {
        guard let u = u else { return false }
        if u.absoluteString == "about:blank" { return true }
        if u.scheme == "https" && u.host == "soiwibu.github.io" && (u.path == "/music" || u.path.hasPrefix("/music/")) { return true }
        if SELFTEST, let s = ENV["MYFLAC_START_URL"], let t = URL(string: s), t.host == u.host, t.port == u.port { return true }
        return false
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        makeWindow()
        auth.host = self
        updater.host = self
        dac.host = self
        sysPeq.host = self
        sysPeq.start()
        outGuard.host = self
        outGuard.start()
        if let out = ENV["MYFLAC_SELFTEST"], !out.isEmpty { selfTest = SelfTest(app: self, out: out) }
        web.load(URLRequest(url: startURL))
        updater.start()
        // Esc closes the open panel (lyrics, queue, PEQ, song menu), then the full screen player: the page decides what is on top
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self = self, e.keyCode == 53, e.window === self.window, self.window.attachedSheet == nil else { return e }
            self.web.evaluateJavaScript("window.__mhdEsc ? !!window.__mhdEsc() : false") { r, _ in
                if (r as? Bool) != true && self.window.styleMask.contains(.fullScreen) { self.window.toggleFullScreen(nil) }
            }
            return nil
        }
    }

    // Closing the window only hides it: the music plays on. Clicking the Dock icon brings it back; Quit (⌘Q) stops all.
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) { sysPeq.shutdown() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return true }
    func windowShouldClose(_ w: NSWindow) -> Bool { w.orderOut(nil); return false }
    @objc func showWindow() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }

    // Full screen has no window buttons at the top (they slide in with the menu bar): no room kept, no strip
    func windowWillEnterFullScreen(_ n: Notification) { topRoom(false) }
    func windowWillExitFullScreen(_ n: Notification) { topRoom(true) }
    func topRoom(_ on: Bool) {
        strip.isHidden = !on
        web.evaluateJavaScript("document.documentElement.style.setProperty('--sat','\(on ? Int(barH) : 0)px')", completionHandler: nil)
    }

    private func makeWindow() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default() // songs list, settings, PEQ, sign-in: kept between openings
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsAirPlayForMediaPlayback = true
        // looks like Safari to the page (it picks Apple's ways of playing music), plus the app's own name
        cfg.applicationNameForUserAgent = "Version/17.4 Safari/605.1.15 MyFLACMac/\(Bundle.main.build)"
        if #available(macOS 12.3, *) { cfg.preferences.isElementFullscreenEnabled = true }
        let shim = """
        window.MHDNative = { mac: true, build: \(Bundle.main.build), localKeep: true, dacRate: true, oneAsk: true,
          full: function(m){ try { m.type = "full"; window.webkit.messageHandlers.mhd.postMessage(m); } catch(e){} },
          checkUpdate: function(){ try { window.webkit.messageHandlers.mhd.postMessage({ type: "checkUpdate" }); } catch(e){} },
          sysPeq: function(j){ try { window.webkit.messageHandlers.mhd.postMessage({ type: "sysPeq", j: String(j) }); } catch(e){} return ""; },
          sysPeqStatus: function(){ return ""; },
          sysPeqSettings: function(){ try { window.webkit.messageHandlers.mhd.postMessage({ type: "sysPeqSettings" }); } catch(e){} } };
        """
        cfg.userContentController.addUserScript(WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let room = "(function(){ var f = function(){ var h = document.documentElement; h.style.setProperty('--sat','\(Int(barH))px'); h.classList.add('macbar'); }; if (document.documentElement) f(); else document.addEventListener('DOMContentLoaded', f); })();"
        cfg.userContentController.addUserScript(WKUserScript(source: room, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // the page's "add to Home Screen" tip means nothing inside the app; and the page must not stretch past its ends like a web page
        let style = "(function(){ var s = document.createElement('style'); s.textContent = '.tip{display:none!important} html,body{overscroll-behavior:none}'; (document.head || document.documentElement).appendChild(s); })();"
        cfg.userContentController.addUserScript(WKUserScript(source: style, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        cfg.userContentController.add(self, name: "mhd")
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1180, height: 780), configuration: cfg)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = false
        web.setValue(false, forKey: "drawsBackground") // no white flash before the page paints (it follows light/dark itself)

        window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "MyFLAC" // (still named in the Window menu, Mission Control and the Dock)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 420, height: 560)
        window.isReleasedWhenClosed = false
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 1180, height: 780))
        web.frame = box.bounds; web.autoresizingMask = [.width, .height]
        box.addSubview(web)
        strip = DragStrip(frame: NSRect(x: 0, y: box.bounds.height - barH, width: box.bounds.width, height: barH))
        strip.autoresizingMask = [.width, .minYMargin]
        box.addSubview(strip)
        window.contentView = box
        window.delegate = self
        window.collectionBehavior = [.fullScreenPrimary]
        full = FullWindow(self); window.full = full
        edgeSeen = web.observe(\.themeColor) { [weak self] _, _ in
            if let self = self, self.window.isOpaque { self.window.backgroundColor = self.edge }
        }
        if !window.setFrameUsingName(AppDelegate.frameName) { window.center() }
        window.setFrameAutosaveName(AppDelegate.frameName)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(web) // keys (Space, Esc) go to the page from the start
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildMenu() {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: ""); let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }; it.submenu = m; return it
        }
        func item(_ t: String, _ a: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = mods; if let target = target { i.target = target }; return i
        }
        main.addItem(sub("MyFLAC", [
            item("Giới thiệu MyFLAC", #selector(about), "", [], target: self),
            item("Kiểm tra cập nhật…", #selector(checkUpdates), "", [], target: self),
            .separator(),
            item("Ẩn MyFLAC", #selector(NSApplication.hide(_:)), "h"),
            item("Ẩn các app khác", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Hiện tất cả", #selector(NSApplication.unhideAllApplications(_:)), ""),
            .separator(),
            item("Thoát MyFLAC", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        main.addItem(sub("Sửa", [
            item("Hoàn tác", Selector(("undo:")), "z"),
            item("Làm lại", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cắt", #selector(NSText.cut(_:)), "x"),
            item("Sao chép", #selector(NSText.copy(_:)), "c"),
            item("Dán", #selector(NSText.paste(_:)), "v"),
            item("Chọn tất cả", #selector(NSText.selectAll(_:)), "a"),
        ]))
        main.addItem(sub("Xem", [
            item("Tải lại", #selector(reload), "r", target: self),
            item("Toàn màn hình", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))
        let win = sub("Cửa sổ", [
            item("Thu nhỏ", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Đóng", #selector(NSWindow.performClose(_:)), "w"),
            .separator(),
            item("MyFLAC", #selector(showWindow), "1", target: self),
        ])
        main.addItem(win)
        NSApp.mainMenu = main
        NSApp.windowsMenu = win.submenu
    }

    @objc func reload() { web.reload() }
    @objc func checkUpdates() { updater.check(manual: true) }
    @objc func about() {
        let a = NSAlert()
        a.messageText = "MyFLAC cho Mac"
        a.informativeText = "Bản app Mac \(Bundle.main.shortVersion) (build \(Bundle.main.build)).\nPhần nghe nhạc lấy thẳng từ https://soiwibu.github.io/music/ nên luôn là bản mới nhất."
        a.runModal()
    }

    // MARK: web view

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        // only the app's own page (top frame, on soiwibu.github.io/music/) may ask the app for anything
        guard m.frameInfo.isMainFrame, AppDelegate.isOurs(m.frameInfo.request.url) else { return }
        guard let d = m.body as? [String: Any], let t = d["type"] as? String else { return }
        if t == "signOut" { KeyStore.refreshToken = nil; return }
        if t == "checkUpdate" { updater.check(manual: true, fromPage: true) }
        if t == "webUpdate" { askWebUpdate(d["ver"] as? String ?? "") }
        if t == "localRefill" { localRefill() }
        if t == "localForget" { localForget() }
        if t == "sysPeq", let j = d["j"] as? String, j.utf8.count < 200_000 { sysPeq.set(j) }
        if t == "sysPeqSettings" { sysPeq.openSettings() }
        if t == "full" { full.page(d) }
        if t == "rate", let hz = (d["hz"] as? NSNumber)?.doubleValue, hz >= 8000, hz <= 768000 { dac.set(hz) }
    }

    /// a new version of the music part (the web app) is out: the person decides when (the user wants a box for every update)
    private var askingWeb = false
    func askWebUpdate(_ ver: String) {
        if askingWeb || window.attachedSheet != nil { return }
        if SELFTEST { selfTest?.note("webUpdateAsked", ver); return }
        askingWeb = true
        let a = NSAlert()
        a.messageText = "Có bản cập nhật mới cho MyFLAC"
        a.informativeText = (ver.isEmpty ? "" : "Bản \(ver). ") + "Cập nhật bây giờ? Chỉ mất vài giây, app mở lại đúng bài đang nghe."
        a.addButton(withTitle: "Cập nhật")
        a.addButton(withTitle: "Để sau")
        showWindow()
        a.beginSheetModal(for: window) { r in
            self.askingWeb = false
            if r == .alertFirstButtonReturn { self.web.evaluateJavaScript("window.__mhdWebUpdateGo && window.__mhdWebUpdateGo()", completionHandler: nil) }
        }
    }

    /// tells the page what the app's own update check found ("new" / "latest" / "busy" / "error")
    func tellPage(update state: String, name: String = "") {
        let js = "window.__mhdUpdate && window.__mhdUpdate(\(jsString(state)), \(jsString(name)))"
        web.evaluateJavaScript(js, completionHandler: nil)
    }

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = a.request.url else { decisionHandler(.cancel); return }
        if Auth.isGoogleSignIn(u) { decisionHandler(.cancel); auth.start(u); return }
        let scheme = (u.scheme ?? "").lowercased()
        if a.targetFrame == nil || a.targetFrame!.isMainFrame {
            if AppDelegate.isOurs(u) || scheme == "blob" || scheme == "data" { decisionHandler(.allow); return }
            if ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(u) }
            decisionHandler(.cancel); return
        }
        // frames inside the page: only the app itself (the page's own rules allow no frames at all)
        decisionHandler(AppDelegate.isOurs(u) || ["blob", "data", "about"].contains(scheme) ? .allow : .cancel)
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        full.reset()
        if window.styleMask.contains(.fullScreen) { topRoom(false) }
        if firstLoad { firstLoad = false; selfTest?.pageReady() }
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }

    // links that want a new window: the normal browser
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url, ["http", "https", "mailto"].contains((u.scheme ?? "").lowercased()) {
            if Auth.isGoogleSignIn(u) { auth.start(u) } else { NSWorkspace.shared.open(u) }
        }
        return nil
    }

    // MARK: "Local" library: picking songs or a whole folder

    /* What was picked is remembered (only where it sits on this Mac, as a bookmark: nothing is copied), so the page gets
       the same folders and files back by itself after it reloads (an update, ⌘R) or when the app opens again (the user,
       04/12: every update had disconnected the music folder). The page asks ("localRefill"); the app says how many it still
       finds and the page opens its folder picker, which this answers at once with them, no window: to the page it is a
       normal pick. "Bỏ danh sách Local" in the page forgets them ("localForget"). */
    static let picksKey = "localPicks"
    /// the next open panel gets these instead of showing (for 2 seconds after the page was told)
    private var refill: [URL]? = nil
    private var refillSeq = 0
    /// folders and files being read now (their bookmarks' access stays open while the app runs)
    private var opened: [URL] = []

    private func bookmark(_ u: URL) -> Data? {
        (try? u.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? u.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
    }
    func localRemember(_ urls: [URL]) {
        var all = UserDefaults.standard.array(forKey: AppDelegate.picksKey) as? [[String: Any]] ?? []
        for u in urls where u.isFileURL {
            let p = u.standardizedFileURL.path
            all.removeAll { ($0["p"] as? String) == p }
            var e: [String: Any] = ["p": p]
            if let b = bookmark(u) { e["b"] = b }
            all.append(e)
        }
        if all.count > 3000 { all = Array(all.suffix(3000)) }
        UserDefaults.standard.set(all, forKey: AppDelegate.picksKey)
    }
    /// the remembered folders and files that are still there (followed if moved or renamed)
    func localFind() -> [URL] {
        let all = UserDefaults.standard.array(forKey: AppDelegate.picksKey) as? [[String: Any]] ?? []
        var out: [URL] = [], keep: [[String: Any]] = [], changed = false
        for e in all {
            guard let p = e["p"] as? String else { changed = true; continue }
            var u: URL? = nil
            if let b = e["b"] as? Data {
                var stale = false
                for o: URL.BookmarkResolutionOptions in [[.withSecurityScope, .withoutUI], .withoutUI] where u == nil {
                    u = try? URL(resolvingBookmarkData: b, options: o, relativeTo: nil, bookmarkDataIsStale: &stale)
                }
                if let v = u, stale || v.standardizedFileURL.path != p {
                    var n: [String: Any] = ["p": v.standardizedFileURL.path]; if let nb = bookmark(v) { n["b"] = nb }
                    keep.append(n); out.append(v); changed = true; continue
                }
            } else if FileManager.default.fileExists(atPath: p) { u = URL(fileURLWithPath: p) }
            guard let v = u else { keep.append(e); continue } // gone for now (an unplugged drive?): kept for later
            keep.append(e); out.append(v)
        }
        if changed { UserDefaults.standard.set(keep, forKey: AppDelegate.picksKey) }
        for u in out where !opened.contains(u) { if u.startAccessingSecurityScopedResource() { opened.append(u) } }
        return out
    }
    func localRefill() {
        let urls = localFind()
        refillSeq += 1; let seq = refillSeq
        refill = urls.isEmpty ? nil : urls
        if SELFTEST { selfTest?.note("localRefillCount", urls.count) }
        web.evaluateJavaScript("window.__mhdLocalRefill ? window.__mhdLocalRefill(\(urls.count)) : 0") { r, _ in
            if (r as? NSNumber)?.intValue != 1 { if self.refillSeq == seq { self.refill = nil }; return }
            // the page opened its picker in that same moment: if it somehow did not, a later pick must still show the window,
            // and the page stops waiting
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard self.refillSeq == seq else { return }
                self.refill = nil
                if SELFTEST { self.selfTest?.note("localRefillNoPanel", true) }
                self.web.evaluateJavaScript("window.__mhdLocalRefillGone && window.__mhdLocalRefillGone()", completionHandler: nil)
            }
        }
    }
    func localForget() {
        UserDefaults.standard.removeObject(forKey: AppDelegate.picksKey)
        refill = nil
        for u in opened { u.stopAccessingSecurityScopedResource() }
        opened = []
    }

    func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        if let urls = refill, p.allowsDirectories {
            refill = nil; refillSeq += 1
            if SELFTEST { selfTest?.note("localRefilled", urls.map { $0.lastPathComponent }) }
            completionHandler(urls); return
        }
        // CI: a test folder stands for the person's pick (no window can be clicked there)
        if SELFTEST, let d = ENV["MYFLAC_LOCAL_DIR"], !d.isEmpty {
            let u = [URL(fileURLWithPath: d, isDirectory: true)]
            localRemember(u); completionHandler(u); return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = p.allowsDirectories
        panel.allowsMultipleSelection = p.allowsMultipleSelection
        panel.beginSheetModal(for: window) { r in
            if r == .OK { self.localRemember(panel.urls) }
            completionHandler(r == .OK ? panel.urls : nil)
        }
    }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = m; a.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = m; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Huỷ")
        a.beginSheetModal(for: window) { r in completionHandler(r == .alertFirstButtonReturn) }
    }

    /// Back from sign-in: the page gets the answer the way Google's own page would give it (#access_token=…&state=…)
    func deliverSignIn(redirect: URL, fragment: String) {
        guard var c = URLComponents(url: redirect, resolvingAgainstBaseURL: false) else { return }
        c.fragment = nil
        let target = (c.url?.absoluteString ?? AppDelegate.home.absoluteString) + "#" + fragment
        if let cur = web.url, cur.host == redirect.host, cur.path == redirect.path {
            // same page: a plain load would only change the part after #, so swap the address and load it fully
            web.evaluateJavaScript("history.replaceState(null, '', \(jsString(target))); location.reload();", completionHandler: nil)
        } else if let u = URL(string: target) {
            web.load(URLRequest(url: u))
        }
    }
}

func jsString(_ s: String) -> String {
    let d = try? JSONSerialization.data(withJSONObject: [s], options: [])
    let a = d.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
    return String(a.dropFirst().dropLast())
}

/// Where the title bar was: dragging it moves the window, a double-click does what the Mac is set to do (zoom or minimise)
final class DragStrip: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        guard let w = window else { return }
        if e.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
            case "Minimize": w.performMiniaturize(nil)
            case "None": break
            default: w.performZoom(nil)
            }
            return
        }
        w.performDrag(with: e)
    }
}
