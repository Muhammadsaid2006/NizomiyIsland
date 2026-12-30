import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics
import Darwin
import Foundation
import IOBluetooth
import IOKit.ps

// UNIFIED HARDWARE & OS ACTION ENGINE (Event-Driven, ~0% Idle CPU)
// Monitors & Controls:
//  1. Power / Charging (0ms IOKit interrupt)
//  2. AirPods & Bluetooth Devices (IOBluetooth connect/disconnect + live Left/Right/Case battery %)
//  3. Native Volume / Mute / Brightness OSD Replacement (CGEventTap NX_SYSDEFINED -> CoreAudio + DisplayServices)
//  4. Audio Output Route Switches + External Volume/Mute changes (CoreAudio property listeners)
//  5. Display Brightness (DisplayServices callbacks + low-overhead delta watcher for Control Center / fallback)
//  6. External Drive / USB Mount & Eject (NSWorkspace notifications)
//  7. Caps Lock state (NSEvent .flagsChanged)
//  8. ~/Downloads file completion watcher (DispatchSource file system monitor)
//  9. On-Demand CPU / Memory / Disk / Uptime sampler (runs ONLY while expanded)

// MARK: - Native Volume & Brightness OSD Interceptor (Swift 6 Sendable Helper)

private final class MediaKeyOSDInterceptor: @unchecked Sendable {
    private let lock = NSLock()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var retryTimer: DispatchSourceTimer?

    private var _enabled: Bool = true
    private var _tapActive: Bool = false
    private var _lastTapVolumeTime: CFAbsoluteTime = 0
    private var _lastTapBrightnessTime: CFAbsoluteTime = 0
    private var _preMuteVolume: Float = 0.5
    private var _swallowedKeyCodes: Set<Int> = []

    private var dsHandle: UnsafeMutableRawPointer?
    private var volumeClickSound: NSSound?

    var onVolumeApplied: (@Sendable (Double, Bool, String) -> Void)?
    var onBrightnessApplied: (@Sendable (Double) -> Void)?
    var onTapStatusChanged: (@Sendable (Bool) -> Void)?

    // NX_KEYTYPE_* constants from IOKit/hidsystem/ev_keymap.h
    private static let nxKeySoundUp: Int = 0
    private static let nxKeySoundDown: Int = 1
    private static let nxKeyBrightnessUp: Int = 2
    private static let nxKeyBrightnessDown: Int = 3
    private static let nxKeyMute: Int = 7

    init(dsHandle: UnsafeMutableRawPointer?) {
        self.dsHandle = dsHandle
        let soundPath = "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff"
        if FileManager.default.fileExists(atPath: soundPath) {
            self.volumeClickSound = NSSound(contentsOfFile: soundPath, byReference: true)
        }
    }

    var isEnabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _enabled }
        set {
            lock.lock()
            _enabled = newValue
            let tap = eventTap
            lock.unlock()

            if newValue {
                if tap == nil {
                    attemptInstallTap()
                } else {
                    CGEvent.tapEnable(tap: tap!, enable: true)
                    updateTapStatus(true)
                }
            } else {
                if let tap = tap {
                    CGEvent.tapEnable(tap: tap, enable: false)
                }
                updateTapStatus(false)
            }
        }
    }

    var isTapActive: Bool {
        lock.lock(); defer { lock.unlock() }; return _tapActive
    }

    var recentlyAdjustedVolume: Bool {
        lock.lock(); defer { lock.unlock() }
        return (CFAbsoluteTimeGetCurrent() - _lastTapVolumeTime) < 0.45
    }

    var recentlyAdjustedBrightness: Bool {
        lock.lock(); defer { lock.unlock() }
        return (CFAbsoluteTimeGetCurrent() - _lastTapBrightnessTime) < 0.55
    }

    func start(enabled: Bool) {
        lock.lock()
        _enabled = enabled
        lock.unlock()

        if enabled {
            attemptInstallTap()
        }

        // Auto-activate tap as soon as user grants Accessibility without requiring app restart
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + 2.5, repeating: 3.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let needTap = self._enabled && self.eventTap == nil
            let existingTap = self.eventTap
            let currentlyEnabled = self._enabled
            self.lock.unlock()

            if needTap {
                self.attemptInstallTap()
            } else if let tap = existingTap, currentlyEnabled, !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                self.updateTapStatus(CGEvent.tapIsEnabled(tap: tap))
            }
        }
        retryTimer = timer
        timer.resume()
    }

    func stop() {
        retryTimer?.cancel()
        retryTimer = nil
        teardownTap()
    }

    private func teardownTap() {
        lock.lock()
        let tap = eventTap
        let src = runLoopSource
        eventTap = nil
        runLoopSource = nil
        _tapActive = false
        lock.unlock()

        if let tap = tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let src = src {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
    }

    private func updateTapStatus(_ active: Bool) {
        lock.lock()
        let changed = (_tapActive != active)
        _tapActive = active
        lock.unlock()
        if changed {
            onTapStatusChanged?(active)
        }
    }

    private func attemptInstallTap() {
        guard AXIsProcessTrusted() else {
            updateTapStatus(false)
            return
        }
        lock.lock()
        if eventTap != nil {
            let active = CGEvent.tapIsEnabled(tap: eventTap!)
            lock.unlock()
            updateTapStatus(active)
            return
        }
        lock.unlock()

        // NX_SYSDEFINED = rawValue 14 (media / volume / brightness special keys)
        let mask: CGEventMask = (1 << 14)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo = userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let interceptor = Unmanaged<MediaKeyOSDInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
                return interceptor.handleEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            updateTapStatus(false)
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        lock.lock()
        self.eventTap = tap
        self.runLoopSource = source
        lock.unlock()

        updateTapStatus(true)
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = eventTap
            let enabled = _enabled
            lock.unlock()
            if let tap = tap, enabled {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type.rawValue == 14 else {
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let enabled = _enabled
        lock.unlock()
        guard enabled else {
            return Unmanaged.passUnretained(event)
        }

        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = Int((data1 & 0xFFFF0000) >> 16)
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isKeyDown = (keyState == 0x0A)
        let isKeyUp = (keyState == 0x0B)

        guard keyCode == Self.nxKeySoundUp ||
              keyCode == Self.nxKeySoundDown ||
              keyCode == Self.nxKeyMute ||
              keyCode == Self.nxKeyBrightnessUp ||
              keyCode == Self.nxKeyBrightnessDown else {
            return Unmanaged.passUnretained(event)
        }

        // Consume matching keyUp for keys we handled on keyDown
        if isKeyUp {
            lock.lock()
            let wasSwallowed = _swallowedKeyCodes.remove(keyCode) != nil
            lock.unlock()
            return wasSwallowed ? nil : Unmanaged.passUnretained(event)
        }

        guard isKeyDown else {
            return Unmanaged.passUnretained(event)
        }

        let mods = nsEvent.modifierFlags
        // If user presses Option + Volume/Brightness (macOS shortcut to open Sound/Display settings), let macOS handle it!
        let optionOnly = mods.contains(.option) && !mods.contains(.shift)
        if optionOnly {
            return Unmanaged.passUnretained(event)
        }

        let fineStep = mods.contains(.option) && mods.contains(.shift)
        let step: Float = fineStep ? (1.0 / 64.0) : (1.0 / 16.0)

        var handled = false
        switch keyCode {
        case Self.nxKeySoundUp:
            handled = adjustVolume(delta: step)
        case Self.nxKeySoundDown:
            handled = adjustVolume(delta: -step)
        case Self.nxKeyMute:
            handled = toggleMute()
        case Self.nxKeyBrightnessUp:
            handled = adjustBrightness(delta: step)
        case Self.nxKeyBrightnessDown:
            handled = adjustBrightness(delta: -step)
        default:
            break
        }

        if handled {
            lock.lock()
            _swallowedKeyCodes.insert(keyCode)
            lock.unlock()
            return nil // Consume event so macOS native OSD does NOT appear
        }

        return Unmanaged.passUnretained(event)
    }

    // MARK: - CoreAudio Hardware Volume / Mute Setters

    private func defaultOutputDevice() -> AudioDeviceID {
        var dev = AudioDeviceID(0)
        var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &dev) == noErr else {
            return 0
        }
        return dev
    }

    private func deviceName(_ dev: AudioDeviceID) -> String {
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

    private func readDeviceVolume(_ dev: AudioDeviceID) -> Float? {
        var vol: Float = 0
        var sz = UInt32(MemoryLayout<Float>.size)
        var vaddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(dev, &vaddr, 0, nil, &sz, &vol) == noErr {
            return min(1, max(0, vol))
        }
        // Fallback: channel 1 scalar
        var caddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: 1
        )
        if AudioObjectGetPropertyData(dev, &caddr, 0, nil, &sz, &vol) == noErr {
            return min(1, max(0, vol))
        }
        return nil
    }

    private func writeDeviceVolume(_ dev: AudioDeviceID, volume: Float) -> Bool {
        var clamped = min(1.0, max(0.0, volume))
        let sz = UInt32(MemoryLayout<Float>.size)

        var vaddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(dev, &vaddr),
           AudioObjectIsPropertySettable(dev, &vaddr, &settable) == noErr,
           settable.boolValue {
            return AudioObjectSetPropertyData(dev, &vaddr, 0, nil, sz, &clamped) == noErr
        }

        // Fallback: stereo channels 1 & 2
        var ok = false
        for ch: UInt32 in [1, 2] {
            var caddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: ch
            )
            var chSettable: DarwinBoolean = false
            if AudioObjectHasProperty(dev, &caddr),
               AudioObjectIsPropertySettable(dev, &caddr, &chSettable) == noErr,
               chSettable.boolValue {
                if AudioObjectSetPropertyData(dev, &caddr, 0, nil, sz, &clamped) == noErr {
                    ok = true
                }
            }
        }
        return ok
    }

    private func readDeviceMute(_ dev: AudioDeviceID) -> Bool {
        var muted: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &muted)
        return muted != 0
    }

    private func writeDeviceMute(_ dev: AudioDeviceID, muted: Bool) -> Bool {
        var val: UInt32 = muted ? 1 : 0
        let sz = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(dev, &addr),
              AudioObjectIsPropertySettable(dev, &addr, &settable) == noErr,
              settable.boolValue else { return false }
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, sz, &val) == noErr
    }

    private func playVolumeFeedbackIfEnabled() {
        let domain = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        let enabled = (domain?["com.apple.sound.beep.feedback"] as? Int) == 1
        guard enabled, let snd = volumeClickSound else { return }
        snd.stop()
        snd.play()
    }

    private func adjustVolume(delta: Float) -> Bool {
        let dev = defaultOutputDevice()
        guard dev != 0, let curVol = readDeviceVolume(dev) else { return false }

        let curMuted = readDeviceMute(dev)
        let nextVol = min(1.0, max(0.0, curVol + delta))

        lock.lock()
        _lastTapVolumeTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()

        guard writeDeviceVolume(dev, volume: nextVol) else { return false }

        var finalMuted = curMuted
        if nextVol <= 0.001 {
            if writeDeviceMute(dev, muted: true) { finalMuted = true }
        } else if curMuted {
            if writeDeviceMute(dev, muted: false) { finalMuted = false }
        }

        if !finalMuted {
            playVolumeFeedbackIfEnabled()
        }

        let name = deviceName(dev)
        onVolumeApplied?(Double(nextVol), finalMuted, name)
        return true
    }

    private func toggleMute() -> Bool {
        let dev = defaultOutputDevice()
        guard dev != 0 else { return false }
        let curVol = readDeviceVolume(dev) ?? 0.5
        let curMuted = readDeviceMute(dev)
        let nextMuted = !curMuted

        lock.lock()
        _lastTapVolumeTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()

        if writeDeviceMute(dev, muted: nextMuted) {
            let effectiveVol = readDeviceVolume(dev) ?? curVol
            onVolumeApplied?(Double(effectiveVol), nextMuted, deviceName(dev))
            return true
        }

        // Fallback for devices without hardware mute flag: toggle volume to 0 / restore
        if curVol > 0.01 {
            lock.lock(); _preMuteVolume = curVol; lock.unlock()
            guard writeDeviceVolume(dev, volume: 0) else { return false }
            onVolumeApplied?(0, true, deviceName(dev))
            return true
        } else {
            lock.lock(); let restore = max(0.15, _preMuteVolume); lock.unlock()
            guard writeDeviceVolume(dev, volume: restore) else { return false }
            onVolumeApplied?(Double(restore), false, deviceName(dev))
            return true
        }
    }

    // MARK: - DisplayServices Hardware Brightness Setter

    private func adjustBrightness(delta: Float) -> Bool {
        guard let h = dsHandle,
              let getSym = dlsym(h, "DisplayServicesGetBrightness"),
              let setSym = dlsym(h, "DisplayServicesSetBrightness") else { return false }

        typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
        typealias SetFn = @convention(c) (UInt32, Float) -> Int32
        let getFn = unsafeBitCast(getSym, to: GetFn.self)
        let setFn = unsafeBitCast(setSym, to: SetFn.self)

        let displayID = CGMainDisplayID()
        var cur: Float = -1
        guard getFn(displayID, &cur) == 0, cur >= 0 else { return false }

        let next = min(1.0, max(0.0, cur + delta))

        lock.lock()
        _lastTapBrightnessTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()

        guard setFn(displayID, next) == 0 else { return false }

        onBrightnessApplied?(Double(next))
        return true
    }
}

// MARK: - Main Hardware Events Engine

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
    var onOSDTapStatusChanged: ((Bool) -> Void)?

    // Power
    private var powerRunLoopSource: CFRunLoopSource?
    private var lastPluggedIn: Bool?
    private var lastPowerChangeTime: CFAbsoluteTime = 0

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

    // Brightness (DisplayServices + ultra-light fallback delta poll)
    private var dsHandle: UnsafeMutableRawPointer?
    private var lastBrightness: Double = -1
    private var brightnessFallbackTimer: Timer?

    // Native OSD Interceptor
    private var osdInterceptor: MediaKeyOSDInterceptor?
    private var replaceNativeOSDEnabled: Bool = true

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

    func start(replaceNativeOSD: Bool) {
        self.replaceNativeOSDEnabled = replaceNativeOSD
        dsHandle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

        startPowerMonitor()
        startBluetoothMonitor()
        startAudioMonitors()
        startBrightnessMonitor()
        startOSDInterceptor()
        startDriveMonitors()
        startCapsLockMonitor()
        startDownloadsWatcher()
    }

    func setReplaceNativeOSD(_ enabled: Bool) {
        replaceNativeOSDEnabled = enabled
        osdInterceptor?.isEnabled = enabled
    }

    var isOSDTapActive: Bool {
        osdInterceptor?.isTapActive ?? false
    }

    func stop() {
        osdInterceptor?.stop()
        osdInterceptor = nil

        brightnessFallbackTimer?.invalidate()
        brightnessFallbackTimer = nil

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

    // MARK: - 0. Native Volume / Brightness OSD Replacement

    private func startOSDInterceptor() {
        let interceptor = MediaKeyOSDInterceptor(dsHandle: dsHandle)
        interceptor.onVolumeApplied = { [weak self] level, muted, devName in
            Task { @MainActor in
                guard let self = self else { return }
                self.lastVolume = level
                self.lastMuted = muted
                self.onVolumeChanged?(VolumeHUDInfo(level: level, isMuted: muted, deviceName: devName))
            }
        }
        interceptor.onBrightnessApplied = { [weak self] level in
            Task { @MainActor in
                guard let self = self else { return }
                self.lastBrightness = level
                self.onBrightnessChanged?(BrightnessHUDInfo(level: level))
            }
        }
        interceptor.onTapStatusChanged = { [weak self] active in
            Task { @MainActor in
                self?.onOSDTapStatusChanged?(active)
            }
        }
        self.osdInterceptor = interceptor
        interceptor.start(enabled: replaceNativeOSDEnabled)
        onOSDTapStatusChanged?(interceptor.isTapActive)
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
        if changed {
            lastPowerChangeTime = CFAbsoluteTimeGetCurrent()
        }
        onPowerUpdate?(info, changed)
    }

    // MARK: - 2. AirPods & Bluetooth Connect / Disconnect + Battery %

    private func startBluetoothMonitor() {
        btConnectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleBluetoothConnected(_:device:))
        )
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

    // MARK: - 3. CoreAudio Output Route + External Volume / Mute HUD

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
            Task { @MainActor in self?.emitExternalVolumeUpdate() }
        }
        volumeBlock = vblk
        AudioObjectAddPropertyListenerBlock(dev, &vaddr, DispatchQueue.main, vblk)

        var maddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let mblk: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.emitExternalVolumeUpdate() }
        }
        muteBlock = mblk
        AudioObjectAddPropertyListenerBlock(dev, &maddr, DispatchQueue.main, mblk)
    }

    private func emitExternalVolumeUpdate() {
        guard currentOutputDeviceID != 0 else { return }
        // Avoid double-triggering right after our own CGEventTap hardware adjustment
        if osdInterceptor?.recentlyAdjustedVolume == true { return }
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

    // MARK: - 4. Display Brightness HUD (DisplayServices Callback + Delta Watcher)

    private func startBrightnessMonitor() {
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
                    eng.checkBrightnessDelta(minStep: 0.015)
                }
            }
        }

        // Ultra-lightweight 0.35s brightness watcher guarantees Control Center slider & fallback keys
        // always trigger the Brightness HUD (threshold 0.025 ignores tiny auto-brightness ambient drifts)
        brightnessFallbackTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkBrightnessDelta(minStep: 0.025)
            }
        }
    }

    private func checkBrightnessDelta(minStep: Double) {
        if osdInterceptor?.recentlyAdjustedBrightness == true { return }
        let b = readBrightness()
        guard b >= 0 else { return }
        if lastBrightness < 0 {
            lastBrightness = b
            return
        }
        // Ignore macOS's automatic AC/battery display brighten/dim shift right after plugging/unplugging charger
        // so the Charging animation is NEVER overwritten by a spurious Brightness HUD!
        if (CFAbsoluteTimeGetCurrent() - lastPowerChangeTime) < 3.5 {
            lastBrightness = b
            return
        }
        if abs(b - lastBrightness) >= minStep {
            lastBrightness = b
            onBrightnessChanged?(BrightnessHUDInfo(level: b))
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
