import Cocoa
import AuthenticationServices
import CryptoKit

/// Google does not allow its sign-in page inside an app's own web view. So when the web app goes to Google's page
/// (accounts.google.com/o/oauth2/v2/auth), the Mac app signs in through the system's sign-in window instead
/// (ASWebAuthenticationSession, which shares Safari's Google login), keeps Google's long-lasting "refresh" key, and hands
/// the page a fresh 1-hour pass in the same form Google's page would: #access_token=…&state=…  With that key, the hourly
/// renewals the page asks for (prompt=none) are answered at once, with no window and no trip to Google's page.
final class Auth: NSObject, ASWebAuthenticationPresentationContextProviding {
    weak var host: AppDelegate?
    static let scope = "https://www.googleapis.com/auth/drive.readonly"
    static let full = "https://www.googleapis.com/auth/drive"
    /// the Google permissions the page may ask for (anything else in its request is left out)
    static let allowed: Set<String> = [scope, full, "openid", "email", "profile",
                                        "https://www.googleapis.com/auth/userinfo.email", "https://www.googleapis.com/auth/userinfo.profile"]

    /// What to do with a sign-in request from the page. `wanted`: the permissions it asks for; `granted`: what the kept key
    /// already has (nil: no key). Asking for more than the key has (the full Drive permission, to write a song's heart into
    /// its file) needs the sign-in window once; a quiet renewal never opens it and gets a pass with what the key has.
    enum Plan: String { case refresh, window, loginRequired = "login_required" }
    static func plan(wanted: Set<String>, granted: Set<String>?, quiet: Bool) -> Plan {
        guard let g = granted else { return quiet ? .loginRequired : .window }
        let more = !wanted.subtracting(g).subtracting(g.contains(full) ? [scope] : []).isEmpty
        return more && !quiet ? .window : .refresh
    }
    /// The permissions the sign-in window asks for: what the page wants plus what the kept key has. Full Drive permission
    /// includes the read-only one, so it goes alone: asked for two, Google shows a box to tick for each, and Continue without
    /// ticking came back without the right to change files.
    static func asking(wanted: Set<String>, granted: Set<String>?) -> Set<String> {
        let all = wanted.union(granted ?? [])
        return all.contains(full) ? all.subtracting([scope]) : all
    }
    static func scopes(_ s: String?) -> Set<String> { Set((s ?? "").split(separator: " ").map(String.init)) }
    private var running = false, startedAt = Date.distantPast
    private var state = "", redirect = AppDelegate.home
    private var session: ASWebAuthenticationSession?
    /// last answer given to the page (the CI test reads it)
    private(set) var lastFragment = ""

    var clientId: String {
        if SELFTEST, let c = ENV["MYFLAC_CLIENT_ID"], !c.isEmpty { return c }
        return (Bundle.main.object(forInfoDictionaryKey: "MyFLACGoogleClientID") as? String ?? "").trimmingCharacters(in: .whitespaces)
    }
    /// "123-abc.apps.googleusercontent.com" -> "com.googleusercontent.apps.123-abc" (the address Google sends the app back to)
    var scheme: String { "com.googleusercontent.apps." + clientId.replacingOccurrences(of: ".apps.googleusercontent.com", with: "") }
    var appRedirect: String { scheme + ":/oauth2redirect" }
    var tokenURL: URL {
        if SELFTEST, let s = ENV["MYFLAC_TOKEN_URL"], let u = URL(string: s) { return u }
        return URL(string: "https://oauth2.googleapis.com/token")!
    }

    static func isGoogleSignIn(_ u: URL) -> Bool { u.scheme == "https" && u.host == "accounts.google.com" && u.path.hasPrefix("/o/oauth2") }

    func start(_ u: URL) {
        if running && Date().timeIntervalSince(startedAt) < 120 { return }
        let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func p(_ n: String) -> String? { q.first(where: { $0.name == n })?.value }
        guard let r = p("redirect_uri").flatMap(URL.init(string:)), AppDelegate.isOurs(r) else { return }
        state = p("state") ?? ""; redirect = r
        let quiet = p("prompt") == "none", hint = p("login_hint")
        var wanted = Auth.scopes(p("scope")).intersection(Auth.allowed)
        if wanted.isEmpty { wanted = [Auth.scope] }
        running = true; startedAt = Date()
        if !clientId.hasSuffix(".apps.googleusercontent.com") { finish(error: "mac_client"); return }
        let rt = KeyStore.refreshToken, granted = rt == nil ? nil : KeyStore.grantedScopes
        let ask = Auth.asking(wanted: wanted, granted: granted)
        switch Auth.plan(wanted: wanted, granted: granted, quiet: quiet) {
        case .loginRequired: finish(error: "login_required")
        case .window: interactive(hint, ask, more: rt != nil)
        case .refresh:
            refresh(rt!) { ok in
                if ok { return }
                if quiet { self.finish(error: "login_required") } else { self.interactive(hint, ask, more: false) }
            }
        }
    }

    // MARK: the sign-in window (once; after that the refresh key does the work)

    private func interactive(_ hint: String?, _ scopes: Set<String>, more: Bool) {
        let verifier = randomString(48)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let st = randomString(16)
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var items = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: appRedirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.sorted().joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: st),
        ]
        if let h = hint, h.contains("@") { items.append(URLQueryItem(name: "login_hint", value: h)) }
        // more permission on top of a kept key: Google then always hands back a new key that carries all of it
        if more { items.append(URLQueryItem(name: "prompt", value: "consent")) }
        c.queryItems = items
        let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: scheme) { [weak self] url, err in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.session = nil
                if let err = err {
                    let cancelled = (err as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    self.finish(error: cancelled ? "access_denied" : "mac_session"); return
                }
                let q = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                func p(_ n: String) -> String? { q.first(where: { $0.name == n })?.value }
                if p("state") != st { self.finish(error: "state"); return }
                if let e = p("error") { self.finish(error: e); return }
                guard let code = p("code") else { self.finish(error: "token"); return }
                self.exchange(code: code, verifier: verifier)
            }
        }
        s.presentationContextProvider = self
        s.prefersEphemeralWebBrowserSession = false // use the Google account already signed in to Safari
        session = s
        if !s.start() { session = nil; finish(error: "mac_session") }
    }

    func presentationAnchor(for s: ASWebAuthenticationSession) -> ASPresentationAnchor {
        host?.showWindow()
        return host?.window ?? NSWindow()
    }

    private func exchange(code: String, verifier: String) {
        post(["code": code, "client_id": clientId, "redirect_uri": appRedirect, "grant_type": "authorization_code", "code_verifier": verifier]) { j, _ in
            guard let j = j else { self.finish(error: "network"); return }
            if let rt = j["refresh_token"] as? String, !rt.isEmpty { KeyStore.save(rt, scope: j["scope"] as? String) }
            self.got(j)
        }
    }

    /// a new 1-hour pass from the refresh key; done(false) when Google no longer accepts the key
    private func refresh(_ rt: String, done: @escaping (Bool) -> Void) {
        post(["client_id": clientId, "refresh_token": rt, "grant_type": "refresh_token"]) { j, status in
            if let j = j, j["access_token"] != nil {
                if let sc = j["scope"] as? String, !sc.isEmpty { KeyStore.save(rt, scope: sc) } // (what the key carries now)
                self.got(j); done(true); return
            }
            if status == 400 || status == 401 { KeyStore.refreshToken = nil } // revoked, expired or signed out
            if status == 0 { self.finish(error: "network"); done(true); return } // no network: say so, don't open a window
            done(false)
        }
    }

    private func got(_ j: [String: Any]) {
        guard let tok = j["access_token"] as? String, !tok.isEmpty else { finish(error: "token"); return }
        let scope = (j["scope"] as? String) ?? Auth.scope
        if Auth.scopes(scope).isDisjoint(with: [Auth.scope, Auth.full]) { finish(error: "scope"); return }
        let secs = max(60, min(3600, (j["expires_in"] as? NSNumber)?.intValue ?? 3599))
        finish(token: tok, seconds: secs, scope: scope)
    }

    private func finish(token: String? = nil, seconds: Int = 0, scope: String = "", error: String? = nil) {
        guard running else { return }
        running = false
        var f: String
        if let t = token { f = "access_token=\(enc(t))&token_type=Bearer&expires_in=\(seconds)&scope=\(enc(scope))" }
        else { f = "error=\(enc(error ?? "unknown"))" }
        f += "&state=\(enc(state))"
        lastFragment = token != nil ? "access_token=…&expires_in=\(seconds)" : "error=\(error ?? "")"
        NSLog("MyFLAC sign-in: %@", lastFragment)
        host?.deliverSignIn(redirect: redirect, fragment: f)
    }

    private func post(_ form: [String: String], done: @escaping ([String: Any]?, Int) -> Void) {
        var r = URLRequest(url: tokenURL, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = form.map { "\($0.key)=\(enc($0.value))" }.joined(separator: "&").data(using: .utf8)
        URLSession.shared.dataTask(with: r) { d, resp, _ in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async { done(status == 200 ? j : nil, status) }
        }.resume()
    }
}

/// Google's refresh key, kept in a file only this Mac user can read (~/Library/Application Support/MyFLAC/google.json).
/// (Not the Keychain: an app without a paid Apple signature would make macOS ask for the password after every update.)
enum KeyStore {
    static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MyFLAC", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent(SELFTEST ? "google-test.json" : "google.json")
    }
    private static var kept: [String: Any]? {
        guard let d = try? Data(contentsOf: file) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }
    static var refreshToken: String? {
        get { kept?["refresh_token"] as? String }
        set { if let v = newValue { save(v, scope: nil) } else { try? FileManager.default.removeItem(at: file) } }
    }
    /// the Google permissions the kept key carries (a key kept before 12/2026 has only the read-only one, all it ever asked)
    static var grantedScopes: Set<String> {
        let s = Auth.scopes(kept?["scope"] as? String)
        return s.isEmpty ? [Auth.scope] : s
    }
    static func save(_ rt: String, scope: String?) {
        var o: [String: Any] = ["refresh_token": rt]
        if let sc = scope, !sc.isEmpty { o["scope"] = sc }
        else if let old = kept, old["refresh_token"] as? String == rt, let sc = old["scope"] { o["scope"] = sc } // same key: keep what it had
        if let d = try? JSONSerialization.data(withJSONObject: o) {
            FileManager.default.createFile(atPath: file.path, contents: d, attributes: [.posixPermissions: 0o600])
        }
    }
}

func enc(_ s: String) -> String {
    var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
    return s.addingPercentEncoding(withAllowedCharacters: ok) ?? ""
}

func randomString(_ n: Int) -> String {
    var b = [UInt8](repeating: 0, count: n)
    _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
    return Data(b).base64URL
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
