import Foundation
import CoreAudio

/// The output device (DAC, sound card, built-in speakers) follows each song's own sample rate, like Apple Music: 44.1, 48,
/// 88.2, 96, 176.4, 192 kHz… so the Mac does not convert the music on its way out (the user approved it 04/12). The page
/// says the rate when a song starts playing. A device without that rate gets the nearest of the same family (44.1k or 48k
/// multiples), higher first; with none, it is left alone. Bluetooth and AirPlay are never touched (they set their own).
final class DacRate {
    weak var host: AppDelegate?
    private let q = DispatchQueue(label: "myflac.dac-rate")
    private var seq = 0
    /// what happened, newest last (for "Chi tiết kỹ thuật" and the CI test)
    private(set) var log: [String] = []

    /// called on the main thread; quick song changes only switch once, to the last song's rate
    func set(_ hz: Double) {
        seq += 1; let s = seq
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self = self, s == self.seq else { return }
            self.q.async {
                let msg = DacRate.apply(hz)
                DispatchQueue.main.async { self.note(msg) }
            }
        }
    }

    private func note(_ m: String) {
        log.append(m); if log.count > 30 { log.removeFirst(log.count - 30) }
        host?.web.evaluateJavaScript("window.__mhdDac && window.__mhdDac(\(jsString(m)))", completionHandler: nil)
    }

    private static func addr(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    static func outputDevice() -> AudioDeviceID? {
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }
    static func nominal(_ d: AudioDeviceID) -> Double {
        var a = addr(kAudioDevicePropertyNominalSampleRate)
        var r = Float64(0), size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &r) == noErr ? r : 0
    }
    static func available(_ d: AudioDeviceID) -> [AudioValueRange] {
        var a = addr(kAudioDevicePropertyAvailableNominalSampleRates)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(d, &a, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioValueRange>.size) else { return [] }
        var v = [AudioValueRange](repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr else { return [] }
        return v
    }
    static func transport(_ d: AudioDeviceID) -> UInt32 {
        var a = addr(kAudioDevicePropertyTransportType)
        var t = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &t) == noErr ? t : 0
    }
    static func name(_ d: AudioDeviceID) -> String {
        var a = addr(kAudioObjectPropertyName)
        var n: Unmanaged<CFString>? = nil
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let st = withUnsafeMutablePointer(to: &n) { AudioObjectGetPropertyData(d, &a, 0, nil, &size, $0) }
        guard st == noErr, let s = n?.takeRetainedValue() else { return "?" }
        return s as String
    }

    /// the device's rate for a song of `hz`, or nil to leave the device as it is
    static func pick(_ hz: Double, _ ranges: [AudioValueRange]) -> Double? {
        let has: (Double) -> Bool = { r in ranges.contains { $0.mMinimum - 0.5 <= r && r <= $0.mMaximum + 0.5 } }
        if has(hz) { return hz }
        let n = Int(hz.rounded())
        let base: Double = n % 11025 == 0 ? 44100 : n % 8000 == 0 ? 48000 : 0
        guard base > 0 else { return nil }
        let family = [0.5, 1, 2, 4, 8].map { base * $0 }
        if let up = family.filter({ $0 > hz && has($0) }).min() { return up }
        return family.filter({ $0 < hz && has($0) }).max()
    }

    private static func khz(_ r: Double) -> String {
        r.truncatingRemainder(dividingBy: 1000) == 0 ? String(Int(r / 1000)) + " kHz" : String(format: "%.1f kHz", r / 1000)
    }

    /// runs off the main thread (a device can take a moment to switch)
    static func apply(_ hz: Double) -> String {
        guard let d = outputDevice() else { return "bài " + khz(hz) + ": không thấy thiết bị phát" }
        let nm = name(d), tt = transport(d)
        if tt == kAudioDeviceTransportTypeBluetooth || tt == kAudioDeviceTransportTypeBluetoothLE || tt == kAudioDeviceTransportTypeAirPlay {
            return "bài " + khz(hz) + ", " + nm + " (Bluetooth/AirPlay): để nguyên"
        }
        let now = nominal(d), ranges = available(d)
        guard let r = pick(hz, ranges) else { return "bài " + khz(hz) + ", " + nm + " không có tần số hợp: để nguyên " + khz(now) }
        if abs(now - r) < 0.5 { return "bài " + khz(hz) + ", " + nm + " đã ở " + khz(r) }
        var a = addr(kAudioDevicePropertyNominalSampleRate)
        var v = Float64(r)
        let st = AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float64>.size), &v)
        if st != noErr { return "bài " + khz(hz) + ", " + nm + ": không đổi được (" + String(st) + "), vẫn " + khz(now) }
        // the device says when it really switched; a short wait to report what it runs at
        for _ in 0..<20 { if abs(nominal(d) - r) < 0.5 { break }; usleep(25000) }
        return "bài " + khz(hz) + ", " + nm + ": " + khz(now) + " → " + khz(nominal(d))
    }
}
