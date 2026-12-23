// a bare window with Apple's web view (Mac and iPhone), so the page can play without a finger
import WebKit
func web() -> WKWebView {
    let c = WKWebViewConfiguration()
    c.mediaTypesRequiringUserActionForPlayback = []
    #if os(iOS)
    c.allowsInlineMediaPlayback = true
    c.limitsNavigationsToAppBoundDomains = true
    #endif
    let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: c)
    #if !os(iOS)
    w.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"
    #endif
    w.load(URLRequest(url: URL(string: "http://localhost:8080/lab.html")!))
    return w
}
#if os(iOS)
import UIKit
@main class A: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let w = UIWindow(frame: UIScreen.main.bounds), v = UIViewController(); v.view = web(); w.rootViewController = v; w.makeKeyAndVisible(); window = w
        return true
    }
}
#else
import AppKit
@main class A: NSObject, NSApplicationDelegate {
    var win: NSWindow!
    static func main() { let d = A(); NSApplication.shared.delegate = d; NSApplication.shared.setActivationPolicy(.regular); withExtendedLifetime(d) { NSApplication.shared.run() } }
    func applicationDidFinishLaunching(_ n: Notification) {
        win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        win.contentView = web(); win.makeKeyAndOrderFront(nil); NSApplication.shared.activate(ignoringOtherApps: true)
    }
}
#endif
