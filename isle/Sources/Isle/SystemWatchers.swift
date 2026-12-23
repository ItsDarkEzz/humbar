import AppKit
import AudioToolbox
import CoreAudio
import IOKit.ps

final class VolumeWatcher {
    private let onChange: (Float, Bool) -> Void
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var last: (Float, Bool)?
    private let queue = DispatchQueue.main
    var onDeviceChange: ((_ name: String, _ bluetooth: Bool) -> Void)?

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
        let previous = device
        let switched = previous != AudioObjectID(kAudioObjectUnknown)
        device = id
        if switched, let name = Self.name(of: id) { onDeviceChange?(name, Self.transport(of: id) == kAudioDeviceTransportTypeBluetooth) }
        for (address, block) in listeners {
            var property = address
            AudioObjectRemovePropertyListenerBlock(previous, &property, queue, block)
        }
        listeners = []
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.read(report: true) }
            AudioObjectAddPropertyListenerBlock(id, &property, queue, block)
            listeners.append((property, block))
        }
        read(report: false)
    }

    private static func name(of id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    private static func transport(of id: AudioObjectID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        return value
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
    private typealias Register = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback) -> Int32
    private let getter: Getter?
    private let register: Register?
    private var last: Float?
    private var timer: Timer?
    private let onChange: (Float) -> Void
    /// The DisplayServices callback carries no context pointer we own, so it reaches the watcher through this.
    private static weak var current: BrightnessWatcher?

    init(onChange: @escaping (Float) -> Void) {
        self.onChange = onChange
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        getter = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: Getter.self) }
        register = dlsym(handle, "DisplayServicesRegisterForBrightnessChangeNotifications").map { unsafeBitCast($0, to: Register.self) }
    }

    func start() {
        guard let getter else { return }
        let display = CGMainDisplayID()
        var value: Float = 0
        if getter(display, &value) == 0 { last = value }
        Self.current = self
        // Push notifications cost nothing while the brightness stays put; polling is only the fallback.
        if let register, register(display, UnsafeRawPointer(bitPattern: UInt(display)), { _, _, _, _, info in
            let raw = (info as NSDictionary?)?["value"]
            let value = (raw as? NSNumber)?.floatValue ?? (raw as? String).flatMap(Float.init)
            DispatchQueue.main.async { BrightnessWatcher.current?.pushed(value) }
        }) == 0 { return }
        let timer = Timer(timeInterval: 0.33, repeats: true) { [weak self] _ in self?.report(nil) }
        timer.tolerance = 0.07
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private var latest: Float?
    private var window: DispatchWorkItem?

    /// Keyboard changes arrive as a ramp of tiny steps; judge them the way the old 3 Hz poll did,
    /// once per window, and only while notifications keep coming.
    private func pushed(_ value: Float?) {
        latest = value
        guard window == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.window = nil
            self.report(self.latest)
        }
        window = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.33, execute: item)
    }

    private func report(_ pushed: Float?) {
        var value: Float = 0
        if let pushed { value = pushed } else {
            guard let getter, getter(CGMainDisplayID(), &value) == 0 else { return }
        }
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

final class DownloadsWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var known: Set<String>?
    private var pending: DispatchWorkItem?
    private let folder: URL
    private let worker = DispatchQueue(label: "isle.downloads", qos: .utility)
    private let onFinished: (URL) -> Void
    private static let partial: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "opdownload"]

    init(folder: URL? = nil, onFinished: @escaping (URL) -> Void) {
        self.folder = folder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        self.onFinished = onFinished
    }

    /// True when no file is waiting for another size check, i.e. no rescan is scheduled.
    var idle: Bool { worker.sync { watching.isEmpty && pending == nil } }

    func start() {
        worker.async { [weak self] in
            guard let self else { return }
            self.known = self.list().map { Set($0.map(\.lastPathComponent)) }
            let descriptor = open(self.folder.path, O_EVTONLY)
            guard descriptor >= 0 else { return }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: self.worker)
            source.setEventHandler { [weak self] in self?.schedule() }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            self.source = source
        }
    }

    private func list() -> [URL]? {
        try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey], options: [.skipsHiddenFiles])
    }

    private func schedule(after delay: TimeInterval = 1.2) {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.scan() }
        pending = item
        worker.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Sizes seen on the previous scan for files that have not settled yet, and how many scans they have had.
    private var watching: [String: (size: Int, tries: Int)] = [:]
    private static let maxTries = 5

    private func scan() {
        pending = nil
        guard let files = list() else { return }
        let names = Set(files.map(\.lastPathComponent))
        guard let known else {
            self.known = names
            return
        }
        let fresh = files.filter { url in
            let name = url.lastPathComponent
            guard !known.contains(name), !Self.partial.contains(url.pathExtension.lowercased()) else { return false }
            return !Self.partial.contains { names.contains("\(name).\($0)") }
        }
        var settled: [URL] = []
        var waiting: [String: (size: Int, tries: Int)] = [:]
        for url in fresh {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if values?.isDirectory == true {
                settled.append(url)
                continue
            }
            let size = values?.fileSize ?? 0
            let previous = watching[name]
            if let previous, size > 0, previous.size == size {
                settled.append(url)
            } else if (previous?.tries ?? 0) + 1 < Self.maxTries {
                waiting[name] = (size, (previous?.tries ?? 0) + 1)
            }
            // Otherwise give up quietly: an empty or ever-growing file is not a finished download.
        }
        watching = waiting
        self.known = names.subtracting(waiting.keys)
        for url in settled {
            DispatchQueue.main.async { self.onFinished(url) }
        }
        if !waiting.isEmpty { schedule(after: 1) }
    }
}
