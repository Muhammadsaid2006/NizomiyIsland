import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics
import Darwin
import Foundation
import IOBluetooth
import IOKit.ps

// UNIFIED HARDWARE & OS ACTION ENGINE (Event-Driven, ~0% Idle CPU)
// Monitors:
//  1. Power / Charging (0ms IOKit interrupt)
//  2. AirPods & Bluetooth Devices (IOBluetooth connect/disconnect + live Left/Right/Case battery %)
//  3. Audio Output Route Switches + Volume / Mute (CoreAudio property listeners)
//  4. Display Brightness (DisplayServicesRegisterForBrightnessChangeNotifications)
//  5. External Drive / USB Mount & Eject (NSWorkspace notifications)
//  6. Caps Lock state (NSEvent .flagsChanged)
//  7. ~/Downloads file completion watcher (DispatchSource file system monitor)
//  8. On-Demand CPU / Memory / Disk / Uptime sampler (runs ONLY while expanded)

@MainActor
final class HardwareEventsEngine: NSObject {
    // Callbacks
    var onPowerUpdate: ((PowerInfo, Bool) -> Void)?
    var onBluetoothEvent: ((BluetoothDeviceAlert) -> Void)?
    var onAudioRouteChanged: ((String, DeviceCategory) -> Void)?
    var onVolumeChanged: ((VolumeHUDInfo) -> Void)?
    var onBrightnessChanged: ((BrightnessHUDInfo) -> Void)?
    var onCapsLockChanged: ((Bool) -> Void)?
    var onDriveEvent: ((DriveHUDInfo) -> Void)?
    var onDownloadFinished: ((DownloadHUDInfo) -> Void)?

    // Power
    private var powerRunLoopSource: CFRunLoopSource?
    private var lastPluggedIn: Bool?

    // Bluetooth
    private var btConnectNotification: IOBluetoothUserNotification?
    private var btDisconnectNotifications: [String: IOBluetoothUserNotification] = [:]

    // CoreAudio
    private var currentOutputDeviceID: AudioDeviceID = 0
    private var lastOutputDeviceName: String = ""
    private var lastVolume: Double = -1
    private var lastMuted: Bool = false
    private var defaultDeviceBlock: AudioObjectPropertyListenerBlock?
    private var volumeBlock: AudioObjectPropertyListenerBlock?
    private var muteBlock: AudioObjectPropertyListenerBlock?

    // Brightness (DisplayServices private framework)
    private var dsHandle: UnsafeMutableRawPointer?
    private var lastBrightness: Double = -1

    // Caps Lock
    private var flagsGlobalMonitor: Any?
    private var flagsLocalMonitor: Any?
    private var lastCapsLock: Bool = false

    // Downloads Watcher
    private var downloadsDirFD: Int32 = -1
    private var downloadsSource: DispatchSourceFileSystemObject?
    private var knownDownloadFiles: Set<String> = []

    // System Sampler
    private let sampler = SystemSampler()

    func start() {
        startPowerMonitor()
        startBluetoothMonitor()
        startAudioMonitors()
        startBrightnessMonitor()
        startDriveMonitors()
        startCapsLockMonitor()
        startDownloadsWatcher()
    }

    func stop() {
        if let src = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            powerRunLoopSource = nil
        }
        btConnectNotification?.unregister()
        btConnectNotification = nil
        for (_, n) in btDisconnectNotifications { n.unregister() }
        btDisconnectNotifications.removeAll()

        detachDeviceAudioListeners()
        if let blk = defaultDeviceBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, blk)
            defaultDeviceBlock = nil
        }

        if let m = flagsGlobalMonitor { NSEvent.removeMonitor(m) }
        if let m = flagsLocalMonitor { NSEvent.removeMonitor(m) }

        downloadsSource?.cancel()
        downloadsSource = nil
        if downloadsDirFD >= 0 { close(downloadsDirFD); downloadsDirFD = -1 }

        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func sampleSystemStats() -> SystemStats {
        sampler.sample()
    }

    // MARK: - 1. Power / 0ms Charging Monitor (IOKit)

    private func startPowerMonitor() {
        pushPowerState(initial: true)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ptr in
            guard let ptr = ptr else { return }
            let eng = Unmanaged<HardwareEventsEngine>.fromOpaque(ptr).takeUnretainedValue()
            Task { @MainActor in eng.pushPowerState(initial: false) }
        }, ctx)?.takeRetainedValue() {
            powerRunLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        }
    }

    private func pushPowerState(initial: Bool) {
        var info = PowerInfo()
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
                let cur = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 100
                let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
                info.percent = maxCap > 0 ? Int(round(Double(cur) / Double(maxCap) * 100.0)) : cur
                let state = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
                info.isPluggedIn = (state == (kIOPSACPowerValue as String))
                info.isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
                if info.isCharging, let t = desc[kIOPSTimeToFullChargeKey as String] as? Int, t > 0 {
                    info.timeRemainingMinutes = t
                } else if !info.isPluggedIn, let t = desc[kIOPSTimeToEmptyKey as String] as? Int, t > 0 {
                    info.timeRemainingMinutes = t
                }
                break
            }
        }
        let changed = !initial && (lastPluggedIn != nil && lastPluggedIn != info.isPluggedIn)
        lastPluggedIn = info.isPluggedIn
        onPowerUpdate?(info, changed)
    }

    // MARK: - 2. AirPods & Bluetooth Connect / Disconnect + Battery %

    private func startBluetoothMonitor() {
        btConnectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleBluetoothConnected(_:device:))
        )
        // Also watch disconnects for any currently connected paired devices
        if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
            for dev in paired where dev.isConnected() {
                registerDisconnect(for: dev)
            }
        }
    }

    private func registerDisconnect(for device: IOBluetoothDevice) {
        let addr = device.addressString ?? UUID().uuidString
        btDisconnectNotifications[addr]?.unregister()
        if let n = device.register(forDisconnectNotification: self, selector: #selector(handleBluetoothDisconnected(_:device:))) {
            btDisconnectNotifications[addr] = n
        }
    }

    @objc private func handleBluetoothConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        registerDisconnect(for: device)
        let name = device.name ?? "Bluetooth Device"
        let addr = device.addressString ?? ""
        let cod = device.classOfDevice
        let category = inferDeviceCategory(name: name, cod: cod)

        // Emit immediate connect alert, then enrich with AirPods Left/Right/Case battery % asynchronously
        let immediate = BluetoothDeviceAlert(name: name, address: addr, category: category, connected: true)
        onBluetoothEvent?(immediate)

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.7) { [weak self] in
            let enriched = Self.fetchBluetoothBatteryDetails(name: name, address: addr, fallbackCategory: category)
            Task { @MainActor in
                if enriched.batteryLeft != nil || enriched.batteryRight != nil || enriched.batteryMain != nil {
                    self?.onBluetoothEvent?(enriched)
                }
            }
        }
    }

    @objc private func handleBluetoothDisconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let addr = device.addressString ?? ""
        btDisconnectNotifications[addr]?.unregister()
        btDisconnectNotifications.removeValue(forKey: addr)

        let name = device.name ?? "Bluetooth Device"
        let category = inferDeviceCategory(name: name, cod: device.classOfDevice)
        onBluetoothEvent?(BluetoothDeviceAlert(name: name, address: addr, category: category, connected: false))
    }

    private nonisolated static func fetchBluetoothBatteryDetails(
        name: String,
        address: String,
        fallbackCategory: DeviceCategory
    ) -> BluetoothDeviceAlert {
        var alert = BluetoothDeviceAlert(name: name, address: address, category: fallbackCategory, connected: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPBluetoothDataType", "-json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()

            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let btArr = root["SPBluetoothDataType"] as? [[String: Any]] else { return alert }

            let normAddr = address.uppercased().replacingOccurrences(of: "-", with: ":")

            for entry in btArr {
                guard let connected = entry["device_connected"] as? [[String: Any]] else { continue }
                for devWrap in connected {
                    for (devName, rawProps) in devWrap {
                        guard let props = rawProps as? [String: Any] else { continue }
                        let devAddr = ((props["device_address"] as? String) ?? "").uppercased().replacingOccurrences(of: "-", with: ":")
                        if devName == name || (!normAddr.isEmpty && devAddr == normAddr) {
                            let minor = (props["device_minorType"] as? String) ?? ""
                            let pid = (props["device_productID"] as? String) ?? ""
                            alert.category = inferDeviceCategory(name: devName, minorType: minor, productID: pid)
                            alert.batteryMain = parsePercentString(props["device_batteryLevelMain"] as? String)
                            alert.batteryLeft = parsePercentString(props["device_batteryLevelLeft"] as? String)
                            alert.batteryRight = parsePercentString(props["device_batteryLevelRight"] as? String)
                            alert.batteryCase = parsePercentString(props["device_batteryLevelCase"] as? String)
                            return alert
                        }
                    }
                }
            }
        } catch {}
        return alert
    }

    private nonisolated static func parsePercentString(_ raw: String?) -> Int? {
        guard let raw = raw else { return nil }
        let digits = raw.filter { $0.isNumber }
        return Int(digits)
    }

    // MARK: - 3. CoreAudio Output Route + Volume / Mute HUD

    private func startAudioMonitors() {
        refreshOutputDevice(notifyRouteChange: false)

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshOutputDevice(notifyRouteChange: true)
            }
        }
        defaultDeviceBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
    }

    private func detachDeviceAudioListeners() {
        guard currentOutputDeviceID != 0 else { return }
        if let vb = volumeBlock {
            var vaddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(currentOutputDeviceID, &vaddr, DispatchQueue.main, vb)
            volumeBlock = nil
        }
        if let mb = muteBlock {
            var maddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(currentOutputDeviceID, &maddr, DispatchQueue.main, mb)
            muteBlock = nil
        }
    }

    private func refreshOutputDevice(notifyRouteChange: Bool) {
        var dev = AudioDeviceID(0)
        var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &dev) == noErr,
              dev != 0 else { return }

        let name = readAudioDeviceName(dev)
        let changed = (dev != currentOutputDeviceID && currentOutputDeviceID != 0)

        if dev != currentOutputDeviceID {
            detachDeviceAudioListeners()
            currentOutputDeviceID = dev
            attachDeviceAudioListeners(dev)
        }

        lastOutputDeviceName = name
        let (vol, muted) = readVolumeAndMute(dev)
        lastVolume = vol
        lastMuted = muted

        if notifyRouteChange && changed && !name.isEmpty {
            let cat = inferDeviceCategory(name: name)
            onAudioRouteChanged?(name, cat == .bluetooth ? .speaker : cat)
        }
    }

    private func attachDeviceAudioListeners(_ dev: AudioDeviceID) {
        var vaddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let vblk: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.emitVolumeUpdate() }
        }
        volumeBlock = vblk
        AudioObjectAddPropertyListenerBlock(dev, &vaddr, DispatchQueue.main, vblk)

        var maddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let mblk: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.emitVolumeUpdate() }
        }
        muteBlock = mblk
        AudioObjectAddPropertyListenerBlock(dev, &maddr, DispatchQueue.main, mblk)
    }

    private func emitVolumeUpdate() {
        guard currentOutputDeviceID != 0 else { return }
        let (vol, muted) = readVolumeAndMute(currentOutputDeviceID)
        if abs(vol - lastVolume) > 0.005 || muted != lastMuted {
            lastVolume = vol
            lastMuted = muted
            onVolumeChanged?(VolumeHUDInfo(level: vol, isMuted: muted, deviceName: lastOutputDeviceName))
        }
    }

    private func readAudioDeviceName(_ dev: AudioDeviceID) -> String {
        var unmanaged: Unmanaged<CFString>?
        var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let res = withUnsafeMutablePointer(to: &unmanaged) { ptr in
            AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, ptr)
        }
        guard res == noErr, let cf = unmanaged?.takeRetainedValue() else { return "Audio Output" }
        return cf as String
    }

    private func readVolumeAndMute(_ dev: AudioDeviceID) -> (Double, Bool) {
        var vol: Float = 0.5
        var vsz = UInt32(MemoryLayout<Float>.size)
        var vaddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(dev, &vaddr, 0, nil, &vsz, &vol) != noErr {
            vol = max(0, Float(lastVolume))
        }

        var muted: UInt32 = 0
        var msz = UInt32(MemoryLayout<UInt32>.size)
        var maddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectGetPropertyData(dev, &maddr, 0, nil, &msz, &muted)
        return (Double(min(1, max(0, vol))), muted != 0)
    }

    // MARK: - 4. Display Brightness HUD (Event-Driven via DisplayServices)

    private func startBrightnessMonitor() {
        dsHandle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
        guard let h = dsHandle else { return }

        lastBrightness = readBrightness()

        if let regSym = dlsym(h, "DisplayServicesRegisterForBrightnessChangeNotifications") {
            typealias Callback = @convention(c) (UnsafeMutableRawPointer?, Double) -> Void
            typealias RegFn = @convention(c) (UInt32, UnsafeMutableRawPointer?, Callback) -> Int32
            let regFn = unsafeBitCast(regSym, to: RegFn.self)
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            _ = regFn(CGMainDisplayID(), ctx) { ptr, _ in
                guard let ptr = ptr else { return }
                let eng = Unmanaged<HardwareEventsEngine>.fromOpaque(ptr).takeUnretainedValue()
                Task { @MainActor in
                    let b = eng.readBrightness()
                    if b >= 0 && abs(b - eng.lastBrightness) > 0.005 {
                        eng.lastBrightness = b
                        eng.onBrightnessChanged?(BrightnessHUDInfo(level: b))
                    }
                }
            }
        }
    }

    func readBrightness() -> Double {
        guard let h = dsHandle, let sym = dlsym(h, "DisplayServicesGetBrightness") else { return -1 }
        typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
        let fn = unsafeBitCast(sym, to: GetFn.self)
        var val: Float = -1
        guard fn(CGMainDisplayID(), &val) == 0 else { return -1 }
        return Double(min(1, max(0, val)))
    }

    // MARK: - 5. External Drive / USB Mount & Unmount

    private func startDriveMonitors() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(handleDriveMounted(_:)), name: NSWorkspace.didMountNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleDriveUnmounted(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
    }

    @objc private func handleDriveMounted(_ note: Notification) {
        guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
        let name = (note.userInfo?["NSWorkspaceVolumeLocalizedNameKey"] as? String) ?? url.lastPathComponent
        onDriveEvent?(DriveHUDInfo(name: name, path: url.path, mounted: true))
    }

    @objc private func handleDriveUnmounted(_ note: Notification) {
        guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
        let name = (note.userInfo?["NSWorkspaceVolumeLocalizedNameKey"] as? String) ?? url.lastPathComponent
        onDriveEvent?(DriveHUDInfo(name: name, path: url.path, mounted: false))
    }

    // MARK: - 6. Caps Lock HUD

    private func startCapsLockMonitor() {
        lastCapsLock = NSEvent.modifierFlags.contains(.capsLock)
        let handler: (NSEvent) -> Void = { [weak self] event in
            let caps = event.modifierFlags.contains(.capsLock)
            Task { @MainActor in
                guard let self = self, caps != self.lastCapsLock else { return }
                self.lastCapsLock = caps
                self.onCapsLockChanged?(caps)
            }
        }
        flagsGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler)
        flagsLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
            handler(e)
            return e
        }
    }

    // MARK: - 7. ~/Downloads Completion Watcher (0% Polling via DispatchSource)

    private func startDownloadsWatcher() {
        guard let dlURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        knownDownloadFiles = Set((try? FileManager.default.contentsOfDirectory(atPath: dlURL.path)) ?? [])

        let fd = open(dlURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        downloadsDirFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .global(qos: .utility))
        src.setEventHandler { [weak self] in
            Task { @MainActor in
                self?.checkDownloadsDelta(at: dlURL)
            }
        }
        downloadsSource = src
        src.resume()
    }

    private func checkDownloadsDelta(at dlURL: URL) {
        let current = Set((try? FileManager.default.contentsOfDirectory(atPath: dlURL.path)) ?? [])
        let added = current.subtracting(knownDownloadFiles)
        knownDownloadFiles = current

        let partialExts = [".crdownload", ".download", ".part", ".tmp", ".opdownload"]
        for name in added {
            if name.hasPrefix(".") || name.hasPrefix("_tmp") { continue }
            let lower = name.lowercased()
            if partialExts.contains(where: { lower.hasSuffix($0) }) { continue }
            let fullPath = dlURL.appendingPathComponent(name).path
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: fullPath, isDirectory: &isDir), !isDir.boolValue {
                onDownloadFinished?(DownloadHUDInfo(fileName: name, filePath: fullPath))
                break
            }
        }
    }
}

// MARK: - On-Demand System Stats Sampler

final class SystemSampler {
    private var prevUser: UInt64 = 0, prevSys: UInt64 = 0, prevIdle: UInt64 = 0, prevNice: UInt64 = 0

    func sample() -> SystemStats {
        var stats = SystemStats()
        stats.ramTotalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        stats.cpuPercent = readCPU()
        stats.ramUsedGB = readRAMUsedGB()
        stats.diskFreeGB = readDiskFreeGB()
        stats.uptimeText = formatUptime(ProcessInfo.processInfo.systemUptime)
        return stats
    }

    private func readCPU() -> Double {
        var size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        var cpuLoad = host_cpu_load_info_data_t()
        let result = withUnsafeMutablePointer(to: &cpuLoad) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }

        let u = UInt64(cpuLoad.cpu_ticks.0), s = UInt64(cpuLoad.cpu_ticks.1)
        let i = UInt64(cpuLoad.cpu_ticks.2), n = UInt64(cpuLoad.cpu_ticks.3)
        let du = u &- prevUser, ds = s &- prevSys, di = i &- prevIdle, dn = n &- prevNice
        prevUser = u; prevSys = s; prevIdle = i; prevNice = n

        let tot = du + ds + di + dn
        guard tot > 0 else { return 0 }
        return min(100.0, max(0.0, Double(du + ds + dn) / Double(tot) * 100.0))
    }

    private func readRAMUsedGB() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let res = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard res == KERN_SUCCESS else { return 0 }
        let ps = Double(vm_kernel_page_size)
        return (Double(stats.active_count) + Double(stats.wire_count) + Double(stats.compressor_page_count)) * ps / 1_073_741_824.0
    }

    private func readDiskFreeGB() -> Double {
        if let vals = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let bytes = vals.volumeAvailableCapacityForImportantUsage {
            return Double(bytes) / 1_000_000_000.0
        }
        return 0
    }

    private func formatUptime(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let d = mins / 1440, h = (mins % 1440) / 60, m = mins % 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }
}
