import Foundation
import Combine
import WidgetKit

struct HistoryPoint: Identifiable {
    var id: Date { date }
    var date: Date
    var cpu: Double
    var cpuUser: Double
    var cpuSystem: Double
    var memUsed: Double        // GB
    var memFraction: Double
    var systemWatts: Double
    var appsWatts: Double      // CPU energy measured per process
    var gpuWatts: Double
    var batteryPercent: Double?
    var chipTemp: Double?
    var netIn: Double
    var netOut: Double
    var gpuBusy: Double? = nil
    var fanRPM: Double? = nil
}

/// Extra readings shown in the dashboard.
struct Insights: Equatable {
    var fans: [FanInfo] = []
    var gpuBusy: Double?
    var gpuMemory: UInt64 = 0
    var blockers: [WakeBlocker] = []
    var throttledSeconds: Int = 0          // time spent above "Nominal" since Pulse started
    var lastThrottled: Date?
    var hottestState: String = "Nominal"
    var swapInRate: Double = 0             // pages / s
    var swapOutRate: Double = 0
}

/// Samples everything once a second, keeps a few minutes of history,
/// and hands a trimmed snapshot to the desktop widget.
final class Monitor: ObservableObject {
    static let historyLength = 300   // 5 minutes at 1 Hz

    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var history: [HistoryPoint] = []
    @Published private(set) var gpuWatts = 0.0
    @Published private(set) var cpuWatts = 0.0
    @Published private(set) var insights = Insights()
    /// The widgets' design.
    @Published var theme: ThemeKind = ThemeKind(rawValue: UserDefaults.standard.string(forKey: "widgetTheme") ?? "") ?? .standard {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: "widgetTheme")
            lastWidgetReload = .distantPast
            publishForWidget(snapshot)
        }
    }
    /// What the widgets' app list ranks by. Memory by default.
    @Published var listMode: ListMode = ListMode(rawValue: UserDefaults.standard.string(forKey: "widgetListMode") ?? "") ?? .memory {
        didSet {
            UserDefaults.standard.set(listMode.rawValue, forKey: "widgetListMode")
            lastWidgetReload = .distantPast          // let the native widget pick up the change right away
            publishForWidget(snapshot)
        }
    }

    private let system = SystemReader()
    private let processes = ProcessSampler()
    private let gpu = GPUSampler()
    private let temperature = TemperatureReader()
    private let fanReader = FanReader()
    private let network = NetworkSampler()
    private var netRates: [pid_t: (Double, Double)] = [:]
    private var ins = Insights()
    private var lastSwap: (UInt64, UInt64)?
    let batteryHistory = BatteryHistory()
    let memoryHistory = MemoryHistory()
    let aiUsage = AIUsageMonitor()
    private var lastTemps: Thermals?
    private let queue = DispatchQueue(label: "pulse.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var tick = 0
    private var lastWidgetReload = Date.distantPast
    private var disk: (free: UInt64, total: UInt64) = (0, 0)

    let coreSummary: String = {
        func s(_ k: String) -> String? {
            var size = 0; guard sysctlbyname(k, nil, &size, nil, 0) == 0, size > 0 else { return nil }
            var buf = [CChar](repeating: 0, count: size); sysctlbyname(k, &buf, &size, nil, 0); return String(cString: buf)
        }
        func i(_ k: String) -> Int? { var v: Int32 = 0; var sz = 4; return sysctlbyname(k, &v, &sz, nil, 0) == 0 ? Int(v) : nil }
        var parts: [String] = []
        for lvl in 0..<4 {
            guard let n = i("hw.perflevel\(lvl).logicalcpu") else { break }
            parts.append("\(n) \(s("hw.perflevel\(lvl).name") ?? "P\(lvl)")")
        }
        let chip = s("machdep.cpu.brand_string") ?? "Mac"
        return parts.isEmpty ? chip : "\(chip) · " + parts.joined(separator: " + ") + " cores"
    }()

    init() {
        // Prime the delta-based readers so the first real sample is meaningful.
        _ = system.readCPU(); _ = system.readNetwork(); _ = gpu.gpuWatts(); _ = gpu.gpuTimeDeltas()
        _ = processes.sample(gpuWatts: 0, gpuTime: [:])
        disk = system.readDisk()

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.sampleOnce() }
        t.resume()
        timer = t
    }

    private func sampleOnce() {
        tick += 1
        let cpu = system.readCPU()
        let mem = system.readMemory()
        var bat = system.readBattery()
        if tick % 2 == 1 || lastTemps == nil { lastTemps = temperature.read() }   // sensors update slowly; every 2 s is plenty
        let temps = lastTemps
        if bat?.temperatureC == nil, let t = temps?.battery { bat?.temperatureC = t }
        let net = system.readNetwork()
        if tick % 30 == 0 { disk = system.readDisk() }
        let gW = gpu.gpuWatts()
        if tick % 2 == 0 { netRates = network.sample() }
        let result = processes.sample(gpuWatts: gW, gpuTime: gpu.gpuTimeDeltas(), net: netRates)

        // Dashboard extras
        if let g = GPUStats.read() { ins.gpuBusy = g.busy; ins.gpuMemory = g.memory }
        if tick % 2 == 1 { ins.fans = fanReader.read() }
        if tick % 5 == 1 { ins.blockers = SleepBlockers.read() }
        let thermal = SystemReader.thermalLabel()
        if thermal != "Nominal" {
            ins.throttledSeconds += 1; ins.lastThrottled = Date()
            let order = ["Nominal", "Fair", "Serious", "Critical"]
            if (order.firstIndex(of: thermal) ?? 0) > (order.firstIndex(of: ins.hottestState) ?? 0) { ins.hottestState = thermal }
        }
        if let si = mem.swapins, let so = mem.swapouts {
            if let l = lastSwap { ins.swapInRate = Double(si &- l.0); ins.swapOutRate = Double(so &- l.1) }
            lastSwap = (si, so)
        }
        let insightsNow = ins

        var s = Snapshot()
        s.date = Date()
        s.cpu = cpu.total; s.cpuUser = cpu.user; s.cpuSystem = cpu.system; s.perCore = cpu.perCore
        s.loadAverage = system.loadAverage()
        s.memory = mem
        s.battery = bat
        s.apps = result.apps
        s.appsWatts = result.cpuWatts + result.gpuWatts
        s.thermal = thermal
        s.temps = temps
        s.netIn = net.inRate; s.netOut = net.outRate
        s.diskFree = disk.free; s.diskTotal = disk.total
        s.uptime = ProcessInfo.processInfo.systemUptime

        let point = HistoryPoint(date: s.date, cpu: cpu.total, cpuUser: cpu.user, cpuSystem: cpu.system,
                                 memUsed: Double(mem.used) / 1_073_741_824, memFraction: mem.usedFraction,
                                 systemWatts: s.systemWatts, appsWatts: result.cpuWatts, gpuWatts: gW,
                                 batteryPercent: bat?.percent, chipTemp: temps?.chipMax, netIn: net.inRate, netOut: net.outRate,
                                 gpuBusy: ins.gpuBusy, fanRPM: ins.fans.isEmpty ? nil : ins.fans.map(\.rpm).max())

        let tk = tick
        DispatchQueue.main.async {
            var h = self.history
            h.append(point)
            if h.count > Self.historyLength { h.removeFirst(h.count - Self.historyLength) }
            s.cpuHistory = Self.downsample(h.map(\.cpu), to: 40)
            s.powerHistory = Self.downsample(h.map(\.systemWatts), to: 40)
            self.history = h
            self.snapshot = s
            self.batteryHistory.ingest(s)
            self.memoryHistory.ingest(s)
            self.gpuWatts = gW
            self.cpuWatts = result.cpuWatts
            if self.insights != insightsNow { self.insights = insightsNow }
            if tk % 3 == 0 { self.publishForWidget(s) }
        }
    }

    private func publishForWidget(_ s: Snapshot) {
        var w = s
        // Keep the top apps for every list mode so the widget can show any of them.
        let candidates = s.apps.filter(\.isApp)
        var keep: [AppUsage] = []
        for m in ListMode.allCases {
            for a in candidates.sorted(by: { m.value($0) > m.value($1) }).prefix(8) where !keep.contains(where: { $0.id == a.id }) {
                var t = a; t.processes = []; keep.append(t)
            }
        }
        w.apps = keep
        w.listMode = listMode
        w.theme = theme
        w.perCore = []
        queue.async { PulseStore.save(w) }
        // macOS rations widget reloads; asking every 30 s keeps the widget as fresh as the system allows.
        if Date().timeIntervalSince(lastWidgetReload) > 30 {
            lastWidgetReload = Date()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    static func downsample(_ v: [Double], to n: Int) -> [Double] {
        guard v.count > n, n > 0 else { return v }
        let chunk = Double(v.count) / Double(n)
        return (0..<n).map { i in
            let a = Int(Double(i) * chunk), b = max(a + 1, Int(Double(i + 1) * chunk))
            let slice = v[a..<min(b, v.count)]
            return slice.reduce(0, +) / Double(slice.count)
        }
    }
}
