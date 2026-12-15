import Cocoa
import CoreAudio
import AudioToolbox

/* "Áp dụng cho cả máy Mac" (the user, 10/12: every sound on the Mac goes through MyFLAC's PEQ, so the headphones are tuned
   for Spotify, YouTube, games… too, with the same profiles and the same math as the page).

   How: macOS 14.2+ lets an app take the sound every other app plays (a "process tap", muted at the speakers while it is
   read), so MyFLAC takes it, runs it through the PEQ (PeqEngine, the page's own filters) and plays it on the output the
   Mac uses (headphones, DAC, speakers), in a private device made of that output + the tap (it follows the output's clock).
   MyFLAC's own music plays from WebKit's helper process, so it is one of those apps: the page's own PEQ stands aside then
   (no PEQ twice). It runs while MyFLAC runs (window closed too) and stops when MyFLAC quits: macOS gives every app its
   sound back by itself, even if MyFLAC crashed.

   macOS asks once for "System Audio Recording" (nothing is recorded or sent anywhere: it only passes through the filters).
   Until it is allowed nothing is taken, so the Mac never goes quiet waiting for the answer. */

/// macOS's permission to take other apps' sound (kTCCServiceAudioCapture), asked through TCC itself (as Apple's own apps
/// do; there is no public call for it yet). The app is signed so that the answer stays after updates (see build.sh).
enum AudioCapturePerm {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflight: Preflight? = {
        guard let h = tcc, let f = dlsym(h, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(f, to: Preflight.self)
    }()
    private static let request: Request? = {
        guard let h = tcc, let f = dlsym(h, "TCCAccessRequest") else { return nil }
        return unsafeBitCast(f, to: Request.self)
    }()
    private static let service = "kTCCServiceAudioCapture" as CFString

    /// "granted", "denied", "ask" (never asked yet) or "nospi" (this macOS can't be asked first: it asks when the sound starts)
    static func state() -> String {
        guard let f = preflight else { return "nospi" }
        switch f(service, nil) { case 0: return "granted"; case 1: return "denied"; default: return "ask" }
    }
    /// shows macOS's own box; the answer comes on the main thread
    static func ask(_ done: @escaping (Bool) -> Void) {
        guard let f = request else { done(true); return }
        f(service, nil) { ok in DispatchQueue.main.async { done(ok) } }
    }
}

/// small Core Audio helpers
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)
    static func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ initial: T) -> T? {
        var a = addr(sel, scope), v = initial, size = UInt32(MemoryLayout<T>.size)
        let st = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) }
        return st == noErr ? v : nil
    }
    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel), n: Unmanaged<CFString>? = nil, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let st = withUnsafeMutablePointer(to: &n) { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) }
        guard st == noErr, let s = n?.takeRetainedValue() else { return nil }
        return s as String
    }
    /// channels in each of a device's streams (input or output side)
    static func streams(_ d: AudioObjectID, input: Bool) -> [Int] {
        var a = addr(kAudioDevicePropertyStreamConfiguration, input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(d, &a, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<UInt32>.size) else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, raw) == noErr else { return [] }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).map { Int($0.mNumberChannels) }
    }
    static func objects(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = addr(sel), size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}

/// A tap of other apps' sound inside a private device with the output (made and started here, taken apart by stop()).
/// Also used by the CI check to listen to what comes out.
@available(macOS 14.2, *)
final class TapIO {
    struct Fail: Error { let code: String; let st: OSStatus }
    private(set) var tap = CA.unknown, agg = CA.unknown
    private var proc: AudioDeviceIOProcID?
    let out: AudioDeviceID
    private(set) var rate = 0.0
    /// where the tap's sound is among the device's inputs, and where left and right go out (buffer, channel in it)
    private(set) var inStreams: [Int] = [], outStreams: [Int] = [], tapBuf = 0, left = (0, 0), right = (-1, 0)
    private(set) var info: [String: Any] = [:]

    static func ownProcess() -> AudioObjectID {
        var a = CA.addr(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid(), obj = CA.unknown, size = UInt32(MemoryLayout<AudioObjectID>.size)
        let st = AudioObjectGetPropertyData(CA.system, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &obj)
        return st == noErr ? obj : CA.unknown
    }

    /// exclusive: every app but `processes` (the PEQ: all but MyFLAC itself, else its own output would come back in);
    /// otherwise only `processes`. mute: those apps are silent at the speakers while this reads them.
    init(name: String, processes: [AudioObjectID], exclusive: Bool, mute: Bool, out: AudioDeviceID) throws {
        self.out = out
        guard let outUID = CA.string(out, kAudioDevicePropertyDeviceUID) else { throw Fail(code: "nodev", st: 0) }
        let d = exclusive ? CATapDescription(stereoGlobalTapButExcludeProcesses: []) : CATapDescription(stereoMixdownOfProcesses: [])
        d.setValue(processes.map { NSNumber(value: $0) }, forKey: "processes")
        d.uuid = UUID()
        d.name = name
        d.isPrivate = true
        d.muteBehavior = mute ? .mutedWhenTapped : .unmuted
        var st = AudioHardwareCreateProcessTap(d, &tap)
        guard st == noErr, tap != CA.unknown else { tap = CA.unknown; throw Fail(code: "tap", st: st) }
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: "io.github.soiwibu.myflac.tap." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: d.uuid.uuidString]],
        ]
        st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &agg)
        guard st == noErr, agg != CA.unknown else { agg = CA.unknown; stop(); throw Fail(code: "agg", st: st) }
        // its layout: the output's own inputs (if any) first, the tap last
        for _ in 0..<25 { inStreams = CA.streams(agg, input: true); if !inStreams.isEmpty { break }; usleep(20000) }
        outStreams = CA.streams(agg, input: false)
        rate = CA.get(agg, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(0)) ?? 0
        let fmt = CA.get(tap, kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal, AudioStreamBasicDescription())
        info = ["in": inStreams, "out": outStreams, "rate": rate, "devIn": CA.streams(out, input: true),
                "tapRate": fmt?.mSampleRate ?? 0, "tapCh": fmt?.mChannelsPerFrame ?? 0, "tapBits": fmt?.mBitsPerChannel ?? 0,
                "tapFloat": ((fmt?.mFormatFlags ?? 0) & kAudioFormatFlagIsFloat) != 0,
                "tapInterleaved": ((fmt?.mFormatFlags ?? 0) & kAudioFormatFlagIsNonInterleaved) == 0,
                "processes": (d.value(forKey: "processes") as? [Any])?.count ?? -1]
        guard !inStreams.isEmpty, !outStreams.isEmpty, rate > 0 else { stop(); throw Fail(code: "layout", st: 0) }
        tapBuf = inStreams.count - 1
        // left and right go to the output's own stereo pair (Audio MIDI Setup's "Configure Speakers"), usually 1 and 2
        let total = outStreams.reduce(0, +)
        let pair = CA.get(out, kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput, (UInt32(1), UInt32(2))) ?? (1, 2)
        func spot(_ ch1: Int) -> (Int, Int) {
            var c = max(0, min(total - 1, ch1 - 1))
            for (i, n) in outStreams.enumerated() { if c < n { return (i, c) }; c -= n }
            return (0, 0)
        }
        left = spot(Int(pair.0))
        right = total > 1 ? spot(Int(pair.1)) : (-1, 0)
        if right.0 == left.0 && right.1 == left.1 { right = total > 1 ? spot(left.1 == 0 ? 2 : 1) : (-1, 0) }
        info["left"] = [left.0, left.1]; info["right"] = [right.0, right.1]
    }

    func start(_ block: @escaping AudioDeviceIOBlock) throws {
        var p: AudioDeviceIOProcID?
        var st = AudioDeviceCreateIOProcIDWithBlock(&p, agg, nil, block)
        guard st == noErr, let pp = p else { stop(); throw Fail(code: "io", st: st) }
        proc = pp
        if inStreams.count > 1 { onlyTapIn(pp) }
        st = AudioDeviceStart(agg, pp)
        guard st == noErr else { stop(); throw Fail(code: "start", st: st) }
    }

    /// Only the tap is read: the output's own inputs (a headset's microphone) stay off, so no microphone is used and
    /// Bluetooth headphones keep playing in music quality.
    private func onlyTapIn(_ p: AudioDeviceIOProcID) {
        var a = CA.addr(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(agg, &a, 0, nil, &size) == noErr, size >= 12 else { info["usage"] = "nosize"; return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size) + 8, alignment: 8)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size) + 8)
        raw.storeBytes(of: unsafeBitCast(p, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(agg, &a, 0, nil, &size, raw) == noErr else { info["usage"] = "noget"; return }
        let n = Int(raw.load(fromByteOffset: 8, as: UInt32.self))
        guard n > 0, 12 + 4 * n <= Int(size) else { info["usage"] = "n=\(n)"; return }
        for i in 0..<n { raw.storeBytes(of: UInt32(i == n - 1 ? 1 : 0), toByteOffset: 12 + 4 * i, as: UInt32.self) }
        let st = AudioObjectSetPropertyData(agg, &a, 0, nil, size, raw)
        info["usage"] = st == noErr ? "tap only (\(n) streams)" : "set \(st)"
    }

    /// takes everything apart (safe to call twice); the apps' sound goes straight to the speakers again
    func stop() {
        if let p = proc { AudioDeviceStop(agg, p); AudioDeviceDestroyIOProcID(agg, p); proc = nil }
        if agg != CA.unknown { AudioHardwareDestroyAggregateDevice(agg); agg = CA.unknown }
        if tap != CA.unknown { AudioHardwareDestroyProcessTap(tap); tap = CA.unknown }
    }
    deinit { stop() }
}

/// The PEQ for the whole Mac: what the page asks (MHDNative.sysPeq), the permission, the tap, and what the page is told
/// back (window.__mhdSysPeq).
final class SysPeq {
    weak var host: AppDelegate?
    static let key = "sysPeq"
    private(set) var cfg = PeqConfig()
    private var tapIO: AnyObject?          // TapIO while it runs
    private var engine: PeqEngine?
    private var runCfg: PeqConfig?          // what the running filters have now
    private var perm = ""
    private var asking = false, refused = false
    private var lastError = "", errDevice = ""
    private(set) var device = "", rate = 0.0
    private var watched: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var devWatch: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var rebuildSeq = 0
    /// the next build starts quiet and rises over this many seconds (set when the output changed)
    var rampIn = 0.0
    /// written by the sound thread, read here: [0] calls, [1] tap peak, [2] output peak, [3] tap frames, [4] output frames,
    /// [5] calls with nothing to do. Plain numbers (no locks): a torn read only gives a slightly old value.
    private let io = UnsafeMutablePointer<Double>.allocate(capacity: 8)
    private var watchdog: Timer?, seenCalls = -1.0, startCalls = 0.0, quiet = 0, lastStallFix = Date.distantPast
    /// CI: pretend macOS answered this
    var testPerm: String?
    /// what happened, newest last (CI log and "Chi tiết kỹ thuật")
    private(set) var log: [String] = []
    var running: Bool { tapIO != nil }
    var tapInfo: [String: Any] {
        if #available(macOS 14.2, *), let t = tapIO as? TapIO { return t.info }
        return [:]
    }
    var engineResets: Int { engine?.resets ?? 0 }

    init() {
        // (a CI run other than the PEQ check never starts it from what an earlier run left)
        if !SELFTEST, let s = UserDefaults.standard.string(forKey: SysPeq.key), let c = PeqConfig.parse(s) { cfg = c }
        io.initialize(repeating: 0, count: 8)
    }

    /// CI: what the sound thread saw since the last look (peaks start again from 0)
    func probe() -> [String: Any] {
        let o: [String: Any] = ["calls": io[0], "tapPeak": io[1], "outPeak": io[2], "tapFrames": io[3], "outFrames": io[4], "idle": io[5]]
        io[1] = 0; io[2] = 0
        return o
    }

    func note(_ m: String) {
        log.append(m); if log.count > 40 { log.removeFirst(log.count - 40) }
        if SELFTEST { NSLog("SysPeq: %@", m) }
    }

    func start() {
        // back to MyFLAC (e.g. from System Settings, where the permission may have just been given): try again
        // (and if it was taken back there, stop: a tap without it would only give silence)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.cfg.on else { return }
            self.refresh(recheck: true)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebuildSoon(1.0, "wake")
        }
        // another output (headphones plugged in, AirPods connected, a DAC picked in Sound settings): follow it
        watch(CA.system, CA.addr(kAudioHardwarePropertyDefaultOutputDevice), into: &watched) { [weak self] in
            // the new output starts quiet and rises over 1.5 s (headphones: no loud jump in the ears)
            self?.rampIn = 1.5; self?.rebuildSoon(0.3, "output changed")
        }
        if cfg.on { refresh() }
    }

    /// from the page: {on, mode, preamp, bands}
    func set(_ json: String) {
        guard let c = PeqConfig.parse(json) else { return }
        if c.on && !cfg.on { refused = false } // switched on again: macOS may be asked again
        let changed = c != cfg
        cfg = c
        if changed && !SELFTEST { UserDefaults.standard.set(c.json, forKey: SysPeq.key) }
        refresh()
    }

    func openSettings() {
        for s in ["x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
                  "x-apple.systempreferences:com.apple.preference.security?Privacy"] {
            if let u = URL(string: s), NSWorkspace.shared.open(u) { return }
        }
    }

    /// recheck: ask macOS about the permission again even while it runs (it is not asked on every slider move)
    func refresh(recheck: Bool = false) {
        defer { tell() }
        guard cfg.on else { stopTap("off"); return }
        guard #available(macOS 14.2, *) else { return }
        // running: only new numbers for the filters
        if !recheck, let t = tapIO as? TapIO, let eng = engine {
            if let old = runCfg, old != cfg {
                eng.post(PeqMath.set(cfg, t.rate), preampDB: cfg.preamp, fade: !cfg.smallChange(from: old))
                runCfg = cfg
            }
            return
        }
        perm = testPerm ?? AudioCapturePerm.state()
        if perm == "ask" && refused { perm = "denied" }
        if perm == "denied" { stopTap("no permission"); return }
        if perm == "ask" {
            stopTap(nil)
            if !asking {
                asking = true
                note("asking macOS for permission")
                AudioCapturePerm.ask { [weak self] ok in
                    guard let self = self else { return }
                    self.asking = false
                    if !ok { self.refused = true }
                    self.note("permission answer: \(ok)")
                    self.refresh()
                }
            }
            return
        }
        // allowed (or a macOS that asks by itself once the sound starts)
        if running { refresh(); return }
        build()
    }

    @available(macOS 14.2, *)
    private func build() {
        stopTap(nil)
        guard let out = DacRate.outputDevice() else { lastError = "nodev"; errDevice = ""; note("no output device"); return }
        let name = DacRate.name(out)
        do {
            let t = try TapIO(name: "MyFLAC PEQ", processes: [TapIO.ownProcess()], exclusive: true, mute: true, out: out)
            let eng = PeqEngine(fs: t.rate, rampIn: rampIn)
            rampIn = 0
            eng.post(PeqMath.set(cfg, t.rate), preampDB: cfg.preamp, fade: false)
            let tb = t.tapBuf, (lb, lo) = t.left, (rb, ro) = t.right, iop = io, peaks = SELFTEST
            try t.start { _, inData, _, outData, _ in
                iop[0] += 1
                let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
                let outs = UnsafeMutableAudioBufferListPointer(outData)
                for i in 0..<outs.count { if let p = outs[i].mData { memset(p, 0, Int(outs[i].mDataByteSize)) } }
                guard tb < ins.count, lb < outs.count, let ip = ins[tb].mData, let lp = outs[lb].mData else { iop[5] += 1; return }
                let tch = Int(ins[tb].mNumberChannels), lch = Int(outs[lb].mNumberChannels)
                guard tch > 0, lch > lo else { iop[5] += 1; return }
                iop[3] = Double(Int(ins[tb].mDataByteSize) / (4 * tch)); iop[4] = Double(Int(outs[lb].mDataByteSize) / (4 * lch))
                var frames = min(Int(ins[tb].mDataByteSize) / (4 * tch), Int(outs[lb].mDataByteSize) / (4 * lch))
                let x = UnsafePointer(ip.assumingMemoryBound(to: Float.self))
                var yr: UnsafeMutablePointer<Float>? = nil, rch = 1
                if rb >= 0, rb < outs.count, let rp = outs[rb].mData, Int(outs[rb].mNumberChannels) > ro {
                    rch = Int(outs[rb].mNumberChannels)
                    yr = rp.assumingMemoryBound(to: Float.self) + ro
                    frames = min(frames, Int(outs[rb].mDataByteSize) / (4 * rch))
                }
                guard frames > 0 else { iop[5] += 1; return }
                let yl = lp.assumingMemoryBound(to: Float.self) + lo
                eng.render(frames, x, tch, tch > 1 ? x + 1 : nil, tch, yl, lch, yr, rch)
                guard peaks else { return } // (the levels are for the CI check only)
                var pi: Float = 0, po: Float = 0
                for i in 0..<frames { pi = max(pi, abs(x[i * tch])); po = max(po, abs(yl[i * lch])) }
                if Double(pi) > iop[1] { iop[1] = Double(pi) }
                if Double(po) > iop[2] { iop[2] = Double(po) }
            }
            tapIO = t; engine = eng; runCfg = cfg; device = name; rate = t.rate; lastError = ""; errDevice = ""
            note("on: \(name), \(Int(t.rate)) Hz, \(cfg.bands.count) bands, " + ((try? JSONSerialization.data(withJSONObject: t.info)).flatMap { String(data: $0, encoding: .utf8) } ?? ""))
            // this output switching its sample rate (DacRate, per song) or going away: build it again for it
            watch(out, CA.addr(kAudioDevicePropertyNominalSampleRate), into: &devWatch) { [weak self] in
                guard let self = self, let now = CA.get(out, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(0)),
                      abs(now - self.rate) > 0.5 else { return }
                self.rebuildSoon(0.15, "rate \(Int(now)) Hz")
            }
            watch(out, CA.addr(kAudioDevicePropertyDeviceIsAlive), into: &devWatch) { [weak self] in self?.rebuildSoon(0.3, "output gone") }
            // if macOS ever stops calling it (or nearly), the apps' sound would stay silent or stutter (they are muted at
            // the speakers while tapped): build it again (at most once every 5 s)
            seenCalls = -1; quiet = 0; startCalls = io[0]
            watchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self = self, self.running else { return }
                let c = self.io[0]
                // macOS should call it about rate / block-size times a second; far fewer (CI saw ~3 a second instead of
                // ~190 after the output switched rate) or none means the sound stutters or stops: counts as stalled
                // (only once it has run: the very first start can take a few seconds)
                let perSec = self.rate / max(64, self.io[4] > 0 ? self.io[4] : 512)
                let slow = self.seenCalls >= 0 && c - self.seenCalls < perSec * 0.25
                self.quiet = slow && c > self.startCalls ? self.quiet + 1 : 0
                self.seenCalls = c
                if self.quiet >= 2, Date().timeIntervalSince(self.lastStallFix) > 5 {
                    self.lastStallFix = Date(); self.quiet = 0
                    self.rebuildSoon(0.05, "stalled")
                }
            }
        } catch let e as TapIO.Fail {
            lastError = e.code; errDevice = name
            note("could not start (\(e.code) \(e.st)) on \(name)")
        } catch { lastError = "other"; errDevice = name }
    }

    private func stopTap(_ why: String?) {
        if tapIO == nil { return }
        if #available(macOS 14.2, *), let t = tapIO as? TapIO { t.stop() }
        tapIO = nil; engine = nil; runCfg = nil
        watchdog?.invalidate(); watchdog = nil
        unwatch(&devWatch)
        if let w = why { note("off (\(w))") }
    }

    private func rebuildSoon(_ delay: Double, _ why: String) {
        guard cfg.on else { return }
        rebuildSeq += 1; let s = rebuildSeq
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, s == self.rebuildSeq, self.cfg.on else { return }
            self.note("again: " + why)
            self.stopTap(nil)
            self.refresh()
        }
    }

    func shutdown() { stopTap("quit"); unwatch(&watched) }

    private func watch(_ obj: AudioObjectID, _ addr: AudioObjectPropertyAddress, into list: inout [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)], _ f: @escaping () -> Void) {
        var a = addr
        let b: AudioObjectPropertyListenerBlock = { _, _ in f() }
        if AudioObjectAddPropertyListenerBlock(obj, &a, DispatchQueue.main, b) == noErr { list.append((obj, addr, b)) }
    }
    private func unwatch(_ list: inout [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)]) {
        for (o, addr, b) in list { var a = addr; AudioObjectRemovePropertyListenerBlock(o, &a, DispatchQueue.main, b) }
        list = []
    }

    /// what the page shows under the switch
    var status: [String: Any] {
        var o: [String: Any] = ["mode": "global", "mac": true, "on": cfg.on, "active": running, "covers": running]
        guard #available(macOS 14.2, *) else { o["unsupported"] = true; return o }
        if cfg.on {
            o["perm"] = asking ? "asking" : perm == "ask" ? "asking" : perm
            if running { o["device"] = device; o["rate"] = rate }
            else if !lastError.isEmpty { o["error"] = lastError; o["device"] = errDevice }
        }
        return o
    }
    func tell() {
        guard let d = try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys]), let s = String(data: d, encoding: .utf8) else { return }
        host?.web?.evaluateJavaScript("window.__mhdSysPeq && window.__mhdSysPeq(\(jsString(s)))", completionHandler: nil)
    }
}
