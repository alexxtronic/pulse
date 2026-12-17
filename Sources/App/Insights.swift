import Foundation
import IOKit
import IOKit.pwr_mgt

// MARK: - Fans (System Management Controller)

struct FanInfo: Equatable, Identifiable {
    var id: Int
    var rpm: Double
    var minRPM: Double
    var maxRPM: Double
    /// 0 when stopped, 1 at full speed
    var level: Double { rpm < 1 ? 0 : min(1, max(0, (rpm - minRPM) / max(maxRPM - minRPM, 1))) }
}

final class FanReader {
    private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0, cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0, attributes: UInt8 = 0, pad0: UInt8 = 0, pad1: UInt8 = 0, pad2: UInt8 = 0 }
    private struct Param {   // matches the SMC driver's 80-byte SMCKeyData_t
        var key: UInt32 = 0; var vers = Version(); var pLimit = PLimit(); var keyInfo = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, command: UInt8 = 0; var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }
    private var conn: io_connect_t = 0
    private var limits: [Int: (Double, Double)] = [:]
    private var count: Int?

    init() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return }
        defer { IOObjectRelease(svc) }
        if IOServiceOpen(svc, mach_task_self_, 0, &conn) != KERN_SUCCESS { conn = 0 }
    }
    deinit { if conn != 0 { IOServiceClose(conn) } }

    private static func code(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    private func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard conn != 0 else { return nil }
        func call(_ p: inout Param) -> Bool {
            var out = Param(); var size = MemoryLayout<Param>.stride
            let ok = IOConnectCallStructMethod(conn, 2, &p, MemoryLayout<Param>.stride, &out, &size) == KERN_SUCCESS
            p = out; return ok && out.result == 0
        }
        var info = Param(); info.key = Self.code(key); info.command = 9
        guard call(&info) else { return nil }
        var val = Param(); val.key = Self.code(key); val.keyInfo = info.keyInfo; val.command = 5
        guard call(&val) else { return nil }
        let t = info.keyInfo.dataType
        let type = String(bytes: [UInt8(t >> 24), UInt8(t >> 16 & 255), UInt8(t >> 8 & 255), UInt8(t & 255)], encoding: .ascii) ?? ""
        let bytes = withUnsafeBytes(of: val.bytes) { Array($0.prefix(Int(info.keyInfo.dataSize))) }
        return (type, bytes)
    }

    private func number(_ key: String) -> Double? {
        guard let (type, b) = read(key) else { return nil }
        switch type {
        case "flt ": return b.count == 4 ? Double(b.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }) : nil
        case "fpe2": return b.count == 2 ? Double((UInt16(b[0]) << 8) | UInt16(b[1])) / 4 : nil
        case "ui8 ": return b.first.map(Double.init)
        case "ui16": return b.count == 2 ? Double((UInt16(b[0]) << 8) | UInt16(b[1])) : nil
        default: return nil
        }
    }

    func read() -> [FanInfo] {
        if count == nil { count = number("FNum").map { Int($0) } ?? 0 }
        return (0..<(count ?? 0)).compactMap { i in
            if limits[i] == nil { limits[i] = (number("F\(i)Mn") ?? 0, number("F\(i)Mx") ?? 0) }
            guard let rpm = number("F\(i)Ac"), let l = limits[i] else { return nil }
            return FanInfo(id: i, rpm: rpm, minRPM: l.0, maxRPM: l.1)
        }
    }
}

// MARK: - GPU busy % and memory

enum GPUStats {
    static func read() -> (busy: Double, memory: UInt64)? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var result: (Double, UInt64)?
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            guard let stats = IORegistryEntryCreateCFProperty(svc, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let busy = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            let mem = (stats["In use system memory"] as? NSNumber)?.uint64Value ?? 0
            result = (busy / 100, mem)
        }
        return result
    }
}

// MARK: - What's keeping the Mac awake

struct WakeBlocker: Identifiable, Equatable {
    var id: String { "\(pid)-\(name)-\(kind)" }
    var pid: Int32
    var process: String
    var name: String          // the app's own reason, e.g. "Handoff" or "Playing video"
    var kind: String          // "Stops the Mac sleeping" / "Keeps the display on"
    var since: Date?
    var isSystem: Bool
}

enum SleepBlockers {
    static func read() -> [WakeBlocker] {
        var ref: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess, let dict = ref?.takeRetainedValue() as? [AnyHashable: Any] else { return [] }
        var out: [WakeBlocker] = []
        for (_, value) in dict {
            for a in (value as? [[String: Any]]) ?? [] {
                let type = (a["AssertionTrueType"] as? String) ?? (a["AssertType"] as? String) ?? ""
                let kind: String
                switch type {
                case "PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion": kind = "Stops the Mac sleeping"
                case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion": kind = "Keeps the display on"
                default: continue
                }
                guard (a["AssertLevel"] as? Int ?? 255) > 0 else { continue }
                let process = (a["Process Name"] as? String) ?? "pid \(a["AssertPID"] ?? "?")"
                var name = (a["HumanReadableReason"] as? String) ?? (a["AssertName"] as? String) ?? ""
                if name == "Powerd - Prevent sleep while display is on" { name = "The display is on" }
                let system = ["powerd", "kernel_task", "coreaudiod", "WindowServer"].contains(process)
                out.append(WakeBlocker(pid: Int32((a["AssertPID"] as? Int) ?? 0), process: process, name: name, kind: kind,
                                       since: a["AssertStartWhen"] as? Date, isSystem: system))
            }
        }
        return out.sorted { ($0.isSystem ? 1 : 0, $0.since ?? .distantFuture) < ($1.isSystem ? 1 : 0, $1.since ?? .distantFuture) }
    }
}

// MARK: - Network traffic per process (nettop)

final class NetworkSampler {
    private var last: [pid_t: (UInt64, UInt64)] = [:]
    private var lastTime: Date?

    /// Bytes per second in and out for each process since the previous call.
    func sample() -> [pid_t: (Double, Double)] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        p.arguments = ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        var now: [pid_t: (UInt64, UInt64)] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").dropFirst() {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count >= 3, let dot = cols[0].lastIndex(of: "."),
                  let pid = pid_t(cols[0][cols[0].index(after: dot)...]),
                  let i = UInt64(cols[1]), let o = UInt64(cols[2]) else { continue }
            now[pid] = (i, o)
        }
        let t = Date()
        defer { last = now; lastTime = t }
        guard let lt = lastTime else { return [:] }
        let dt = max(t.timeIntervalSince(lt), 0.2)
        var rates: [pid_t: (Double, Double)] = [:]
        for (pid, v) in now {
            guard let p = last[pid] else { continue }
            let di = v.0 >= p.0 ? Double(v.0 - p.0) : 0, dout = v.1 >= p.1 ? Double(v.1 - p.1) : 0
            if di > 0 || dout > 0 { rates[pid] = (di / dt, dout / dt) }
        }
        return rates
    }
}
