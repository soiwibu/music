import Cocoa
import CoreAudio

/* CI only (MYFLAC_SCENARIO=syspeq): checks the whole-Mac PEQ and writes what it found into the self-test JSON; the numbers
   are judged by macos/ci/check_syspeq.py against the page's own math (index.html bqCoef / bandCoef, run in node).
   1. math: the filter numbers for ~500 bands (every type, odd Qs, bands that must pass through) and the sound of the real
      filter engine at many frequencies and 3 sample rates; a profile switch and slider moves without clicks.
   2. the switch in the page (both places), the page's test profile reaching the app.
   3. live, when macOS allows it here: tones played by another app (afplay) go through the tap and the filters and come out
      with the profile's curve (measured by a second tap on what MyFLAC plays); a tone from the page itself (WebKit plays it
      from its own process) too; the output switching sample rate; the permission taken away (nothing taken, no silence);
      the switch turned off (the sound comes back untouched). */
final class SysPeqTest {
    unowned let t: SelfTest
    var app: AppDelegate { t.app }
    init(_ t: SelfTest) { self.t = t }

    static let ciPre = -5.0
    static let ciBands: [PeqBand] = [
        PeqBand(type: "lowshelf", f: 120, g: 6, q: 0.71, off: false),
        PeqBand(type: "peaking", f: 1000, g: 10, q: 1.0, off: false),
        PeqBand(type: "peaking", f: 3000, g: -8, q: 3.0, off: false),
        PeqBand(type: "highshelf", f: 8000, g: -6, q: 0.71, off: false),
        PeqBand(type: "peaking", f: 500, g: 3, q: 2, off: true),      // switched off: passes
        PeqBand(type: "lowpass", f: 30000, g: 0, q: 0.71, off: false), // above half the rate at 44.1/48k: passes there
    ]
    static var ciCfg: PeqConfig { PeqConfig(on: true, preamp: ciPre, bands: ciBands) }
    static let liveFreqs: [Double] = [50, 250, 1000, 2000, 3000, 6000, 12000]

    private var steps: [(@escaping () -> Void) -> Void] = []
    private var res: [String: Any] = [:]
    private func note(_ k: String, _ v: Any) { res[k] = Self.clean(v); t.note("sp", res); t.flush() }
    /// (JSON has no NaN or infinity: written as text)
    static func clean(_ v: Any) -> Any {
        if let d = v as? Double { return d.isFinite ? d : String(d) }
        if let a = v as? [Any] { return a.map(clean) }
        if let o = v as? [String: Any] { return o.mapValues(clean) }
        return v
    }

    func run() {
        let perm = AudioCapturePerm.state()
        var env: [String: Any] = ["os": ProcessInfo.processInfo.operatingSystemVersionString, "perm": perm]
        if let d = DacRate.outputDevice() {
            env["device"] = DacRate.name(d); env["rate"] = DacRate.nominal(d)
            env["rates"] = DacRate.available(d).map { [$0.mMinimum, $0.mMaximum] }
            env["devIn"] = CA.streams(d, input: true); env["devOut"] = CA.streams(d, input: false)
        }
        var live = false
        if #available(macOS 14.2, *) {
            env["processes"] = CA.objects(CA.system, kAudioHardwarePropertyProcessObjectList).map { id -> [String: Any] in
                ["id": id, "pid": CA.get(id, kAudioProcessPropertyPID, kAudioObjectPropertyScopeGlobal, pid_t(0)) ?? -1,
                 "bundle": CA.string(id, kAudioProcessPropertyBundleID) ?? "",
                 "out": (CA.get(id, kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0) != 0]
            }
            env["own"] = TapIO.ownProcess(); env["pid"] = getpid()
            live = (perm == "granted" || perm == "nospi") && DacRate.outputDevice() != nil
        }
        env["live"] = live
        note("env", env)
        steps.append { done in self.offline(); done() }
        steps.append { done in self.volGuard(); done() }
        steps.append { done in self.guardSwitch(done) }
        steps.append { done in self.pageBoxes(done) }
        if live, #available(macOS 14.2, *) {
            steps.append { done in self.tones(global: true, key: "base", Self.liveFreqs, done) }
            steps.append { done in self.webTone(global: true, key: "baseWeb", done) }
        }
        steps.append { done in self.enableFromPage(done) }
        if live, #available(macOS 14.2, *) {
            steps.append { done in self.tones(global: false, key: "on", Self.liveFreqs, done) }
            steps.append { done in self.webTone(global: false, key: "onWeb", done) }
            steps.append { done in self.rateChange(done) }
            steps.append { done in self.tones(global: false, key: "onRate", [1000, 6000], done) }
        }
        steps.append { done in self.denied(done) }
        steps.append { done in self.offFromPage(done) }
        if live, #available(macOS 14.2, *) {
            // (switched off, the tone must come back at the level it had before: also measured again with a new meter
            // when it is off by more than the check allows, since the meter's own resampling at another rate can wobble)
            steps.append { done in self.tones(global: true, key: "offAgain", [1000], expect: self.baseLevel(1000), done) }
        }
        next(0)
    }

    private func next(_ i: Int) {
        guard i < steps.count else { finish(); return }
        let step = steps[i]
        step { DispatchQueue.main.async { self.next(i + 1) } }
    }

    private func finish() {
        app.sysPeq.set("{\"on\":false}")
        // the system's tap list lags a moment after the last meter tap is destroyed: look again for up to 3 s
        if #available(macOS 14.2, *) {
            func look(_ k: Int) {
                let n = CA.objects(CA.system, kAudioHardwarePropertyTapList).count
                if n == 0 || k >= 10 { note("tapsLeft", n); finish2() } else { t.after(0.3) { look(k + 1) } }
            }
            look(0)
        } else { finish2() }
    }

    private func finish2() {
        note("log", app.sysPeq.log)
        note("resets", app.sysPeq.engineResets)
        if let r = res["origRate"] as? Double, r > 0 { _ = DacRate.apply(r) }
        t.flush()
        NSApp.terminate(nil)
    }

    // MARK: 1. math

    /// the level of a tone at f in some samples (Hann window), in dB
    static func level(_ x: [Float], _ f: Double, _ fs: Double) -> Double {
        let n = x.count
        guard n > 64, fs > 0 else { return -200 }
        var re = 0.0, im = 0.0, ws = 0.0
        let w0 = 2 * Double.pi * f / fs
        for i in 0..<n {
            let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1))
            re += w * Double(x[i]) * cos(w0 * Double(i)); im -= w * Double(x[i]) * sin(w0 * Double(i)); ws += w
        }
        let a = 2 * sqrt(re * re + im * im) / ws
        return a > 0 ? 20 * log10(a) : -200
    }

    /// No loud jump in the ears (OutputGuard.swift): which outputs count as worn, the PEQ's slow rise on a new output,
    /// and (where this Mac's output has a volume macOS can set) lowering it to the cap and leaving a lower one alone.
    private func volGuard() {
        typealias K = OutputGuard.Kind
        let cases: [(UInt32, UInt32?, String, K)] = [
            (kAudioDeviceTransportTypeBluetooth, nil, "AirPods Pro", .ears),
            (kAudioDeviceTransportTypeBluetoothLE, nil, "Galaxy Buds", .ears),
            (kAudioDeviceTransportTypeBluetooth, nil, "JBL Flip Speaker", .speakers),
            (kAudioDeviceTransportTypeUSB, nil, "FiiO K7", .ears),
            (kAudioDeviceTransportTypeBuiltIn, 0x6864_706E, "Built-in Output", .ears),
            (kAudioDeviceTransportTypeBuiltIn, 0x6973_706B, "Built-in Output", .speakers),
            (kAudioDeviceTransportTypeBuiltIn, nil, "External Headphones", .ears),
            (kAudioDeviceTransportTypeBuiltIn, nil, "MacBook Pro Speakers", .speakers),
            (kAudioDeviceTransportTypeHDMI, nil, "LG TV", .speakers),
            (kAudioDeviceTransportTypeAirPlay, nil, "Living room", .speakers),
            (kAudioDeviceTransportTypeVirtual, nil, "Apple Virtual Sound Device", .speakers),
        ]
        note("guardKinds", cases.map { c in [c.2, OutputGuard.kind(transport: c.0, dataSource: c.1, name: c.2).rawValue, c.3.rawValue] })
        // the slow rise: a steady tone through an engine made for a new output
        let fs = 48000.0, eng = PeqEngine(fs: fs, rampIn: 1.5)
        eng.post([], preampDB: 0, fade: false)
        let total = Int(fs * 2.0), blk = 512
        var x = [Float](repeating: 0, count: blk * 2), y = [Float](repeating: 0, count: blk * 2), out: [Float] = []
        var i = 0
        while i < total {
            let n = min(blk, total - i)
            for j in 0..<n { let v = Float(0.25 * sin(2 * Double.pi * 1000 * Double(i + j) / fs)); x[2 * j] = v; x[2 * j + 1] = v }
            x.withUnsafeBufferPointer { xp in y.withUnsafeMutableBufferPointer { yp in
                eng.render(n, xp.baseAddress!, 2, xp.baseAddress! + 1, 2, yp.baseAddress!, 2, yp.baseAddress! + 1, 2)
            } }
            for j in 0..<n { out.append(y[2 * j]) }
            i += n
        }
        func at(_ t: Double) -> Double { // level (dB vs the tone) over 20 ms around t
            let a = max(0, Int((t - 0.01) * fs)), b = min(out.count, Int((t + 0.01) * fs))
            return Self.level(Array(out[a..<b]), 1000, fs) - 20 * log10(0.25)
        }
        note("guardRamp", ["0.05": at(0.05), "0.375": at(0.375), "0.75": at(0.75), "1.125": at(1.125), "1.6": at(1.6), "1.9": at(1.9)])
        // the volume: only where this Mac's output lets macOS set it
        guard let d = DacRate.outputDevice() else { note("guardLive", "no output"); return }
        let g = app.outGuard, els = OutputGuard.volumeElements(d)
        var live: [String: Any] = ["device": DacRate.name(d), "elements": els, "asIs": g.check(d, why: "CI as it is")]
        if let el = els.first, let orig = OutputGuard.volume(d, el) {
            g.testEars = true
            OutputGuard.setVolume(d, el, 0.9)
            live["loud"] = g.check(d, why: "CI loud"); live["afterLoud"] = OutputGuard.volume(d, el) ?? -1
            OutputGuard.setVolume(d, el, 0.3)
            live["quiet"] = g.check(d, why: "CI quiet"); live["afterQuiet"] = OutputGuard.volume(d, el) ?? -1
            g.testEars = false
            OutputGuard.setVolume(d, el, orig)
            live["restored"] = OutputGuard.volume(d, el) ?? -1; live["orig"] = orig
        }
        note("guardLive", live)
    }

    /// The real path: the Mac's output really changes (to a second output made here around the same sound device, then
    /// back), and the app must notice it by itself and look at the new output.
    private func guardSwitch(_ done: @escaping () -> Void) {
        guard let orig = DacRate.outputDevice(), let uid = CA.string(orig, kAudioDevicePropertyDeviceUID) else { note("guardSwitch", "no output"); done(); return }
        let desc: [String: Any] = [kAudioAggregateDeviceNameKey: "MyFLAC CI Headphones", kAudioAggregateDeviceUIDKey: "io.github.soiwibu.myflac.ci-hp",
                                   kAudioAggregateDeviceMainSubDeviceKey: uid, kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]]]
        var agg = AudioObjectID(0)
        let st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &agg)
        guard st == noErr, agg != 0 else { note("guardSwitch", "could not make a second output (\(st))"); done(); return }
        func setDefault(_ d: AudioObjectID) -> OSStatus {
            var a = CA.addr(kAudioHardwarePropertyDefaultOutputDevice), x = d
            return AudioObjectSetPropertyData(CA.system, &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &x)
        }
        let before = app.outGuard.log.count
        app.outGuard.testEars = true
        t.after(0.5) {
            let s1 = setDefault(agg)
            self.t.after(1.5) {
                let seen = Array(self.app.outGuard.log.dropFirst(before))
                self.app.outGuard.testEars = false // (the way back is to this Mac's own output, as it is: its volume stays)
                let s2 = setDefault(orig)
                self.t.after(1.5) {
                    let back = Array(self.app.outGuard.log.dropFirst(before + seen.count))
                    AudioHardwareDestroyAggregateDevice(agg)
                    self.note("guardSwitch", ["setTo": s1, "setBack": s2, "seen": seen, "back": back, "nowDefault": DacRate.outputDevice() == orig])
                    self.t.after(0.5) { done() }
                }
            }
        }
    }

    /// a tone through a fresh engine (both channels), what comes out at the end
    private static func through(_ cfg: PeqConfig, _ f: Double, _ fs: Double, amp: Float = 0.25, secs: Double = 1.2, tail: Double = 0.5) -> [Float] {
        let eng = PeqEngine(fs: fs)
        eng.post(PeqMath.set(cfg, fs), preampDB: cfg.preamp, fade: false)
        let total = Int(fs * secs), keep = Int(fs * tail), blk = 512
        var x = [Float](repeating: 0, count: blk * 2), y = [Float](repeating: 0, count: blk * 2), out: [Float] = []
        out.reserveCapacity(keep)
        var i = 0
        while i < total {
            let n = min(blk, total - i)
            for j in 0..<n { let v = amp * Float(sin(2 * Double.pi * f * Double(i + j) / fs)); x[2 * j] = v; x[2 * j + 1] = v }
            x.withUnsafeBufferPointer { xp in y.withUnsafeMutableBufferPointer { yp in
                eng.render(n, xp.baseAddress!, 2, xp.baseAddress! + 1, 2, yp.baseAddress!, 2, yp.baseAddress! + 1, 2)
            } }
            for j in 0..<n where i + j >= total - keep { out.append(y[2 * j]) }
            i += n
        }
        return out
    }

    private func offline() {
        // a. the filter numbers, against the page's (the checker runs the page's code on the same bands)
        let types = ["peaking", "lowshelf", "highshelf", "lowpass", "highpass", "bandpass", "notch", "other"]
        let fss: [Double] = [44100, 48000, 88200, 96000, 192000]
        let freqs: [Double] = [10, 20, 31.5, 100, 440, 1000, 3150, 8000, 16000, 21000, 22049, 22050, 23999, 24000, 30000, 47999]
        let gains: [Double] = [-24, -12, -3.3, 0, 0.5, 4.5, 15, 24]
        let qs: [Double] = [0, -1, 0.05, 0.1, 0.5, 0.71, 1.41, 4.3, 10, 30]
        var rows: [[String: Any]] = []
        var seed: UInt64 = 0x5eed
        func r(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for i in 0..<560 {
            let b = PeqBand(type: types[r(types.count)], f: freqs[r(freqs.count)], g: gains[r(gains.count)], q: qs[r(qs.count)], off: i % 37 == 0)
            let fs = fss[r(fss.count)]
            let k = PeqMath.band(b, fs)
            rows.append(["b": ["type": b.type, "f": b.f, "g": b.g, "q": b.q, "off": b.off] as [String: Any], "fs": fs, "k": k.map { $0 as Any } ?? NSNull()])
        }
        note("coefs", rows)
        // b. the real engine's sound vs its numbers (the checker works the curve out again with the page's code)
        var resp: [[String: Any]] = []
        let cfg = Self.ciCfg
        for fs in [44100.0, 48000, 96000] {
            for f in [31.0, 63, 125, 250, 500, 1000, 2000, 3000, 4000, 8000, 12000, 16000] {
                let db = Self.level(Self.through(cfg, f, fs), f, fs) - 20 * log10(0.25)
                resp.append(["fs": fs, "f": f, "db": db, "want": PeqMath.gainDB(PeqMath.set(cfg, fs), f, fs) + cfg.preamp])
            }
        }
        note("response", resp)
        note("ciProfile", ["preamp": cfg.preamp, "bands": cfg.bands.map { ["type": $0.type, "f": $0.f, "g": $0.g, "q": $0.q, "off": $0.off] as [String: Any] }])
        // c. no clicks: a 440 Hz tone; at 0.4 s another profile (fades over), at 0.8 s one slider (in place), at 1.2 s the preamp
        func switchRun(fadeOnSwitch: Bool) -> [String: Double] {
            let fs = 48000.0, eng = PeqEngine(fs: fs)
            var A = Self.ciCfg
            var B = PeqConfig(on: true, preamp: 3, bands: [PeqBand(type: "lowshelf", f: 200, g: 12, q: 0.7, off: false),
                                                           PeqBand(type: "peaking", f: 440, g: -12, q: 4, off: false),
                                                           PeqBand(type: "highpass", f: 60, g: 0, q: 0.71, off: false)])
            eng.post(PeqMath.set(A, fs), preampDB: A.preamp, fade: false)
            let blk = 256, total = Int(fs * 2)
            var x = [Float](repeating: 0, count: blk * 2), y = [Float](repeating: 0, count: blk * 2), out: [Float] = []
            var i = 0, stage = 0
            while i < total {
                let t = Double(i) / fs
                if stage == 0 && t >= 0.4 { eng.post(PeqMath.set(B, fs), preampDB: B.preamp, fade: fadeOnSwitch && !B.smallChange(from: A)); A = B; stage = 1 }
                if stage == 1 && t >= 0.8 {
                    var C = B; C.bands[1].g = -11
                    eng.post(PeqMath.set(C, fs), preampDB: C.preamp, fade: !C.smallChange(from: B)); B = C; stage = 2
                }
                if stage == 2 && t >= 1.2 { var C = B; C.preamp = -3; eng.post(PeqMath.set(C, fs), preampDB: C.preamp, fade: !C.smallChange(from: B)); B = C; stage = 3 }
                for j in 0..<blk { let v = Float(0.25 * sin(2 * Double.pi * 440 * Double(i + j) / fs)); x[2 * j] = v; x[2 * j + 1] = v }
                x.withUnsafeBufferPointer { xp in y.withUnsafeMutableBufferPointer { yp in
                    eng.render(blk, xp.baseAddress!, 2, xp.baseAddress! + 1, 2, yp.baseAddress!, 2, yp.baseAddress! + 1, 2)
                } }
                for j in 0..<blk { out.append(y[2 * j]) }
                i += blk
            }
            func step(_ a: Double, _ b: Double) -> Double {
                var m = 0.0
                for k in max(1, Int(a * fs))..<min(out.count, Int(b * fs)) { m = max(m, abs(Double(out[k] - out[k - 1]))) }
                return m
            }
            return ["steadyA": step(0.25, 0.4), "steadyB": step(0.6, 0.8), "steadyC": step(1.0, 1.2), "steadyD": step(1.6, 2.0),
                    "switch": step(0.4, 0.6), "slider": step(0.8, 1.0), "preamp": step(1.2, 1.6), "resets": Double(eng.resets),
                    "finite": out.allSatisfy { $0.isFinite } ? 1 : 0]
        }
        note("switch", switchRun(fadeOnSwitch: true))
        note("switchHard", switchRun(fadeOnSwitch: false))
        // d. the switch for "in place or fade": one slider is in place, a profile change fades
        var one = Self.ciCfg; one.bands[1].g = 9
        var two = one; two.bands[2].f = 3100
        var typ = Self.ciCfg; typ.bands[0].type = "peaking"
        note("smallChange", ["oneSlider": one.smallChange(from: Self.ciCfg), "twoBands": two.smallChange(from: Self.ciCfg),
                             "typeChange": typ.smallChange(from: Self.ciCfg), "bandAdded": PeqConfig(on: true, preamp: -5, bands: Self.ciBands + [Self.ciBands[0]]).smallChange(from: Self.ciCfg)])
    }

    // MARK: 2. the page

    private static let boxesJS = """
    return [...document.querySelectorAll(".sysq")].map(b => ({ id: b.id, hidden: b.hidden, label: b.querySelector(".sysq-txt b").textContent,
      txt: b.querySelector(".sysq-st").textContent, set: !b.querySelector(".sysq-set").hidden, mode: getComputedStyle(b.querySelector(".sysq-mode")).display,
      checked: b.querySelector(".sysq-on").checked }));
    """
    private func pageBoxes(_ done: @escaping () -> Void) {
        t.js(Self.boxesJS) { v in self.note("boxesStart", v ?? "nil"); done() }
    }

    private func enableFromPage(_ done: @escaping () -> Void) {
        if let d = DacRate.outputDevice() { res["origRate"] = DacRate.nominal(d) }
        let b = Self.ciCfg.bands.map { "{type:\(jsString($0.type)),f:\($0.f),g:\($0.g),q:\($0.q)\($0.off ? ",off:true" : "")}" }.joined(separator: ",")
        let code = """
        // (a fresh page keeps its PEQ list in memory only until something changes: then the built-in profiles join this one)
        const e = JSON.parse(localStorage.getItem("peq") || "null") || { v: 3, on: false, cur: 0, profiles: [] };
        e.profiles.push({ name: "CI test", preamp: \(Self.ciPre), bands: [\(b)] });
        e.cur = e.profiles.length - 1; e.on = true; e.sys = true;
        localStorage.setItem("peq", JSON.stringify(e));
        setTimeout(() => location.reload(), 50);
        return "ok";
        """
        t.js(code) { v in
            self.note("enable", v ?? "nil")
            // the reloaded page sends its profile (eq.sys on) by itself; wait for the filters to run
            var n = 0
            func wait() {
                n += 1
                if self.app.sysPeq.running || n > 60 { self.afterEnable(done); return }
                self.t.after(0.25, wait)
            }
            self.t.after(2, wait)
        }
    }
    private func afterEnable(_ done: @escaping () -> Void) {
        let s = app.sysPeq
        note("enabled", ["running": s.running, "status": s.status, "cfg": s.cfg.json, "tap": s.tapInfo, "device": s.device, "rate": s.rate,
                         "cfgMatches": s.cfg == Self.ciCfg])
        t.after(1.0) { self.t.js(Self.boxesJS) { v in self.note("boxesOn", v ?? "nil"); done() } }
    }

    private func denied(_ done: @escaping () -> Void) {
        let s = app.sysPeq
        s.testPerm = "denied"; s.refresh(recheck: true)
        let r0 = s.running, st0 = s.status
        t.after(0.6) {
            // (macOS lists a tap that was just taken apart for a moment longer)
            let taps: Int
            if #available(macOS 14.2, *) { taps = CA.objects(CA.system, kAudioHardwarePropertyTapList).count } else { taps = -1 }
            let a: [String: Any] = ["running": r0, "status": st0, "taps": taps]
            self.t.js(Self.boxesJS) { v in
                self.note("denied", a.merging(["boxes": v ?? "nil"]) { x, _ in x })
                s.testPerm = nil; s.refresh(recheck: true)
                self.t.after(1.5) { self.note("allowedAgain", ["running": s.running, "status": s.status]); done() }
            }
        }
    }

    private func offFromPage(_ done: @escaping () -> Void) {
        t.js("document.querySelector('#peqSys .sysq-on').click(); return 1") { _ in
            self.t.after(1.5) {
                let s = self.app.sysPeq
                let taps: Int
                if #available(macOS 14.2, *) { taps = CA.objects(CA.system, kAudioHardwarePropertyTapList).count } else { taps = -1 }
                let a: [String: Any] = ["running": s.running, "on": s.cfg.on, "status": s.status, "taps": taps]
                self.t.js(Self.boxesJS) { v in self.note("off", a.merging(["boxes": v ?? "nil"]) { x, _ in x }); done() }
            }
        }
    }

    // MARK: 3. live

    private var toneDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("myflac-ci-tones") }
    /// a 2 s tone at -18 dBFS, 48 kHz stereo WAV
    private func wav(_ f: Double) -> URL {
        let u = toneDir.appendingPathComponent("tone-\(Int(f)).wav")
        if FileManager.default.fileExists(atPath: u.path) { return u }
        try? FileManager.default.createDirectory(at: toneDir, withIntermediateDirectories: true)
        let fs = 48000, n = fs * 2, ramp = fs / 50
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + n * 4)); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(2); u32(UInt32(fs)); u32(UInt32(fs * 4)); u16(4); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(n * 4))
        for i in 0..<n {
            let env = min(1, Double(min(i, n - 1 - i)) / Double(ramp))
            let v = Int16((0.125 * env * sin(2 * Double.pi * f * Double(i) / Double(fs)) * 32767).rounded())
            u16(UInt16(bitPattern: v)); u16(UInt16(bitPattern: v))
        }
        try? d.write(to: u)
        return u
    }

    private func baseLevel(_ f: Double) -> Double? {
        ((res["base"] as? [String: Any])?["levels"] as? [[String: Any]])?.first { ($0["f"] as? Double) == f }?["db"] as? Double
    }

    @available(macOS 14.2, *)
    private func tones(global: Bool, key: String, _ freqs: [Double], expect: @autoclosure @escaping () -> Double? = nil, _ done: @escaping () -> Void) {
        var meter: TapMeter
        do { meter = try TapMeter(global: global) } catch {
            note(key, ["error": "\((error as? TapIO.Fail)?.code ?? "?") \((error as? TapIO.Fail)?.st ?? 0)"]); done(); return
        }
        var out: [[String: Any]] = []
        // On the CI runner the meter's own tap now and then hears silence (or only part of the tone) while the PEQ's sound
        // thread is putting the tone out at the right level (seen with "pq" below), and afplay can start late. So a tone
        // that was not steady through the whole window is measured again with a new meter (up to 3 times). The PEQ's
        // own numbers are kept with each tone; a real fault would be wrong every time, so this cannot hide one.
        func one(_ i: Int, _ tries: Int = 0) {
            guard i < freqs.count else {
                meter.stop()
                note(key, ["rate": meter.io.rate, "global": global, "levels": out, "meter": meter.io.info, "sys": app.sysPeq.status])
                done(); return
            }
            let f = freqs[i]
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = [wav(f).path]
            do { try p.run() } catch { out.append(["f": f, "error": "afplay"]); one(i + 1); return }
            _ = app.sysPeq.probe()
            meter.record(after: 0.9, for: 0.7) { s in
                let peak = Double(s.map { abs($0) }.max() ?? 0)
                let db = Self.level(s, f, meter.io.rate)
                // a steady tone over the whole window: level = 20 log10(peak) (Hann window, see level())
                let steady = peak > 0 && db > 20 * log10(peak) - 1
                let want = expect(), far = want.map { abs(db - $0) > 0.4 } ?? false
                let again = (!steady || far) && tries < 3
                let pq = self.app.sysPeq.probe()
                if !again { out.append(["f": f, "db": db, "n": s.count, "peak": peak, "tries": tries + 1, "pq": pq]) }
                else { self.note(key + "Retry\(i)_\(tries)", ["db": db, "peak": peak, "pq": pq, "n": s.count, "playing": p.isRunning]) }
                self.t.after(0.5) {
                    if p.isRunning { p.terminate() }
                    if again { meter.stop(); if let m = try? TapMeter(global: global) { meter = m } }
                    self.t.after(0.3) { again ? one(i, tries + 1) : one(i + 1) }
                }
            }
        }
        one(0)
    }

    /// the processes playing sound right now (which app the page's sound comes from)
    @available(macOS 14.2, *)
    static func playing() -> [[String: Any]] {
        CA.objects(CA.system, kAudioHardwarePropertyProcessObjectList).compactMap { id -> [String: Any]? in
            guard (CA.get(id, kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0) != 0 else { return nil }
            return ["id": id, "pid": CA.get(id, kAudioProcessPropertyPID, kAudioObjectPropertyScopeGlobal, pid_t(0)) ?? -1,
                    "bundle": CA.string(id, kAudioProcessPropertyBundleID) ?? ""]
        }
    }

    /// a 1 kHz tone from the page itself, both ways the page plays: an <audio> element (the songs) and Web Audio
    @available(macOS 14.2, *)
    private func webTone(global: Bool, key: String, _ done: @escaping () -> Void) {
        let el = """
        const fs = 48000, n = fs * 3, b = new ArrayBuffer(44 + n * 2), v = new DataView(b), w = (o, s) => { for (let i = 0; i < s.length; i++) v.setUint8(o + i, s.charCodeAt(i)); };
        w(0, "RIFF"); v.setUint32(4, 36 + n * 2, true); w(8, "WAVE"); w(12, "fmt "); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
        v.setUint32(24, fs, true); v.setUint32(28, fs * 2, true); v.setUint16(32, 2, true); v.setUint16(34, 16, true); w(36, "data"); v.setUint32(40, n * 2, true);
        for (let i = 0; i < n; i++) v.setInt16(44 + i * 2, Math.round(0.125 * Math.min(1, i / 960, (n - 1 - i) / 960) * Math.sin(2 * Math.PI * 1000 * i / fs) * 32767), true);
        const a = new Audio(URL.createObjectURL(new Blob([b], { type: "audio/wav" })));
        a.volume = 1; let r = "played";
        try { await a.play(); } catch(e){ r = "error " + e.name; }
        window.__ciTone = () => { a.pause(); a.removeAttribute("src"); a.load(); };
        return [r, a.muted, a.volume];
        """
        let osc = """
        const c = new AudioContext(), o = c.createOscillator(), g = c.createGain();
        o.frequency.value = 1000; g.gain.value = 0.125; o.connect(g); g.connect(c.destination); o.start();
        try { await c.resume(); } catch(e){}
        window.__ciTone = () => { o.stop(); c.close(); };
        return [c.state, c.sampleRate];
        """
        var out: [String: Any] = ["global": global]
        func one(_ kind: String, _ code: String, _ next: @escaping () -> Void) {
            let meter: TapMeter
            do { meter = try TapMeter(global: global) } catch { out[kind] = ["error": "meter"]; next(); return }
            // and one listening only to WebKit's sound process (where the page's sound should come from)
            let gpu = Self.playing().isEmpty ? CA.objects(CA.system, kAudioHardwarePropertyProcessObjectList).filter { (CA.string($0, kAudioProcessPropertyBundleID) ?? "").hasPrefix("com.apple.WebKit") } : []
            let gm = gpu.isEmpty ? nil : try? TapMeter(processes: gpu)
            t.js(code) { st in
                self.t.after(0.4) {
                    let now = Self.playing()
                    gm?.record(after: 0.5, for: 0.7) { s in out[kind + "Gpu"] = ["db": Self.level(s, 1000, gm!.io.rate), "n": s.count, "peak": Double(s.map { abs($0) }.max() ?? 0)] as [String: Any] }
                    meter.record(after: 0.5, for: 0.7) { s in
                        let db = Self.level(s, 1000, meter.io.rate)
                        self.t.js("try { window.__ciTone(); } catch(e){} return 1") { _ in
                            meter.stop(); gm?.stop()
                            out[kind] = ["db": db, "n": s.count, "peak": Double(s.map { abs($0) }.max() ?? 0), "page": st ?? "nil", "playing": now] as [String: Any]
                            self.t.after(0.5, next)
                        }
                    }
                }
            }
        }
        one("el", el) {
            one("osc", osc) {
                // the songs play from <audio> elements: that one is the check; Web Audio is noted too
                var o = out
                if let e = out["el"] as? [String: Any] { o["db"] = e["db"] }
                self.note(key, o)
                done()
            }
        }
    }

    @available(macOS 14.2, *)
    private func rateChange(_ done: @escaping () -> Void) {
        guard let d = DacRate.outputDevice() else { note("rateChange", ["error": "nodev"]); done(); return }
        let now = DacRate.nominal(d)
        let want = [96000.0, 44100, 48000, 88200, 192000].first { r in abs(r - now) > 1 && DacRate.pick(r, DacRate.available(d)) == r }
        guard let r = want else { note("rateChange", ["skipped": "only one rate", "rate": now]); done(); return }
        DispatchQueue.global().async {
            let msg = DacRate.apply(r)
            DispatchQueue.main.async {
                self.t.after(2.5) {
                    let s = self.app.sysPeq
                    self.note("rateChange", ["from": now, "to": r, "msg": msg, "running": s.running, "peqRate": s.rate, "status": s.status])
                    done()
                }
            }
        }
    }
}

/// CI: listens to what comes out (a tap that mutes nothing): every app (global) or only MyFLAC itself
@available(macOS 14.2, *)
final class TapMeter {
    let io: TapIO
    private let buf: UnsafeMutablePointer<Float>, cap: Int
    private let state: UnsafeMutablePointer<Int> // [0] recording, [1] samples so far

    convenience init(global: Bool) throws { try self.init(processes: global ? [] : [TapIO.ownProcess()], exclusive: global) }
    init(processes: [AudioObjectID], exclusive: Bool = false) throws {
        guard let out = DacRate.outputDevice() else { throw TapIO.Fail(code: "nodev", st: 0) }
        io = try TapIO(name: "MyFLAC CI meter", processes: processes, exclusive: exclusive, mute: false, out: out)
        cap = Int(max(io.rate, 8000) * 3)
        buf = .allocate(capacity: cap); buf.initialize(repeating: 0, count: cap)
        state = .allocate(capacity: 2); state.initialize(repeating: 0, count: 2)
        let b = buf, c = cap, st = state, tb = io.tapBuf
        // (if this throws, deinit gives the memory back)
        try io.start { _, inData, _, outData, _ in
            let outs = UnsafeMutableAudioBufferListPointer(outData)
            for i in 0..<outs.count { if let p = outs[i].mData { memset(p, 0, Int(outs[i].mDataByteSize)) } }
            guard st[0] != 0 else { return }
            let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            guard tb < ins.count, let ip = ins[tb].mData else { return }
            let ch = max(1, Int(ins[tb].mNumberChannels)), n = Int(ins[tb].mDataByteSize) / (4 * ch)
            let x = ip.assumingMemoryBound(to: Float.self)
            var pos = st[1]
            for i in 0..<n where pos < c { b[pos] = x[i * ch]; pos += 1 }
            st[1] = pos
        }
    }
    func record(after: Double, for dur: Double, _ done: @escaping ([Float]) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            self.state[1] = 0; self.state[0] = 1
            DispatchQueue.main.asyncAfter(deadline: .now() + dur) {
                self.state[0] = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    done(Array(UnsafeBufferPointer(start: self.buf, count: min(self.cap, self.state[1]))))
                }
            }
        }
    }
    func stop() { io.stop() }
    deinit { io.stop(); buf.deallocate(); state.deallocate() }
}
