import Foundation
import AppKit
import Darwin
import IOKit

// MARK: - GPU: total GPU power (IOReport "Energy Model") + per-process GPU time (AGX user clients)

final class GPUSampler {
    private typealias CopyGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias CreateSub = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
    private typealias CreateSamples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias SamplesDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias GetInt = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias GetStr = @convention(c) (CFDictionary) -> Unmanaged<CFString>?

    private var createSamples: CreateSamples?
    private var delta: SamplesDelta?
    private var getInt: GetInt?
    private var chName: GetStr?
    private var unitLabel: GetStr?
    private var sub: OpaquePointer?
    private var subbed: CFMutableDictionary?
    private var lastSample: CFDictionary?
    private var lastSampleTime = Date()
    private var lastGPUTime: [pid_t: UInt64] = [:]

    init() {
        guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return }
        func sym<T>(_ n: String, _ t: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: t) } }
        guard let copyGroup = sym("IOReportCopyChannelsInGroup", CopyGroup.self),
              let createSub = sym("IOReportCreateSubscription", CreateSub.self) else { return }
        createSamples = sym("IOReportCreateSamples", CreateSamples.self)
        delta = sym("IOReportCreateSamplesDelta", SamplesDelta.self)
        getInt = sym("IOReportSimpleGetIntegerValue", GetInt.self)
        chName = sym("IOReportChannelGetChannelName", GetStr.self)
        unitLabel = sym("IOReportChannelGetUnitLabel", GetStr.self)
        guard let ch = copyGroup("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let m = CFDictionaryCreateMutableCopy(nil, 0, ch) else { return }
        var out: Unmanaged<CFMutableDictionary>?
        sub = createSub(nil, m, &out, 0, nil)
        subbed = out?.takeRetainedValue()
    }

    /// Whole-GPU power in watts since the previous call.
    func gpuWatts() -> Double {
        guard let sub, let subbed, let createSamples, let delta, let getInt, let chName,
              let now = createSamples(sub, subbed, nil)?.takeRetainedValue() else { return 0 }
        let t = Date()
        defer { lastSample = now; lastSampleTime = t }
        guard let last = lastSample, let d = delta(last, now, nil)?.takeRetainedValue() as NSDictionary?,
              let items = d["IOReportChannels"] as? [NSDictionary] else { return 0 }
        let dt = max(t.timeIntervalSince(lastSampleTime), 0.05)
        var joules = 0.0
        for item in items {
            guard let name = chName(item)?.takeUnretainedValue() as String?, name == "GPU Energy" else { continue }
            let v = Double(getInt(item, 0))
            switch unitLabel?(item)?.takeUnretainedValue() as String? ?? "nJ" {
            case "mJ": joules += v / 1e3
            case "uJ", "µJ": joules += v / 1e6
            default: joules += v / 1e9
            }
        }
        return joules / dt
    }

    /// GPU busy time per pid (nanoseconds) since the previous call.
    func gpuTimeDeltas() -> [pid_t: UInt64] {
        var totals: [pid_t: UInt64] = [:]
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iter) }
        while case let accel = IOIteratorNext(iter), accel != 0 {
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(accel, kIOServicePlane, &children) == KERN_SUCCESS {
                while case let child = IOIteratorNext(children), child != 0 {
                    if let creator = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                       let usage = IORegistryEntryCreateCFProperty(child, "AppUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]],
                       let pidStr = creator.split(separator: ",").first?.split(separator: " ").last, let pid = pid_t(pidStr) {
                        let sum = usage.reduce(UInt64(0)) { $0 + ((($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value) ?? 0) }
                        totals[pid, default: 0] += sum
                    }
                    IOObjectRelease(child)
                }
                IOObjectRelease(children)
            }
            IOObjectRelease(accel)
        }
        defer { lastGPUTime = totals }
        var out: [pid_t: UInt64] = [:]
        for (pid, t) in totals { if let old = lastGPUTime[pid], t > old { out[pid] = t - old } }
        return out
    }
}

// MARK: - Per-process energy, CPU and memory, grouped into apps

private typealias RespFn = @convention(c) (pid_t) -> pid_t
private let responsibleFor: RespFn? = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: RespFn.self) }

final class ProcessSampler {
    private struct Prev { var energy: UInt64; var cpu: UInt64; var start: UInt64; var diskR: UInt64; var diskW: UInt64 }
    private struct Meta { var start: UInt64; var path: String; var name: String; var group: String }
    private struct GroupInfo { var name: String; var bundlePath: String?; var iconFile: String?; var isApp: Bool }

    private var prev: [pid_t: Prev] = [:]
    private var meta: [pid_t: Meta] = [:]
    private var groups: [String: GroupInfo] = [:]
    private var energyWh: [String: Double] = [:]
    private var wattHistory: [String: [Double]] = [:]
    private var lastTime = Date()
    private let timebase: Double = { var tb = mach_timebase_info(); mach_timebase_info(&tb); return Double(tb.numer) / Double(tb.denom) }()
    private let ownPid = getpid()

    struct Result { var apps: [AppUsage]; var cpuWatts: Double; var gpuWatts: Double }

    /// `net`: bytes/s in and out per process, from NetworkSampler.
    func sample(gpuWatts: Double, gpuTime: [pid_t: UInt64], net: [pid_t: (Double, Double)] = [:]) -> Result {
        let now = Date()
        let dt = max(now.timeIntervalSince(lastTime), 0.05)
        lastTime = now

        var pids = [pid_t](repeating: 0, count: 8192)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let gpuTotal = Double(gpuTime.values.reduce(0, +))

        struct Acc { var watts = 0.0, cpu = 0.0, mem: UInt64 = 0, energyJ = 0.0, dr = 0.0, dw = 0.0, ni = 0.0, no = 0.0, procs: [ProcessUsage] = [] }
        var acc: [String: Acc] = [:]
        var seen = Set<pid_t>()
        var cpuWattsTotal = 0.0

        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var ri = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard ok == 0 else { continue }
            seen.insert(pid)
            let cpuNow = ri.ri_user_time + ri.ri_system_time
            let start = ri.ri_proc_start_abstime

            if meta[pid]?.start != start { meta[pid] = makeMeta(pid: pid, start: start) }
            guard let m = meta[pid] else { continue }

            var watts = 0.0, cpu = 0.0, joules = 0.0, dr = 0.0, dw = 0.0
            if let p = prev[pid], p.start == start {
                dr = Double(ri.ri_diskio_bytesread &- p.diskR) / dt
                dw = Double(ri.ri_diskio_byteswritten &- p.diskW) / dt
                if dr < 0 || dr > 1e11 { dr = 0 }
                if dw < 0 || dw > 1e11 { dw = 0 }
                joules = Double(ri.ri_energy_nj &- p.energy) / 1e9
                if joules < 0 || joules > 1e4 { joules = 0 }
                watts = joules / dt
                cpu = Double(cpuNow &- p.cpu) * timebase / 1e9 / dt * 100
            }
            prev[pid] = Prev(energy: ri.ri_energy_nj, cpu: cpuNow, start: start, diskR: ri.ri_diskio_bytesread, diskW: ri.ri_diskio_byteswritten)
            cpuWattsTotal += watts

            // Attribute GPU power by share of GPU time.
            if gpuTotal > 0, let g = gpuTime[pid] {
                let gw = gpuWatts * Double(g) / gpuTotal
                watts += gw; joules += gw * dt
            }

            var a = acc[m.group, default: Acc()]
            a.watts += watts; a.cpu += cpu; a.mem += ri.ri_phys_footprint; a.energyJ += joules
            a.dr += dr; a.dw += dw
            if let n = net[pid] { a.ni += n.0; a.no += n.1 }
            a.procs.append(ProcessUsage(pid: pid, name: m.name, watts: watts, cpu: cpu, memory: ri.ri_phys_footprint))
            acc[m.group] = a
        }
        prev = prev.filter { seen.contains($0.key) }
        meta = meta.filter { seen.contains($0.key) }

        var apps: [AppUsage] = []
        for (id, a) in acc {
            guard let g = groups[id] else { continue }
            energyWh[id, default: 0] += a.energyJ / 3600
            var h = wattHistory[id, default: []]
            h.append(a.watts); if h.count > 60 { h.removeFirst(h.count - 60) }
            wattHistory[id] = h
            apps.append(AppUsage(id: id, name: g.name, bundlePath: g.bundlePath, iconFile: g.iconFile,
                                 watts: a.watts, avgWatts: h.reduce(0, +) / Double(h.count),
                                 cpu: a.cpu, memory: a.mem, processCount: a.procs.count,
                                 energyUsedWh: energyWh[id] ?? 0, isApp: g.isApp,
                                 processes: a.procs.sorted { $0.watts > $1.watts },
                                 diskRead: a.dr, diskWrite: a.dw, netIn: a.ni, netOut: a.no))
        }
        for id in wattHistory.keys where acc[id] == nil { wattHistory[id] = nil }
        apps.sort { $0.avgWatts > $1.avgWatts }
        return Result(apps: apps, cpuWatts: cpuWattsTotal, gpuWatts: gpuWatts)
    }

    private func path(of pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
    }

    private func procName(_ pid: pid_t, path: String) -> String {
        if !path.isEmpty { return (path as NSString).lastPathComponent }
        var buf = [CChar](repeating: 0, count: 256)
        proc_name(pid, &buf, UInt32(buf.count))
        let s = String(cString: buf)
        return s.isEmpty ? "pid \(pid)" : s
    }

    private func makeMeta(pid: pid_t, start: UInt64) -> Meta {
        let p = path(of: pid)
        let name = procName(pid, path: p)
        var resp = responsibleFor?(pid) ?? pid
        if resp <= 0 { resp = pid }
        let rPath = resp == pid ? p : path(of: resp)

        let group: String
        if let bundle = Self.outermostApp(rPath) ?? Self.outermostApp(p) {
            group = bundle
            if groups[group] == nil { groups[group] = makeAppGroup(bundle) }
        } else {
            let rName = resp == pid ? name : procName(resp, path: rPath)
            group = "proc:" + rName
            if groups[group] == nil { groups[group] = GroupInfo(name: rName, bundlePath: nil, iconFile: nil, isApp: false) }
        }
        return Meta(start: start, path: p, name: name, group: group)
    }

    static func outermostApp(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    private func makeAppGroup(_ bundle: String) -> GroupInfo {
        let b = Bundle(path: bundle)
        let name = (b?.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
            ?? (b?.infoDictionary?["CFBundleDisplayName"] as? String)
            ?? (b?.infoDictionary?["CFBundleName"] as? String)
            ?? FileManager.default.displayName(atPath: bundle).replacingOccurrences(of: ".app", with: "")
        return GroupInfo(name: name, bundlePath: bundle, iconFile: Self.cacheIcon(for: bundle), isApp: true)
    }

    static func cacheIcon(for bundle: String) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: PulseStore.iconsDirectory, withIntermediateDirectories: true)
        let safe = bundle.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: " ", with: "-")
        let url = PulseStore.iconsDirectory.appendingPathComponent(String(safe.suffix(120)) + ".png")
        if fm.fileExists(atPath: url.path) { return url.path }
        let icon = NSWorkspace.shared.icon(forFile: bundle)
        let px = 64
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        try? png.write(to: url, options: .atomic)
        return url.path
    }
}
