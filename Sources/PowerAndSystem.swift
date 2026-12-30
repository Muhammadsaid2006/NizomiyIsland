import Foundation
import IOKit.ps
import Darwin

// MARK: - 0ms Hardware IOKit Power Monitor

@MainActor
final class PowerMonitor {
    private var runLoopSource: CFRunLoopSource?
    private let onUpdate: (PowerInfo, Bool) -> Void
    private var lastPluggedIn: Bool?

    init(onUpdate: @escaping (PowerInfo, Bool) -> Void) {
        self.onUpdate = onUpdate
        pushCurrentState(initial: true)

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx = ctx else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                monitor.pushCurrentState(initial: false)
            }
        }, context)?.takeRetainedValue() {
            self.runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    func currentInfo() -> PowerInfo {
        var info = PowerInfo()
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return info }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            let current = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 100
            let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
            info.percent = maxCap > 0 ? Int(round(Double(current) / Double(maxCap) * 100.0)) : current

            let state = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
            info.isPluggedIn = (state == (kIOPSACPowerValue as String))
            info.isCharging = (desc[kIOPIsChargingKeyFallback] as? Bool) ?? (desc[kIOPSIsChargingKey as String] as? Bool) ?? false

            if info.isCharging, let t = desc[kIOPSTimeToFullChargeKey as String] as? Int, t > 0 {
                info.timeRemainingMinutes = t
            } else if !info.isPluggedIn, let t = desc[kIOPSTimeToEmptyKey as String] as? Int, t > 0 {
                info.timeRemainingMinutes = t
            }
            break
        }
        return info
    }

    private let kIOPIsChargingKeyFallback = "Is Charging"

    private func pushCurrentState(initial: Bool) {
        let info = currentInfo()
        let changed = !initial && (lastPluggedIn != nil && lastPluggedIn != info.isPluggedIn)
        lastPluggedIn = info.isPluggedIn
        onUpdate(info, changed)
    }
}

// MARK: - On-Demand System Sampler (runs ONLY while expanded)

final class SystemSampler {
    private var prevUser: UInt64 = 0
    private var prevSys: UInt64 = 0
    private var prevIdle: UInt64 = 0
    private var prevNice: UInt64 = 0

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

        let user = UInt64(cpuLoad.cpu_ticks.0)
        let sys  = UInt64(cpuLoad.cpu_ticks.1)
        let idle = UInt64(cpuLoad.cpu_ticks.2)
        let nice = UInt64(cpuLoad.cpu_ticks.3)

        let dUser = user &- prevUser
        let dSys  = sys  &- prevSys
        let dIdle = idle &- prevIdle
        let dNice = nice &- prevNice

        prevUser = user; prevSys = sys; prevIdle = idle; prevNice = nice

        let total = dUser + dSys + dIdle + dNice
        guard total > 0 else { return 0 }
        return min(100.0, max(0.0, Double(dUser + dSys + dNice) / Double(total) * 100.0))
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
        let pageSize = Double(vm_kernel_page_size)
        let active = Double(stats.active_count)
        let wired = Double(stats.wire_count)
        let compressed = Double(stats.compressor_page_count)
        return (active + wired + compressed) * pageSize / 1_073_741_824.0
    }

    private func readDiskFreeGB() -> Double {
        do {
            let vals = try URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let bytes = vals.volumeAvailableCapacityForImportantUsage {
                return Double(bytes) / 1_000_000_000.0
            }
        } catch {}
        return 0
    }

    private func formatUptime(_ seconds: TimeInterval) -> String {
        let totalMins = Int(seconds) / 60
        let days = totalMins / 1440
        let hours = (totalMins % 1440) / 60
        let mins = totalMins % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }
}
