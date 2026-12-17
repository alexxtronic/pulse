import Foundation
import Darwin
import IOKit
import IOKit.ps

/// Reads machine-wide metrics: CPU, memory, battery, network, disk.
/// Stateful only for CPU ticks and network counters (it needs deltas).
final class SystemReader {
    private var lastTicks: [[UInt32]] = []   // per core: user, system, idle, nice
    private var lastNet: (inB: UInt64, outB: UInt64, t: Date)?

    // MARK: CPU

    struct CPUSample { var total = 0.0, user = 0.0, system = 0.0, perCore: [Double] = [] }

    func readCPU() -> CPUSample {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return CPUSample() }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }

        var ticks: [[UInt32]] = []
        for i in 0..<Int(count) {
            let base = i * Int(CPU_STATE_MAX)
            ticks.append([UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])])
        }
        defer { lastTicks = ticks }
        guard lastTicks.count == ticks.count else { return CPUSample(perCore: Array(repeating: 0, count: ticks.count)) }

        var s = CPUSample()
        var tu = 0.0, ts = 0.0, tt = 0.0
        for (now, old) in zip(ticks, lastTicks) {
            let u = Double(now[0] &- old[0]) + Double(now[3] &- old[3])
            let sy = Double(now[1] &- old[1])
            let idle = Double(now[2] &- old[2])
            let tot = u + sy + idle
            s.perCore.append(tot > 0 ? (u + sy) / tot : 0)
            tu += u; ts += sy; tt += tot
        }
        if tt > 0 { s.user = tu / tt; s.system = ts / tt; s.total = (tu + ts) / tt }
        return s
    }

    /// Two samples a short moment apart (used by the widget when Pulse isn't running).
    func readCPUBlocking(interval: TimeInterval = 0.3) -> CPUSample {
        _ = readCPU(); Thread.sleep(forTimeInterval: interval); return readCPU()
    }

    func loadAverage() -> [Double] {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? l : []
    }

    // MARK: Memory

    func readMemory() -> MemoryInfo {
        var m = MemoryInfo()
        m.total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
        }
        if kr == KERN_SUCCESS {
            let page = UInt64(vm_kernel_page_size)
            let internalPages = UInt64(stats.internal_page_count), purgeable = UInt64(stats.purgeable_count)
            m.app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
            m.wired = UInt64(stats.wire_count) * page
            m.compressed = UInt64(stats.compressor_page_count) * page
            m.cached = (UInt64(stats.external_page_count) + purgeable) * page
            m.compressedOriginal = UInt64(stats.total_uncompressed_pages_in_compressor) * page
            m.swapins = UInt64(stats.swapins); m.swapouts = UInt64(stats.swapouts)
            m.free = m.total > m.used + m.cached ? m.total - m.used - m.cached : UInt64(stats.free_count) * page
        }
        var swap = xsw_usage(); var len = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &len, nil, 0) == 0 { m.swapUsed = swap.xsu_used; m.swapTotal = swap.xsu_total }
        var level: Int32 = 1; len = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &len, nil, 0) == 0 { m.pressure = Int(level) }
        var avail: Int32 = 0; len = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_level", &avail, &len, nil, 0) == 0, avail > 0 { m.availableLevel = Int(avail) }
        return m
    }

    // MARK: Battery

    func readBattery() -> BatteryInfo? {
        var b = BatteryInfo()
        var found = false

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                      (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
                found = true
                let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0, mx = d[kIOPSMaxCapacityKey] as? Int ?? 100
                b.percent = mx > 0 ? Double(cur) / Double(mx) * 100 : 0
                b.isCharging = d[kIOPSIsChargingKey] as? Bool ?? false
                b.onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
                b.fullyCharged = d[kIOPSIsChargedKey] as? Bool ?? false
                let key = b.isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
                if let t = d[key] as? Int, t >= 0, !(b.onAC && !b.isCharging) { b.minutesRemaining = t }
                if let h = d["BatteryHealthCondition"] as? String, !h.isEmpty { b.condition = h }
                else if let h = d[kIOPSBatteryHealthKey] as? String { b.condition = h == "Good" ? "Normal" : h }
            }
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let d = props?.takeRetainedValue() as? [String: Any] {
                found = true
                let nested = d["BatteryData"] as? [String: Any] ?? [:]
                func int(_ k: String) -> Int? {
                    if let n = (d[k] ?? nested[k]) as? NSNumber { return Int(truncatingIfNeeded: Int64(bitPattern: n.uint64Value)) }
                    return nil
                }
                b.voltage = Double(int("Voltage") ?? 0) / 1000
                b.amperage = Double(int("InstantAmperage") ?? int("Amperage") ?? 0) / 1000
                b.batteryWatts = b.voltage * b.amperage
                b.cycleCount = int("CycleCount") ?? 0
                b.designCapacity = int("DesignCapacity") ?? 0
                b.maxCapacity = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity") ?? 0
                b.currentCapacity = int("AppleRawCurrentCapacity") ?? 0
                if let t = int("Temperature") ?? int("VirtualTemperature"), t > 0 { b.temperatureC = Double(t) / 100 }
                if b.onAC, let a = d["AdapterDetails"] as? [String: Any] {
                    if let w = a["Watts"] as? Int, w > 0 { b.adapterWatts = w }
                    if let n = a["Name"] as? String, !n.trimmingCharacters(in: .whitespaces).isEmpty { b.adapterName = n.trimmingCharacters(in: .whitespaces) }
                    else if let n = a["Description"] as? String { b.adapterName = n }
                    if let v = a["AdapterVoltage"] as? Int, v > 0 { b.adapterVolts = Double(v) / 1000 }
                }
                if let c = d["ChargerData"] as? [String: Any] {
                    b.notChargingReason = c["NotChargingReason"] as? Int
                    if let t = c["TimeChargingThermallyLimited"] as? Int { b.chargingThermallyLimited = t > 0 }
                }
                if let tel = d["PowerTelemetryData"] as? [String: Any], let load = (tel["SystemLoad"] as? NSNumber)?.doubleValue, load > 0 {
                    b.systemWatts = load / 1000
                } else {
                    b.systemWatts = b.amperage < 0 ? -b.batteryWatts : 0
                }
            }
        }
        return found ? b : nil
    }

    // MARK: Network & disk

    func readNetwork() -> (inRate: Double, outRate: Double) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0) }
        defer { freeifaddrs(ifaddr) }
        var inB: UInt64 = 0, outB: UInt64 = 0
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            let name = String(cString: a.pointee.ifa_name)
            if a.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), !name.hasPrefix("lo"),
               let data = a.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                inB += UInt64(data.pointee.ifi_ibytes); outB += UInt64(data.pointee.ifi_obytes)
            }
            p = a.pointee.ifa_next
        }
        let now = Date()
        defer { lastNet = (inB, outB, now) }
        guard let last = lastNet else { return (0, 0) }
        let dt = now.timeIntervalSince(last.t)
        guard dt > 0, inB >= last.inB, outB >= last.outB else { return (0, 0) }   // counter wrapped: skip one sample
        return (Double(inB - last.inB) / dt, Double(outB - last.outB) / dt)
    }

    func readDisk() -> (free: UInt64, total: UInt64) {
        let url = URL(fileURLWithPath: "/")
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return (UInt64(v?.volumeAvailableCapacityForImportantUsage ?? 0), UInt64(v?.volumeTotalCapacity ?? 0))
    }

    static func thermalLabel() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

// MARK: - Temperatures (Apple silicon HID thermal sensors; no admin rights needed)

final class TemperatureReader {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyProp = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloat = @convention(c) (AnyObject, Int32) -> Double

    private var copyEvent: CopyEvent?
    private var getFloat: GetFloat?
    private var sensors: [(name: String, service: AnyObject)] = []
    private var client: AnyObject?

    init() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return }
        func sym<T>(_ n: String, _ t: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: t) } }
        guard let create = sym("IOHIDEventSystemClientCreate", Create.self),
              let setMatching = sym("IOHIDEventSystemClientSetMatching", SetMatching.self),
              let copyServices = sym("IOHIDEventSystemClientCopyServices", CopyServices.self),
              let copyProp = sym("IOHIDServiceClientCopyProperty", CopyProp.self),
              let c = create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        copyEvent = sym("IOHIDServiceClientCopyEvent", CopyEvent.self)
        getFloat = sym("IOHIDEventGetFloatValue", GetFloat.self)
        client = c
        _ = setMatching(c, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)   // temperature sensors
        let services = copyServices(c)?.takeRetainedValue() as? [AnyObject] ?? []
        // Keep one service per relevant sensor name; macOS lists most sensors several times.
        var seen = Set<String>()
        sensors = services.compactMap { s in
            guard let name = copyProp(s, "Product" as CFString)?.takeRetainedValue() as? String, !seen.contains(name) else { return nil }
            let n = name.lowercased()
            guard n.contains("tdie") || n.contains("mtr temp") || n.contains("soc") || n.contains("battery")
                    || n.contains("nand") || n.contains("ssd") else { return nil }
            seen.insert(name)
            return (name, s)
        }
    }

    func read() -> Thermals? {
        guard let copyEvent, let getFloat, !sensors.isEmpty else { return nil }
        var chip: [Double] = [], battery: [Double] = [], ssd: [Double] = []
        for s in sensors {
            guard let e = copyEvent(s.service, 15, 0, 0)?.takeRetainedValue() else { continue }   // 15 = temperature event
            let v = getFloat(e, 15 << 16)
            guard v > 5, v < 130 else { continue }   // skip uncalibrated / placeholder sensors
            let n = s.name.lowercased()
            if n.contains("tdie") || n.contains("mtr temp") || n.contains("soc") { chip.append(v) }
            else if n.contains("battery") { battery.append(v) }
            else if n.contains("nand") || n.contains("ssd") { ssd.append(v) }
        }
        func avg(_ a: [Double]) -> Double? { a.isEmpty ? nil : a.reduce(0, +) / Double(a.count) }
        guard !chip.isEmpty || !battery.isEmpty else { return nil }
        return Thermals(chipMax: chip.max(), chipAvg: avg(chip), battery: avg(battery), ssd: avg(ssd))
    }
}
