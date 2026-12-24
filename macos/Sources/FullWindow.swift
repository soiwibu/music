import Cocoa
import WebKit

/// The app's window. In the full screen player it covers the whole screen, which macOS doesn't let a normal window do.
final class MainWindow: NSWindow {
    weak var full: FullWindow?
    private var covers: Bool { full?.on == true }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { covers ? r : super.constrainFrameRect(r, to: s) }
    /// ⌃⌘F while the player covers the screen: back to the window
    override func toggleFullScreen(_ s: Any?) { if covers { full?.askLeave() } else { super.toggleFullScreen(s) } }
}

/* Full screen player without macOS's own full screen animation (the user, 24/12: waiting for it took too long). The window
   covers the screen at once, see-through; a picture of the window as it was stays behind it, so nothing seems to happen,
   and the page lets the player grow out of its place to the whole screen (npNative in index.html). Leaving is the same
   backwards. The page and the app take turns:
     page "in"      -> picture up, window over the whole screen  -> page draws the player where it was -> "shown" -> flies -> "landed"
     page "out"     -> picture back behind the window            -> page flies home                    -> "shrink"
     (small again)  -> page shows the normal window's contents   -> "shown" -> the picture fades away
     page "cancel"  -> the page waited too long for an answer: the normal window at once */
final class FullWindow {
    unowned let app: AppDelegate
    private(set) var on = false
    private var small = NSRect.zero
    private var photo: NSWindow?
    private var turn = 0
    private var ask = 0 // (what the page asked for last: a picture that comes after a "cancel" is not used)
    private var win: MainWindow { app.window }
    private let normalStyle: NSWindow.StyleMask
    /// over the menu bar and the Dock
    private static let top = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)

    init(_ app: AppDelegate) {
        self.app = app
        normalStyle = app.window.styleMask
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.on, let s = self.win.screen ?? NSScreen.main else { return }
            self.win.setFrame(s.frame, display: true)
        }
    }

    func page(_ d: [String: Any]) {
        switch d["step"] as? String {
        case "in": enter(pageHeight: num(d["h"]))
        case "shown": shown()
        case "landed": landed()
        case "out": leave()
        case "cancel": ask += 1; reset(); if !win.styleMask.contains(.fullScreen) { app.topRoom(true) }
        case "shrink": shrink(NSRect(x: num(d["x"]), y: num(d["y"]), width: num(d["w"]), height: num(d["h"])))
        default: break
        }
    }
    private func num(_ v: Any?) -> CGFloat { CGFloat((v as? NSNumber)?.doubleValue ?? 0) }
    private func tell(_ step: String, _ n: CGFloat...) {
        app.web.evaluateJavaScript("window.__mhdFull && window.__mhdFull('\(step)'\(n.map { ", \(Double($0))" }.joined()))", completionHandler: nil)
    }
    func askLeave() { app.web.evaluateJavaScript("window.__mhdEsc && window.__mhdEsc()", completionHandler: nil) }

    private func enter(pageHeight h: CGFloat) {
        // already in macOS's full screen (the green button): the window stays as it is
        guard !on, !win.styleMask.contains(.fullScreen), let s = win.screen else { tell("in", 0, 0, -1); return }
        ask += 1; let a = ask
        app.web.takeSnapshot(with: nil) { img, _ in
            guard !self.on, self.ask == a else { return }
            self.small = self.win.frame
            let top = max(0, self.app.web.frame.height - h) // (room macOS may keep above the page for the title bar)
            self.putPhoto(img)
            self.on = true
            self.win.setFrameAutosaveName("") // the place to come back to stays the remembered one
            self.win.alphaValue = 0
            self.win.styleMask = [.borderless, .fullSizeContentView]
            self.win.level = FullWindow.top
            self.seeThrough(true)
            self.win.hasShadow = false
            self.app.strip.isHidden = true
            NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
            self.win.setFrame(s.frame, display: true)
            self.win.makeKeyAndOrderFront(nil); self.win.makeFirstResponder(self.app.web)
            self.photo?.order(.above, relativeTo: self.win.windowNumber)
            var notch: CGFloat = 0
            if #available(macOS 12.0, *) { notch = s.safeAreaInsets.top }
            self.tell("in", self.small.minX - s.frame.minX, s.frame.maxY - self.small.maxY + top, notch, s.frame.width, s.frame.height)
            self.showAnyway()
        }
    }

    /// the page has drawn itself at the window's new size
    private func shown() {
        turn += 1
        win.alphaValue = 1
        guard let p = photo else { return }
        if on { p.order(.below, relativeTo: win.windowNumber); return }
        photo = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.16; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
    }
    private func showAnyway() { // (a page that does not answer must not leave the window unseen)
        turn += 1; let t = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if self.turn == t { self.shown() } }
    }

    private func landed() {
        guard on else { return }
        photo?.orderOut(nil)
        seeThrough(false)
        win.level = .normal
    }

    private func leave() {
        guard on else { tell("out"); return }
        win.level = FullWindow.top
        seeThrough(true)
        photo?.alphaValue = 1
        photo?.order(.below, relativeTo: win.windowNumber)
        tell("out")
    }

    private func shrink(_ r: NSRect) {
        guard on else { return }
        // the picture gets the player as it looks now (another song, another cover), then takes over while the window changes
        let c = WKSnapshotConfiguration(); c.rect = r
        app.web.takeSnapshot(with: c) { img, _ in
            guard self.on else { return }
            if let img = img, let p = self.photo, let s = self.win.screen, let box = p.contentView {
                let v = NSImageView(frame: p.convertFromScreen(NSRect(x: s.frame.minX + r.minX, y: s.frame.maxY - r.maxY, width: r.width, height: r.height)))
                v.imageScaling = .scaleAxesIndependently; v.image = img
                box.addSubview(v); box.displayIfNeeded()
            }
            self.photo?.order(.above, relativeTo: self.win.windowNumber)
            self.win.alphaValue = 0
            self.normal()
            self.tell("back", self.app.web.frame.width, self.app.web.frame.height, self.app.barH)
            self.showAnyway()
        }
    }

    /// the page was loaded again while the player covered the screen: a normal window at once
    func reset() {
        guard on else { return }
        normal(); shown()
    }

    private func normal() {
        on = false
        NSApp.presentationOptions = []
        win.level = .normal
        win.styleMask = normalStyle
        win.title = "MyFLAC"; win.titleVisibility = .hidden; win.titlebarAppearsTransparent = true
        seeThrough(false)
        win.hasShadow = true
        app.strip.isHidden = false
        win.setFrame(small, display: true)
        win.setFrameAutosaveName(AppDelegate.frameName)
        win.makeFirstResponder(app.web)
    }

    private func seeThrough(_ yes: Bool) {
        win.isOpaque = !yes
        win.backgroundColor = yes ? .clear : .windowBackgroundColor
    }

    private func putPhoto(_ img: NSImage?) {
        photo?.orderOut(nil)
        let p = NSWindow(contentRect: small, styleMask: [.borderless], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false; p.ignoresMouseEvents = true; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = FullWindow.top
        let box = NSView(frame: NSRect(origin: .zero, size: small.size))
        box.wantsLayer = true; box.layer?.cornerRadius = 10; box.layer?.masksToBounds = true
        let v = NSImageView(frame: box.bounds); v.imageScaling = .scaleAxesIndependently; v.image = img
        box.addSubview(v)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { // (the page's picture has no window buttons)
            guard let b = win.standardWindowButton(kind), let rep = b.bitmapImageRepForCachingDisplay(in: b.bounds) else { continue }
            b.cacheDisplay(in: b.bounds, to: rep)
            let i = NSImageView(frame: b.convert(b.bounds, to: nil)); i.image = NSImage(size: b.bounds.size); i.image?.addRepresentation(rep)
            box.addSubview(i)
        }
        p.contentView = box; p.displayIfNeeded(); p.orderFront(nil)
        photo = p
    }
}
