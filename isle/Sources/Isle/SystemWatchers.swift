import AppKit
import AudioToolbox
import CoreAudio
import IOKit.ps

final class VolumeWatcher {
    private let onChange: (Float, Bool) -> Void
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var last: (Float, Bool)?
    private let queue = DispatchQueue.main

    init(onChange: @escaping (Float, Bool) -> Void) {
        self.onChange = onChange
    }

    func start() {
        var defaultDevice = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultDevice, queue) { [weak self] _, _ in self?.attach() }
        attach()
    }

    private func attach() {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != device else { return }
        device = id
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(id, &property, queue) { [weak self] _, _ in self?.read(report: true) }
        }
        read(report: false)
    }

    private func read(report: Bool) {
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume)
        var mute: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyMute
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &mute)
        let value = (volume, mute != 0)
        defer { last = value }
        guard report, let last, last != value else { return }
        onChange(volume, mute != 0)
    }
}

final class BrightnessWatcher {
    private typealias Getter = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private let getter: Getter?
    private var last: Float?
    private var timer: Timer?
    private let onChange: (Float) -> Void

    init(onChange: @escaping (Float) -> Void) {
        self.onChange = onChange
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        getter = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: Getter.self) }
    }

    func start() {
        guard getter != nil else { return }
        let timer = Timer(timeInterval: 0.33, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.07
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        guard let getter else { return }
        var value: Float = 0
        guard getter(CGMainDisplayID(), &value) == 0 else { return }
        defer { last = value }
        if let last, abs(last - value) >= 0.03, CGDisplayIsAsleep(CGMainDisplayID()) == 0 { onChange(value) }
    }
}

final class BatteryWatcher {
    private let onChange: (Battery, _ pluggedIn: Bool) -> Void
    private var last: Battery?
    private var source: CFRunLoopSource?

    init(onChange: @escaping (Battery, Bool) -> Void) {
        self.onChange = onChange
    }

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<BatteryWatcher>.fromOpaque(context).takeUnretainedValue().read()
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
        read()
    }

    func read() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let description = IOPSGetPowerSourceDescription(info, first)?.takeUnretainedValue() as? [String: Any] else { return }
        let battery = Battery(
            percent: description[kIOPSCurrentCapacityKey] as? Int ?? 0,
            charging: description[kIOPSIsChargingKey] as? Bool ?? false,
            onAC: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        )
        let pluggedIn = last.map { !$0.onAC && battery.onAC } ?? false
        last = battery
        onChange(battery, pluggedIn)
    }
}
