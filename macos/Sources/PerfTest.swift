import Cocoa
import Darwin

/// CI only (MYFLAC_SCENARIO=perf): how heavy the Mac app is. Measures, on the CI Mac:
/// - opening: from the moment the process started to the page loaded, and to the first song list on screen
/// - CPU time used (all of MyFLAC: the app itself and WebKit's helper processes, plus coreaudiod) and memory, over
///   15 s each: nothing playing with the window open; a song playing (window open, then closed); a song playing with
///   the whole-Mac PEQ on; paused with the window closed.
/// MYFLAC_PERF_SHORT=1: only the opening and the first quiet part (the second opening, with everything already kept).
final class PerfTest {
    unowned let t: SelfTest
    var app: AppDelegate { t.app }
    private var res: [String: Any] = [:]
    private var phases: [[String: Any]] = []
    private let short = ENV["MYFLAC_PERF_SHORT"] == "1"

    init(_ t: SelfTest) { self.t = t }

    /// when this process started (the kernel's own clock, so it includes everything before main())
    static func startedAt() -> Date {
        var kp = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return Date() }
        let tv = kp.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }

    /// CPU seconds so far and memory (MB) of MyFLAC's processes: [name: (cpu, mb)]
    static func usage() -> [String: [String: Double]] {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-A", "-o", "pid=,time=,rss=,comm="]
        p.standardOutput = pipe
        do { try p.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        var out: [String: [String: Double]] = [:]
        let me = getpid()
        for line in (String(data: data, encoding: .utf8) ?? "").split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard f.count == 4, let pid = Int32(f[0]), let rss = Double(f[2]) else { continue }
            let comm = String(f[3])
            let name: String
            if pid == me { name = "app" }
            else if comm.contains("com.apple.WebKit.WebContent") { name = "web" }
            else if comm.contains("com.apple.WebKit.GPU") { name = "gpu" }
            else if comm.contains("com.apple.WebKit.Networking") { name = "net" }
            else if comm.hasSuffix("/coreaudiod") || comm == "coreaudiod" { name = "coreaudiod" }
            else { continue }
            // "M:SS.ss" or "H:MM:SS.ss"
            let parts = f[1].split(separator: ":").compactMap { Double($0) }
            let cpu = parts.reduce(0) { $0 * 60 + $1 }
            var e = out[name] ?? ["cpu": 0, "mb": 0, "n": 0]
            e["cpu"]! += cpu; e["mb"]! += rss / 1024; e["n"]! += 1
            out[name] = e
        }
        return out
    }

    func pageLoaded() { res["loadedMs"] = Date().timeIntervalSince(PerfTest.startedAt()) * 1000 }

    func run() {
        let t0 = PerfTest.startedAt()
        // the first song row on screen
        func look(_ k: Int) {
            t.js("return document.querySelectorAll('.row').length") { v in
                let n = (v as? NSNumber)?.intValue ?? 0
                if n > 0 || k > 300 {
                    self.res["rowsMs"] = Date().timeIntervalSince(t0) * 1000; self.res["rows"] = n
                    self.t.after(3) { self.phasesRun() }
                } else { self.t.after(0.05) { look(k + 1) } }
            }
        }
        look(0)
    }

    private func phase(_ name: String, _ secs: Double, _ done: @escaping () -> Void) {
        let a = PerfTest.usage(), t0 = Date()
        t.after(secs) {
            let b = PerfTest.usage(), dt = Date().timeIntervalSince(t0)
            var per: [String: Any] = [:], total = 0.0, mb = 0.0
            for (k, e) in b {
                let c = max(0, (e["cpu"] ?? 0) - (a[k]?["cpu"] ?? 0))
                per[k] = ["cpuPct": c / dt * 100, "mb": e["mb"] ?? 0]
                if k != "coreaudiod" { total += c; mb += e["mb"] ?? 0 }
            }
            self.phases.append(["name": name, "secs": dt, "cpuPct": total / dt * 100, "mb": mb, "per": per])
            done()
        }
    }

    private func phasesRun() {
        phase("idle, window open", 15) {
            if self.short { self.finish(); return }
            self.t.js("document.querySelectorAll('.row')[0].click(); return 1") { _ in
                self.t.after(4) {
                    self.phase("playing, window open", 15) {
                        self.app.window.orderOut(nil)
                        self.t.after(2) {
                            self.phase("playing, window closed", 15) { self.withPeq() }
                        }
                    }
                }
            }
        }
    }

    private func withPeq() {
        guard #available(macOS 14.2, *), AudioCapturePerm.state() == "granted" else { res["peq"] = "no permission here"; paused(); return }
        app.sysPeq.set(#"{"on":true,"mode":"global","preamp":-6,"bands":[{"type":"lowshelf","f":120,"g":6,"q":0.71},{"type":"peaking","f":1000,"g":10,"q":1},{"type":"peaking","f":3000,"g":-8,"q":3},{"type":"highshelf","f":8000,"g":4,"q":0.71},{"type":"peaking","f":250,"g":-4,"q":1.4},{"type":"peaking","f":6000,"g":-3,"q":2}]}"#)
        t.after(3) {
            self.res["peq"] = self.app.sysPeq.status
            self.phase("playing, window closed, whole-Mac PEQ on", 15) {
                self.app.sysPeq.set(#"{"on":false}"#)
                self.t.after(1) { self.paused() }
            }
        }
    }

    private func paused() {
        t.js("const a = document.querySelector('.js-play'); if (a) a.click(); return 1") { _ in
            self.t.after(3) {
                self.t.js("return [...document.querySelectorAll('audio')].map(a => a.paused)") { v in
                    self.res["pausedAudio"] = v ?? "nil"
                    self.phase("paused, window closed", 15) { self.finish() }
                }
            }
        }
    }

    private func finish() {
        res["phases"] = phases
        t.note("perf", res)
        t.flush()
        NSApp.terminate(nil)
    }
}
