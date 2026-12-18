import AppKit
import CoreAudio
import IOKit
import IOKit.ps
import NookCore

// MARK: - CPU / RAM / GPU

final class SystemStatsMonitor: ObservableObject {
    @Published private(set) var cpu: Double = 0
    @Published private(set) var gpu: Double?
    @Published private(set) var memoryUsed: UInt64 = 0
    @Published private(set) var memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var gpuHistory: [Double] = []
    @Published private(set) var memoryHistory: [Double] = []

    var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }

    private var timer: Timer?
    private var lastTicks: CPUTicks?
    private var users = 0

    /// Reference-counted so several views can ask for updates.
    func start() {
        users += 1
        guard timer == nil else { return }
        sample()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        if let ticks = Self.cpuTicks() {
            if let last = lastTicks { cpu = CPUTicks.usage(from: last, to: ticks) }
            lastTicks = ticks
        }
        if let used = Self.memoryUsed() { memoryUsed = used }
        gpu = Self.gpuUtilization()
        push(&cpuHistory, cpu)
        push(&memoryHistory, memoryFraction)
        if let gpu { push(&gpuHistory, gpu) }
    }

    private func push(_ history: inout [Double], _ value: Double) {
        history.append(value)
        if history.count > 30 { history.removeFirst(history.count - 30) }
    }

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return CPUTicks(user: UInt64(t.0), system: UInt64(t.1), idle: UInt64(t.2), nice: UInt64(t.3))
    }

    /// Roughly what Activity Monitor calls "Memory Used": app memory + wired + compressed.
    static func memoryUsed() -> UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(getpagesize())
        let app = UInt64(stats.internal_page_count) - min(UInt64(stats.internal_page_count), UInt64(stats.purgeable_count))
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
    }

    static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = properties?.takeRetainedValue() as? [String: Any],
               let perf = dict["PerformanceStatistics"] as? [String: Any] {
                let value = (perf["Device Utilization %"] as? NSNumber) ?? (perf["GPU Activity(%)"] as? NSNumber)
                if let value { best = max(best ?? 0, value.doubleValue / 100) }
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return best.map { min(1, max(0, $0)) }
    }
}

// MARK: - Battery

final class BatteryMonitor: ObservableObject {
    @Published private(set) var hasBattery = false
    @Published private(set) var percent: Int = 0
    @Published private(set) var isCharging = false
    @Published private(set) var onAC = false
    /// Minutes until empty (on battery) or full (charging), when macOS knows.
    @Published private(set) var minutesLeft: Int?

    var onPluggedIn: (() -> Void)?
    private var timer: Timer?
    private var started = false

    func start() {
        refresh()
        started = true
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (description["Type"] as? String) == "InternalBattery" else { continue }
            let current = (description["Current Capacity"] as? Int) ?? 0
            let capacity = (description["Max Capacity"] as? Int) ?? 100
            let wasOnAC = onAC
            hasBattery = true
            percent = capacity > 0 ? Int((Double(current) / Double(capacity) * 100).rounded()) : current
            isCharging = (description["Is Charging"] as? Bool) ?? false
            onAC = (description["Power Source State"] as? String) == "AC Power"
            let key = isCharging ? "Time to Full Charge" : "Time to Empty"
            let minutes = (description[key] as? Int) ?? -1
            minutesLeft = minutes > 0 ? minutes : nil
            if started && onAC && !wasOnAC { onPluggedIn?() }
            return
        }
        hasBattery = false
    }
}

// MARK: - Volume

final class VolumeMonitor {
    /// (volume 0...1, muted)
    var onChange: ((Float, Bool) -> Void)?
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var lastVolume: Float?
    private var lastMuted: Bool?
    private var readyAt = Date.distantFuture
    private var listener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?

    func start() {
        listener = { [weak self] _, _ in self?.changed() }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.attach() }
        deviceListener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
        attach()
        readyAt = Date().addingTimeInterval(1.5)
    }

    private func attach() {
        detach()
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr else { return }
        device = id
        for address in watchedAddresses() {
            var addr = address
            if let listener, AudioObjectHasProperty(device, &addr) {
                AudioObjectAddPropertyListenerBlock(device, &addr, DispatchQueue.main, listener)
            }
        }
        lastVolume = readVolume()
        lastMuted = readMuted()
    }

    private func detach() {
        guard device != AudioObjectID(kAudioObjectUnknown) else { return }
        for address in watchedAddresses() {
            var addr = address
            if let listener, AudioObjectHasProperty(device, &addr) {
                AudioObjectRemovePropertyListenerBlock(device, &addr, DispatchQueue.main, listener)
            }
        }
    }

    private func watchedAddresses() -> [AudioObjectPropertyAddress] {
        [kAudioObjectPropertyElementMain, 1, 2].map {
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                       mScope: kAudioDevicePropertyScopeOutput, mElement: $0)
        } + [AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                        mScope: kAudioDevicePropertyScopeOutput,
                                        mElement: kAudioObjectPropertyElementMain)]
    }

    private func changed() {
        let volume = readVolume() ?? 0
        let muted = readMuted() ?? false
        defer { lastVolume = volume; lastMuted = muted }
        guard Date() > readyAt else { return }
        if abs(volume - (lastVolume ?? -1)) > 0.001 || muted != lastMuted {
            onChange?(volume, muted)
        }
    }

    private func readVolume() -> Float? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                     mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            guard AudioObjectHasProperty(device, &address) else { continue }
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr { return value }
        }
        return nil
    }

    private func readMuted() -> Bool? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }
}

// MARK: - Brightness

/// Polls the built-in display's brightness through the private DisplayServices framework.
/// If that framework isn't there, it quietly does nothing.
final class BrightnessMonitor {
    private typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32

    var onChange: ((Float) -> Void)?
    private var getBrightness: GetBrightness?
    private var timer: Timer?
    private var last: Float?

    init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
           let symbol = dlsym(handle, "DisplayServicesGetBrightness") {
            getBrightness = unsafeBitCast(symbol, to: GetBrightness.self)
        }
    }

    func start(displayID: CGDirectDisplayID) {
        guard getBrightness != nil else { return }
        timer?.invalidate()
        last = read(displayID)
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let value = self.read(displayID) else { return }
            if let last = self.last, abs(value - last) > 0.004 { self.onChange?(value) }
            self.last = value
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func read(_ displayID: CGDirectDisplayID) -> Float? {
        guard let getBrightness else { return nil }
        var value: Float = 0
        let id = displayID == 0 ? CGMainDisplayID() : displayID
        return getBrightness(id, &value) == 0 ? value : nil
    }
}
