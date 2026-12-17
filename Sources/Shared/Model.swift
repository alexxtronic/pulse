import Foundation

// MARK: - Snapshot shared between the Pulse app and its widget

struct MemoryInfo: Codable, Equatable {
    var total: UInt64 = 0
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var free: UInt64 = 0
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    /// 1 = normal, 2 = warning, 4 = critical (kern.memorystatus_vm_pressure_level)
    var pressure: Int = 1
    var compressedOriginal: UInt64? // how big the compressed data would be uncompressed
    var swapins: UInt64?            // pages read back from swap since startup
    var swapouts: UInt64?           // pages written to swap since startup
    var availableLevel: Int?        // macOS's own "memory free" percentage (kern.memorystatus_level): what it can hand out right away

    /// e.g. 1.8 = memory squeezed to about half its size
    var compressionRatio: Double? {
        guard let o = compressedOriginal, compressed > 0, o > 0 else { return nil }
        return Double(o) / Double(compressed)
    }

    var used: UInt64 { app + wired + compressed }
    var usedFraction: Double { total == 0 ? 0 : min(1, Double(used) / Double(total)) }
    /// Memory load, 0–1: how much of RAM macOS could NOT free up right away. Cached files and data it can
    /// drop count as available, so this stays low until memory is genuinely getting tight.
    var load: Double {
        guard let a = availableLevel else { return usedFraction }
        return min(1, max(0, Double(100 - a) / 100))
    }
    /// What macOS can hand to apps right away, in bytes.
    var available: UInt64 {
        guard let a = availableLevel else { return total > used ? total - used : 0 }
        return UInt64(Double(total) * Double(min(max(a, 0), 100)) / 100)
    }
    var pressureLabel: String {
        switch pressure { case 4: return "Critical"; case 2: return "Elevated"; default: return "Normal" }
    }
}

struct BatteryInfo: Codable, Equatable {
    var percent: Double = 0            // 0–100
    var isCharging = false
    var onAC = false
    var fullyCharged = false
    var minutesRemaining: Int?         // to empty (on battery) or to full (charging)
    var systemWatts: Double = 0        // whole-machine power draw
    var batteryWatts: Double = 0       // + charging, – discharging
    var voltage: Double = 0            // V
    var amperage: Double = 0           // A (signed)
    var cycleCount: Int = 0
    var designCapacity: Int = 0        // mAh
    var maxCapacity: Int = 0           // mAh, current full-charge capacity
    var currentCapacity: Int = 0       // mAh
    var temperatureC: Double?
    var adapterWatts: Int?
    var adapterName: String?
    var adapterVolts: Double?
    var notChargingReason: Int?        // macOS's bitmask; 0 = charging normally
    var chargingThermallyLimited: Bool?
    var condition: String = "Normal"

    var healthPercent: Double { designCapacity == 0 ? 100 : min(100, Double(maxCapacity) / Double(designCapacity) * 100) }
    /// Usable energy when full, in watt-hours.
    var capacityWh: Double { Double(maxCapacity) * max(voltage, 11.0) / 1000 }
}

struct ProcessUsage: Codable, Equatable, Identifiable {
    var id: Int32 { pid }
    var pid: Int32
    var name: String
    var watts: Double
    var cpu: Double          // percent of one core
    var memory: UInt64
}

struct AppUsage: Codable, Equatable, Identifiable {
    var id: String           // bundle path or process name
    var name: String
    var bundlePath: String?
    var iconFile: String?    // PNG cached on disk for the widget
    var watts: Double        // now (last sample)
    var avgWatts: Double     // rolling 60 s average
    var cpu: Double          // percent of one core, summed
    var memory: UInt64       // physical footprint, summed
    var processCount: Int
    var energyUsedWh: Double // since Pulse started watching it
    var isApp: Bool
    var processes: [ProcessUsage] = []
    var diskRead: Double = 0     // bytes / s
    var diskWrite: Double = 0
    var netIn: Double = 0        // bytes / s
    var netOut: Double = 0

    var diskTotal: Double { diskRead + diskWrite }
    var netTotal: Double { netIn + netOut }
}

struct Thermals: Codable, Equatable {
    var chipMax: Double?      // hottest chip sensor, °C
    var chipAvg: Double?
    var battery: Double?
    var ssd: Double?
}

struct Snapshot: Codable, Equatable {
    var date = Date()
    var cpu: Double = 0           // 0–1 total
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var perCore: [Double] = []
    var loadAverage: [Double] = []
    var memory = MemoryInfo()
    var battery: BatteryInfo?
    var apps: [AppUsage] = []
    var appsWatts: Double = 0     // measured CPU/GPU energy of all processes
    var thermal: String = "Nominal"
    var temps: Thermals?
    var listMode: ListMode?       // what the widget's app list shows (chosen in the live widget)
    var theme: ThemeKind?         // widget design (chosen in the live widget)
    var netIn: Double = 0         // bytes / s
    var netOut: Double = 0
    var diskFree: UInt64 = 0
    var diskTotal: UInt64 = 0
    var uptime: TimeInterval = 0
    var cpuHistory: [Double] = []
    var powerHistory: [Double] = []
    var fromApp = true            // false when the widget measured it itself

    /// The best whole-machine power figure available.
    var systemWatts: Double { max(battery?.systemWatts ?? 0, appsWatts) }
}

// MARK: - Shared storage location (real home, also readable from the sandboxed widget)

enum PulseStore {
    static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }
    static var directory: URL { URL(fileURLWithPath: realHome).appendingPathComponent("Library/Application Support/Pulse", isDirectory: true) }
    static var snapshotURL: URL { directory.appendingPathComponent("snapshot.json") }
    static var iconsDirectory: URL { directory.appendingPathComponent("icons", isDirectory: true) }

    static func load() -> Snapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(Snapshot.self, from: data)
    }

    static func save(_ s: Snapshot) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(s) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: snapshotURL, options: .atomic)
    }
}

// MARK: - Formatting

enum Fmt {
    static func bytes(_ b: UInt64, decimals: Int = 1) -> String {
        let gb = Double(b) / 1_073_741_824
        if gb >= 1 { return String(format: "%.\(decimals)f GB", gb) }
        let mb = Double(b) / 1_048_576
        if mb >= 1 { return String(format: "%.0f MB", mb) }
        return String(format: "%.0f KB", Double(b) / 1024)
    }
    static func rate(_ bps: Double) -> String {
        if bps >= 1_048_576 { return String(format: "%.1f MB/s", bps / 1_048_576) }
        if bps >= 1024 { return String(format: "%.0f KB/s", bps / 1024) }
        return String(format: "%.0f B/s", bps)
    }
    static func watts(_ w: Double) -> String {
        if w >= 10 { return String(format: "%.0f W", w) }
        if w >= 0.1 { return String(format: "%.1f W", w) }
        if w >= 0.001 { return String(format: "%.0f mW", w * 1000) }
        return "0 W"
    }
    static func percent(_ f: Double) -> String { String(format: "%.0f%%", f * 100) }
    static func minutes(_ m: Int?) -> String {
        guard let m, m >= 0 else { return "—" }
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }
    static func temp(_ c: Double?) -> String { c.map { String(format: "%.0f°C", $0) } ?? "—" }
    static func duration(_ t: TimeInterval) -> String {
        let d = Int(t) / 86400, h = Int(t) % 86400 / 3600, m = Int(t) % 3600 / 60
        return d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}
