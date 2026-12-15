import Foundation
import CoreAudio

/// No sudden loud sound in the ears when the Mac's sound moves to headphones (plugged in, AirPods or other Bluetooth
/// headphones connected, a USB DAC picked). When the output changes to something worn on the ears and macOS has it set
/// louder than half, it is set to half right away (before much sound gets there); the person turns it up again if they
/// want. The whole-Mac PEQ, when on, also starts quiet on the new output and rises over 1.5 s (SysPeq.swift).
/// Speakers, TVs (HDMI, DisplayPort), AirPlay and devices macOS gives no volume for are left alone. Nothing starts playing.
final class OutputGuard {
    weak var host: AppDelegate?
    /// the level a newly worn output may start at (macOS's own volume, 0…1)
    static let cap: Float32 = 0.5
    /// what happened, newest last (CI and "Chi tiết kỹ thuật")
    private(set) var log: [String] = []
    private var current: AudioDeviceID = kAudioObjectUnknown
    private var srcWatch: (AudioDeviceID, AudioObjectPropertyListenerBlock)?
    private var seq = 0
    /// CI: treat every output as headphones
    var testEars = false

    enum Kind: String { case ears, speakers, unknown }

    /// what an output is, from what macOS says about it
    static func kind(transport: UInt32, dataSource: UInt32?, name: String) -> Kind {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeUSB:
            // (a USB or Bluetooth speaker says so in its name; everything else there is worn, or a DAC for headphones)
            let n = name.lowercased()
            return ["speaker", "loa", "soundbar", "homepod", "monitor"].contains(where: { n.contains($0) }) ? .speakers : .ears
        case kAudioDeviceTransportTypeBuiltIn:
            if dataSource == 0x6864_706E /* 'hdpn' */ { return .ears }
            let n = name.lowercased()
            return n.contains("headphone") || n.contains("tai nghe") ? .ears : .speakers
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeAirPlay,
             kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            return .speakers
        default: return .unknown
        }
    }

    // MARK: macOS's volume of an output (its main control, else each of its first two channels)

    private static func volAddr(_ el: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: el)
    }
    /// the elements whose volume can be set
    static func volumeElements(_ d: AudioDeviceID) -> [UInt32] {
        func settable(_ el: UInt32) -> Bool {
            var a = volAddr(el), ok: DarwinBoolean = false
            return AudioObjectHasProperty(d, &a) && AudioObjectIsPropertySettable(d, &a, &ok) == noErr && ok.boolValue
        }
        if settable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        return [1, 2].filter(settable)
    }
    static func volume(_ d: AudioDeviceID, _ el: UInt32) -> Float32? {
        var a = volAddr(el), v = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    @discardableResult static func setVolume(_ d: AudioDeviceID, _ el: UInt32, _ v: Float32) -> Bool {
        var a = volAddr(el), x = v
        return AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &x) == noErr
    }
    static func dataSource(_ d: AudioDeviceID) -> UInt32? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var v = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(d, &a) else { return nil }
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    /// Lowers this output to the cap if it is worn and set louder. Returns what was done (for the log).
    @discardableResult func check(_ d: AudioDeviceID, why: String) -> String {
        let name = DacRate.name(d)
        let k = testEars ? .ears : OutputGuard.kind(transport: DacRate.transport(d), dataSource: OutputGuard.dataSource(d), name: name)
        guard k == .ears else { return note("\(why): \(name) (\(k.rawValue)), left alone") }
        let els = OutputGuard.volumeElements(d)
        guard !els.isEmpty else { return note("\(why): \(name), no volume macOS can set, left alone") }
        var lowered: [String] = []
        for el in els {
            guard let v = OutputGuard.volume(d, el), v > OutputGuard.cap + 0.005 else { continue }
            if OutputGuard.setVolume(d, el, OutputGuard.cap) { lowered.append("\(Int((v * 100).rounded()))%") }
        }
        if lowered.isEmpty { return note("\(why): \(name), volume already at most \(Int(OutputGuard.cap * 100))%") }
        let m = note("\(why): \(name), volume \(lowered.joined(separator: "/")) → \(Int(OutputGuard.cap * 100))%")
        // the page may say so (a short message); an older page simply has no such function
        host?.web?.evaluateJavaScript("window.__mhdVolGuard && window.__mhdVolGuard(\(jsString(name)), \(Int(OutputGuard.cap * 100)))", completionHandler: nil)
        return m
    }

    @discardableResult private func note(_ m: String) -> String {
        log.append(m); if log.count > 30 { log.removeFirst(log.count - 30) }
        if SELFTEST { NSLog("OutputGuard: %@", m) }
        return m
    }

    func start() {
        current = DacRate.outputDevice() ?? kAudioObjectUnknown
        watchSource(current)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main) { [weak self] _, _ in self?.outputChanged() }
    }

    private func outputChanged() {
        guard let d = DacRate.outputDevice(), d != current else { return }
        current = d
        watchSource(d)
        check(d, why: "output changed")
    }

    /// on some Macs headphones in the jack keep the same output and only change its "source" (speakers → headphones)
    private func watchSource(_ d: AudioDeviceID) {
        if let (old, b) = srcWatch {
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(old, &a, DispatchQueue.main, b); srcWatch = nil
        }
        guard d != kAudioObjectUnknown else { return }
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(d, &a) else { return }
        let b: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.check(d, why: "headphones jack") }
        if AudioObjectAddPropertyListenerBlock(d, &a, DispatchQueue.main, b) == noErr { srcWatch = (d, b) }
    }
}
