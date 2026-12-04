import Cocoa
import CryptoKit

/// The music part comes straight from the web, so it is always the newest. This keeps the Mac app itself
/// (sign-in, window, this updater) up to date: it reads latest.json from the "mac-latest" GitHub release
/// on opening, every 6 hours and when the app comes to the front (at most every 30 minutes). A newer build is offered in a
/// box; "Cập nhật" downloads it, checks its fingerprint (sha256) and size, swaps the app in place and opens it again.
final class Updater: NSObject, URLSessionTaskDelegate {
    weak var host: AppDelegate?
    private var busy = false
    private var lastCheck = Date.distantPast
    private var timer: Timer?

    var feed: URL {
        if SELFTEST, let s = ENV["MYFLAC_UPDATE_URL"], let u = URL(string: s) { return u }
        return URL(string: "https://github.com/soiwibu/music/releases/download/mac-latest/latest.json")!
    }

    /// only GitHub's own addresses (and the CI test's local server)
    static func allowed(_ u: URL?) -> Bool {
        guard let u = u, let h = u.host?.lowercased() else { return false }
        if SELFTEST && u.scheme == "http" && (h == "127.0.0.1" || h == "localhost") { return true }
        return u.scheme == "https" && (h == "github.com" || h.hasSuffix(".githubusercontent.com"))
    }

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + (SELFTEST ? 1 : 8)) { if !SELFTEST { self.check(manual: false) } }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in self?.check(manual: false) }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, Date().timeIntervalSince(self.lastCheck) > 1800, !SELFTEST else { return }
            self.check(manual: false)
        }
    }

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    // every redirect must stay on GitHub
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Updater.allowed(q.url) ? q : nil)
    }

    struct Info { let build: Int; let version: String; let notes: String; let url: URL; let size: Int; let sha256: String }

    /// manual: the person asked (menu or the web's "Kiểm tra cập nhật"): always answer, even "already newest"
    func check(manual: Bool, fromPage: Bool = false, autoAccept: Bool = false) {
        if busy { if fromPage { host?.tellPage(update: "busy") }; return }
        busy = true; lastCheck = Date()
        session.dataTask(with: URLRequest(url: feed)) { d, resp, _ in
            DispatchQueue.main.async {
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let d = d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      let build = (j["build"] as? NSNumber)?.intValue, let us = j["url"] as? String, let url = URL(string: us), Updater.allowed(url),
                      let size = (j["size"] as? NSNumber)?.intValue, size > 0, let sha = j["sha256"] as? String, sha.count == 64 else {
                    self.busy = false
                    if fromPage { self.host?.tellPage(update: "error") }
                    if manual && !fromPage { self.say("Không kiểm tra được bản mới", "Xem lại mạng rồi thử lại nha.") }
                    return
                }
                let info = Info(build: build, version: j["version"] as? String ?? "\(build)", notes: j["notes"] as? String ?? "", url: url, size: size, sha256: sha.lowercased())
                if build <= Bundle.main.build {
                    self.busy = false
                    if fromPage { self.host?.tellPage(update: "latest") }
                    if manual && !fromPage { self.say("MyFLAC đã là bản mới nhất", "Bản app Mac \(Bundle.main.shortVersion).") }
                    return
                }
                if fromPage { self.host?.tellPage(update: "new", name: info.version) }
                if !manual && UserDefaults.standard.integer(forKey: "skipBuild") == build && !autoAccept { self.busy = false; return }
                if autoAccept { self.install(info); return }
                let a = NSAlert()
                a.messageText = "Có bản MyFLAC mới cho Mac"
                a.informativeText = "Bản \(info.version)" + (info.notes.isEmpty ? "" : "\n\n" + info.notes) + "\n\nApp sẽ tự tải, cài và mở lại (nhạc đang phát sẽ dừng một chút)."
                a.addButton(withTitle: "Cập nhật")
                a.addButton(withTitle: "Để sau")
                self.host?.showWindow()
                if a.runModal() == .alertFirstButtonReturn { self.install(info) }
                else { UserDefaults.standard.set(build, forKey: "skipBuild"); self.busy = false }
            }
        }.resume()
    }

    private func install(_ info: Info) {
        let here = Bundle.main.bundleURL
        // macOS runs an app straight from a download or the .dmg from a locked, temporary place: it can't replace itself there
        if here.path.contains("/AppTranslocation/") || here.path.hasPrefix("/Volumes/") || !FileManager.default.isWritableFile(atPath: here.deletingLastPathComponent().path) {
            busy = false
            say("Chưa tự cập nhật được", "Kéo MyFLAC vào thư mục Applications (Ứng dụng) rồi mở lại từ đó, lần sau app sẽ tự cập nhật được.\nBây giờ trang tải bản mới sẽ mở ra.")
            NSWorkspace.shared.open(URL(string: "https://github.com/soiwibu/music/releases/tag/mac-latest")!)
            return
        }
        session.downloadTask(with: info.url) { tmp, resp, err in
            var problem: String? = nil
            var newApp: URL? = nil
            var work: URL? = nil
            do {
                guard let tmp = tmp, (resp as? HTTPURLResponse)?.statusCode == 200, Updater.allowed(resp?.url) else { throw NSError(domain: "dl", code: 1) }
                let data = try Data(contentsOf: tmp, options: .mappedIfSafe)
                guard data.count == info.size else { throw NSError(domain: "size", code: 2) }
                let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard sum == info.sha256 else { throw NSError(domain: "sha", code: 3) }
                // unpacked next to the app (same disk), so the swap is a simple rename
                let dir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: here, create: true)
                work = dir
                let zip = dir.appendingPathComponent("MyFLAC.zip")
                try data.write(to: zip)
                try Updater.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
                let app = dir.appendingPathComponent("MyFLAC.app")
                guard let b = Bundle(url: app), b.bundleIdentifier == Bundle.main.bundleIdentifier, b.build == info.build else { throw NSError(domain: "bundle", code: 4) }
                _ = try? Updater.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
                newApp = app
            } catch let e as NSError { problem = "\(e.domain) \(e.code)"; _ = err }
            DispatchQueue.main.async {
                guard let app = newApp, problem == nil else {
                    self.busy = false
                    if let w = work { try? FileManager.default.removeItem(at: w) }
                    NSLog("MyFLAC update failed: %@", problem ?? "?")
                    self.say("Cập nhật không được", "Tải bản mới bị lỗi (\(problem ?? "?")). App sẽ thử lại lần sau.")
                    return
                }
                do {
                    _ = try FileManager.default.replaceItemAt(here, withItemAt: app)
                } catch {
                    self.busy = false
                    self.say("Cập nhật không được", "Không thay được app cũ: \(error.localizedDescription)")
                    return
                }
                if let w = work { try? FileManager.default.removeItem(at: w) }
                NSLog("MyFLAC updated to build %d, opening again", info.build)
                self.host?.selfTest?.note("updated", "\(info.build)")
                self.host?.selfTest?.flush()
                // open the new app a moment after this one has quit
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", here.path]
                try? p.run()
                NSApp.terminate(nil)
            }
        }.resume()
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw NSError(domain: (tool as NSString).lastPathComponent, code: Int(p.terminationStatus)) }
        return p.terminationStatus
    }

    private func say(_ title: String, _ text: String) {
        if SELFTEST { NSLog("MyFLAC: %@ / %@", title, text); host?.selfTest?.note("updaterSaid", title); return }
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }
}
