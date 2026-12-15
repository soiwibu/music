import Foundation
import os

/* The PEQ's sound math for "Áp dụng cho cả máy Mac" (the whole Mac's sound goes through MyFLAC's PEQ).
   Everything here is the page's own PEQ, line for line, so a profile sounds the same in the page and for the whole Mac:
   - PeqMath.coef / PeqMath.band = the page's bqCoef / bandCoef (RBJ Audio EQ Cookbook, Q for every type, shelves too,
     checked the way Equaliser checks a band), in double precision.
   - PeqEngine = the page's AudioWorklet "peq-biquads": a chain of biquads per channel, double precision; moving one slider
     swaps that band's numbers in place (no clicks), a whole new set (another profile, a band added or removed) fades over
     from the old one in 50 ms (#65), the preamp glides. CI compares all of it with the page (macos/ci/check_syspeq.py). */

struct PeqBand: Equatable {
    var type: String
    var f: Double
    var g: Double
    var q: Double
    var off: Bool
}

/// what the page sends (MHDNative.sysPeq): {on, mode, preamp, bands: [{type, f, g, q, off}]}
struct PeqConfig: Equatable {
    var on = false
    var preamp = 0.0
    var bands: [PeqBand] = []

    static func parse(_ s: String) -> PeqConfig? {
        guard let d = s.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? .nan } // (the page sends null for a number that isn't one)
        var c = PeqConfig()
        c.on = (o["on"] as? Bool) ?? ((o["on"] as? NSNumber)?.boolValue ?? false)
        let p = num(o["preamp"]); c.preamp = p.isFinite ? max(-60, min(60, p)) : 0
        for b in ((o["bands"] as? [Any]) ?? []).prefix(PeqEngine.maxBands) {
            guard let b = b as? [String: Any] else { continue }
            c.bands.append(PeqBand(type: (b["type"] as? String) ?? "peaking", f: num(b["f"]), g: num(b["g"]), q: num(b["q"]),
                                   off: (b["off"] as? Bool) ?? false))
        }
        return c
    }
    var json: String {
        func n(_ v: Double) -> Any { v.isFinite ? v : NSNull() }
        let o: [String: Any] = ["on": on, "mode": "global", "preamp": preamp,
                                "bands": bands.map { ["type": $0.type, "f": n($0.f), "g": n($0.g), "q": n($0.q), "off": $0.off] as [String: Any] }]
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return "{}" }
        return String(data: d, encoding: .utf8) ?? "{}"
    }
    /// the change from `old` is one slider (or the preamp, or nothing): swapped in place; anything more is a new set that fades over
    func smallChange(from old: PeqConfig) -> Bool {
        guard bands.count == old.bands.count else { return false }
        var moved = 0
        for (a, b) in zip(bands, old.bands) {
            if a.type != b.type || a.off != b.off { return false }
            if !(a.f == b.f || (a.f.isNaN && b.f.isNaN)) || !(a.g == b.g || (a.g.isNaN && b.g.isNaN)) || !(a.q == b.q || (a.q.isNaN && b.q.isNaN)) { moved += 1 }
        }
        return moved <= 1
    }
}

enum PeqMath {
    static let noGain: Set<String> = ["lowpass", "highpass", "bandpass", "notch"]
    /// `+b.q || 0.71` in the page: a Q of 0 or not a number counts as 0.71
    private static func qOf(_ b: PeqBand) -> Double { (b.q.isNaN || b.q == 0) ? 0.71 : b.q }

    /// the page's bqCoef: [b0, b1, b2, a1, a2], all divided by a0
    static func coef(_ b: PeqBand, _ fs: Double) -> [Double] {
        let f = max(1, min(fs * 0.499, b.f)), Q = max(0.1, qOf(b))
        let w = 2 * Double.pi * f / fs, c = cos(w), al = sin(w) / (2 * Q)
        let g = (b.g.isNaN || b.g == 0) ? 0 : b.g
        let A = pow(10, (noGain.contains(b.type) ? 0 : g) / 40), sa = 2 * sqrt(A) * al
        let k: [Double]
        switch b.type {
        case "lowpass": k = [(1 - c) / 2, 1 - c, (1 - c) / 2, 1 + al, -2 * c, 1 - al]
        case "highpass": k = [(1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + al, -2 * c, 1 - al]
        case "bandpass": k = [al, 0, -al, 1 + al, -2 * c, 1 - al]
        case "notch": k = [1, -2 * c, 1, 1 + al, -2 * c, 1 - al]
        case "lowshelf": k = [A * ((A + 1) - (A - 1) * c + sa), 2 * A * ((A - 1) - (A + 1) * c), A * ((A + 1) - (A - 1) * c - sa),
                              (A + 1) + (A - 1) * c + sa, -2 * ((A - 1) + (A + 1) * c), (A + 1) + (A - 1) * c - sa]
        case "highshelf": k = [A * ((A + 1) + (A - 1) * c + sa), -2 * A * ((A - 1) + (A + 1) * c), A * ((A + 1) + (A - 1) * c - sa),
                               (A + 1) - (A - 1) * c + sa, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - sa]
        default: k = [1 + al * A, -2 * c, 1 - al * A, 1 + al / A, -2 * c, 1 - al / A] // Parametric (peaking)
        }
        let a0 = k[3]
        return [k[0] / a0, k[1] / a0, k[2] / a0, k[4] / a0, k[5] / a0]
    }

    /// the page's bandCoef: nil = this band lets the sound through untouched (switched off, a frequency at or above half the
    /// sample rate, a Q of 0 or less, numbers that aren't finite, a filter that could run away)
    static func band(_ b: PeqBand, _ fs: Double) -> [Double]? {
        let f = b.f, q = qOf(b)
        if b.off || !(fs > 0) || !(f > 0) || f >= fs / 2 || !(q > 0) { return nil }
        let k = coef(b, fs)
        if !k.allSatisfy({ $0.isFinite }) || !(abs(k[4]) < 1) || !(abs(k[3]) < 1 + k[4]) { return nil }
        return k
    }

    /// all bands' numbers in a row (5 per band), a band that passes the sound being [1, 0, 0, 0, 0] (as the page sends them)
    static func set(_ c: PeqConfig, _ fs: Double) -> [Double] {
        var k: [Double] = []
        for b in c.bands.prefix(PeqEngine.maxBands) { k += band(b, fs) ?? [1, 0, 0, 0, 0] }
        return k
    }

    /// the curve's level at a frequency, in dB (preamp not included)
    static func gainDB(_ k: [Double], _ f: Double, _ fs: Double) -> Double {
        let w = 2 * Double.pi * f / fs
        var db = 0.0
        var i = 0
        while i + 4 < k.count {
            let (b0, b1, b2, a1, a2) = (k[i], k[i + 1], k[i + 2], k[i + 3], k[i + 4])
            let nr = b0 + b1 * cos(w) + b2 * cos(2 * w), ni = -(b1 * sin(w) + b2 * sin(2 * w))
            let dr = 1 + a1 * cos(w) + a2 * cos(2 * w), di = -(a1 * sin(w) + a2 * sin(2 * w))
            db += 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di))
            i += 5
        }
        return db
    }
}

/// The filters that run in the sound thread. Nothing in render() allocates, waits or locks: new numbers come in through a
/// small box the sound thread only peeks into when it can (os_unfair_lock_trylock), like the page's worklet port.
final class PeqEngine {
    static let maxBands = 64
    static let chunk = 4096

    private let fs: Double
    private let F: Int // fade length: 50 ms
    // the set playing now (k: 5 numbers per band, s: 4 state values per band and channel) and the one fading out
    private var k: UnsafeMutablePointer<Double>, s: UnsafeMutablePointer<Double>, n = 0
    private var ok: UnsafeMutablePointer<Double>, os_: UnsafeMutablePointer<Double>, on = 0
    private var fade = 0
    // a set waiting for the fade going on now to end (one fade at a time, never a cut)
    private let pk: UnsafeMutablePointer<Double>; private var pn = 0, pHas = false
    // the box from the main thread
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let bk: UnsafeMutablePointer<Double>; private var bn = 0, bHas = false, bFade = false, bPre = 1.0
    // working memory
    private let mk: UnsafeMutablePointer<Double>
    private let w: UnsafeMutablePointer<Double>, v: UnsafeMutablePointer<Double>, gArr: UnsafeMutablePointer<Double>
    private let wl: UnsafeMutablePointer<Double>, wr: UnsafeMutablePointer<Double>
    // preamp (linear), gliding to its target (12 ms, as the page's preamp)
    private var gain = 0.0, target = 0.0
    private let glide: Double
    // a slow rise from quiet after the output changed (headphones plugged in, AirPods connected): from -30 dB to the
    // set level, even steps to the ear (dB), so a loud new output never starts at full level
    private var rampLeft = 0, rampLen = 0
    /// how many times a filter ran away and was started again (for the CI log)
    private(set) var resets = 0

    /// rampIn: seconds of slow rise from quiet at the start (0: the usual 12 ms glide from silence)
    init(fs: Double, rampIn: Double = 0) {
        self.fs = fs
        rampLen = max(0, Int(fs * rampIn)); rampLeft = rampLen
        F = max(64, Int((fs * 0.05).rounded()))
        glide = 1 - exp(-1 / (0.012 * fs))
        func mem(_ c: Int) -> UnsafeMutablePointer<Double> { let p = UnsafeMutablePointer<Double>.allocate(capacity: c); p.initialize(repeating: 0, count: c); return p }
        let K = PeqEngine.maxBands * 5, S = 2 * PeqEngine.maxBands * 4
        k = mem(K); s = mem(S); ok = mem(K); os_ = mem(S); pk = mem(K); bk = mem(K); mk = mem(K)
        w = mem(PeqEngine.chunk); v = mem(PeqEngine.chunk); gArr = mem(PeqEngine.chunk); wl = mem(PeqEngine.chunk); wr = mem(PeqEngine.chunk)
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1); lock.initialize(to: os_unfair_lock())
    }
    deinit {
        for p in [k, s, ok, os_, pk, bk, mk, w, v, gArr, wl, wr] { p.deallocate() }
        lock.deallocate()
    }

    var sampleRate: Double { fs }

    /// main thread: new numbers (5 per band) and preamp (dB). fade: a whole new set (fades over 50 ms); else swapped in place.
    /// The first set an engine gets starts from silence and glides up (no click when the whole Mac's sound comes through it).
    func post(_ coefs: [Double], preampDB: Double, fade: Bool) {
        let cnt = min(PeqEngine.maxBands, coefs.count / 5)
        os_unfair_lock_lock(lock)
        for i in 0..<(cnt * 5) { bk[i] = coefs[i] }
        bn = cnt
        bFade = fade || (bHas && bFade) // (a fade not picked up yet stays a fade)
        bPre = pow(10, preampDB / 20)
        bHas = true
        os_unfair_lock_unlock(lock)
    }

    private func take(_ d: UnsafeMutablePointer<Double>, _ cnt: Int, _ withFade: Bool) {
        if withFade { // the set playing now fades out; the new one starts from the same filter state
            swap(&k, &ok); swap(&s, &os_); on = n
            s.update(from: os_, count: 2 * PeqEngine.maxBands * 4)
            fade = F
        }
        k.update(from: d, count: cnt * 5)
        n = cnt
    }

    /// the box, peeked into once per sound block
    private func inbox() {
        guard os_unfair_lock_trylock(lock) else { return }
        guard bHas else { os_unfair_lock_unlock(lock); return }
        let cnt = bn, f = bFade
        mk.update(from: bk, count: cnt * 5)
        target = bPre
        bHas = false; bFade = false
        os_unfair_lock_unlock(lock)
        if fade > 0 && (f || pHas) { pk.update(from: mk, count: cnt * 5); pn = cnt; pHas = true; return } // (newer numbers replace waiting ones)
        take(mk, cnt, f)
    }

    private func run(_ x: UnsafeMutablePointer<Double>, _ len: Int, _ nb: Int, _ k: UnsafeMutablePointer<Double>, _ s: UnsafeMutablePointer<Double>, _ c: Int) {
        for b in 0..<nb {
            let o = b * 5, b0 = k[o], b1 = k[o + 1], b2 = k[o + 2], a1 = k[o + 3], a2 = k[o + 4], so = (c * PeqEngine.maxBands + b) * 4
            if b0 == 1 && b1 == 0 && b2 == 0 && a1 == 0 && a2 == 0 { // switched off: the sound passes, the state follows it
                if len > 1 { s[so] = x[len - 1]; s[so + 2] = x[len - 1]; s[so + 1] = x[len - 2]; s[so + 3] = x[len - 2] }
                continue
            }
            var x1 = s[so], x2 = s[so + 1], y1 = s[so + 2], y2 = s[so + 3]
            for i in 0..<len {
                let xi = x[i]
                var yi = b0 * xi + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                if yi < 1e-30 && yi > -1e-30 { yi = 0 }
                x2 = x1; x1 = xi; y2 = y1; y1 = yi; x[i] = yi
            }
            if !y1.isFinite || !y2.isFinite { // a filter that ran away: start it again (one quiet block)
                x1 = 0; x2 = 0; y1 = 0; y2 = 0; x.update(repeating: 0, count: len); resets += 1
            }
            s[so] = x1; s[so + 1] = x2; s[so + 2] = y1; s[so + 3] = y2
        }
    }

    /// One sound block: stereo in (L, R with their strides; R nil = mono) to stereo out (R nil = one output channel).
    func render(_ frames: Int,
                _ xl: UnsafePointer<Float>, _ xls: Int, _ xr: UnsafePointer<Float>?, _ xrs: Int,
                _ yl: UnsafeMutablePointer<Float>, _ yls: Int, _ yr: UnsafeMutablePointer<Float>?, _ yrs: Int) {
        inbox()
        var done = 0
        while done < frames {
            let len = min(PeqEngine.chunk, frames - done)
            // the preamp's glide, the same for both channels
            var g = gain
            for i in 0..<len { g += (target - g) * glide; gArr[i] = g }
            if rampLeft > 0 {
                for i in 0..<len where rampLeft > 0 {
                    gArr[i] *= pow(10, -1.5 * Double(rampLeft) / Double(rampLen)); rampLeft -= 1
                }
            }
            gain = abs(g - target) < 1e-9 ? target : g
            let f0 = fade
            for c in 0..<2 {
                let src = c == 0 ? xl : (xr ?? xl), st = c == 0 ? xls : (xr == nil ? xls : xrs), base = done * st
                let out = c == 0 ? wl : wr
                for i in 0..<len { w[i] = Double(src[base + i * st]) * gArr[i] }
                run(w, len, n, k, s, c)
                if f0 > 0 {
                    for i in 0..<len { v[i] = Double(src[base + i * st]) * gArr[i] }
                    run(v, len, on, ok, os_, c)
                    for i in 0..<len {
                        let left = Double(max(0, f0 - i)) / Double(F), a = 0.5 - 0.5 * cos(Double.pi * (1 - left))
                        out[i] = w[i] * a + v[i] * (1 - a)
                    }
                } else { out.update(from: w, count: len) }
            }
            if f0 > 0 {
                fade = max(0, f0 - len)
                if fade == 0 && pHas { pHas = false; take(pk, pn, true) }
            }
            if let yr = yr {
                let bl = done * yls, br = done * yrs
                for i in 0..<len { yl[bl + i * yls] = Float(wl[i]); yr[br + i * yrs] = Float(wr[i]) }
            } else {
                let bl = done * yls
                for i in 0..<len { yl[bl + i * yls] = Float((wl[i] + wr[i]) * 0.5) }
            }
            done += len
        }
    }
}
