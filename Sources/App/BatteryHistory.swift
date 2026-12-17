import Foundation
import Combine
import AppKit

/// One app's share of a logged interval.
struct LoggedApp: Codable, Equatable, Identifiable {
    var id: String { name }
    var name: String
    var watts: Double
    var iconFile: String?
}

/// A 20-second slice of battery history.
struct BatteryLogEntry: Codable, Equatable, Identifiable {
    var id: Date { t }
    var t: Date
    var pct: Double
    var watts: Double?          // average whole-Mac draw over the slice (nil = from macOS log, no detail)
    var peakWatts: Double?
    var charging: Bool
    var onAC: Bool
    var cpu: Double?
    var temp: Double?
    var apps: [LoggedApp] = []
    var btemp: Double? = nil      // battery temperature, °C

    var detailed: Bool { watts != nil }
}

/// A stretch where the Mac was asleep (from macOS's power log).
struct SleepSpan: Identifiable, Equatable {
    var id: Date { start }
    var start: Date
    var end: Date
    var pctStart: Double
    var pctEnd: Double
    var darkWakes: Int            // brief background wake-ups during this sleep
    var onAC = false              // went to sleep on the charger
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// One app's share of the battery used since unplugging.
struct AppEnergy: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var iconFile: String?
    var wh: Double
    var percentOfBattery: Double?
}

/// A stretch of unusually high power draw, with what caused it.
struct UsagePeak: Identifiable, Equatable {
    var id: Date { peakTime }
    var start: Date
    var end: Date
    var peakTime: Date
    var peakWatts: Double
    var avgWatts: Double
    var pctStart: Double
    var pctEnd: Double
    var energyWh: Double
    var avgCPU: Double?
    var maxTemp: Double?
    var apps: [LoggedApp]       // averaged over the stretch, highest first
}

/// Records battery level, power draw and the top apps every 20 s, keeps 3 days on disk,
/// backfills from macOS's power log, and finds usage peaks since the last full charge.
final class BatteryHistory: ObservableObject {
    static let interval: TimeInterval = 20

    @Published private(set) var entries: [BatteryLogEntry] = []   // since last full charge
    @Published private(set) var peaks: [UsagePeak] = []
    @Published private(set) var since: Date = Date()
    @Published private(set) var sinceFull = true                  // false if the range starts at an unplug below 100 %
    @Published private(set) var sleeps: [SleepSpan] = []          // since `since`
    @Published private(set) var appEnergy: [AppEnergy] = []       // since `since`, on battery, highest first
    @Published private(set) var awakeDrainPerHour: Double?        // % per hour while awake on battery
    @Published private(set) var detailedSince: Date?              // when Pulse's own detail starts in this range
    var capacityWh: Double = 0
    private var sleepEvents: [(t: Date, kind: String, pct: Double, ac: Bool)] = []
    private var wakeToken: NSObjectProtocol?

    private var log: [BatteryLogEntry] = []                       // Pulse's own detailed log (3 days)
    private var systemPoints: [BatteryLogEntry] = []              // macOS power log (charge only)
    private let fileURL = PulseStore.directory.appendingPathComponent("battery-log.jsonl")
    private let queue = DispatchQueue(label: "pulse.battery-history", qos: .utility)

    // Accumulator for the current slice
    private var accStart: Date?
    private var accWatts: [Double] = []
    private var accCPU: [Double] = []
    private var accTemp: Double?
    private var accApps: [String: (watts: Double, icon: String?)] = [:]
    private var lastBattery: BatteryInfo?
    private var lastSystemRead = Date.distantPast

    init() {
        log = loadLog()
        rebuild()
        refreshSystemLog()
        // macOS writes the sleep it just did to its log; read it shortly after waking.
        wakeToken = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.refreshSystemLog() }
        }
    }

    /// For previews and tests: fixed data, nothing read from or written to disk.
    init(preview: [BatteryLogEntry]) {
        entries = preview
        since = preview.first?.t ?? Date()
        peaks = Self.findPeaks(in: preview.filter(\.detailed))
        lastSystemRead = .distantFuture
    }

    // MARK: Ingest (called once a second on the main thread)

    func ingest(_ s: Snapshot) {
        guard let b = s.battery else { return }
        lastBattery = b
        if b.capacityWh > 0 { capacityWh = b.capacityWh }
        let now = s.date
        if accStart == nil { accStart = now }
        accWatts.append(s.systemWatts)
        accCPU.append(s.cpu)
        if let t = s.temps?.chipMax { accTemp = max(accTemp ?? 0, t) }
        for a in s.apps where a.watts > 0.005 {
            let cur = accApps[a.name]
            accApps[a.name] = ((cur?.watts ?? 0) + a.watts, a.iconFile ?? cur?.icon)
        }
        if let start = accStart, now.timeIntervalSince(start) >= Self.interval { flush(b, at: now) }
        if now.timeIntervalSince(lastSystemRead) > 30 * 60 { refreshSystemLog() }
    }

    private func flush(_ b: BatteryInfo, at now: Date) {
        let n = Double(max(accWatts.count, 1))
        let apps = accApps.map { LoggedApp(name: $0.key, watts: $0.value.watts / n, iconFile: $0.value.icon) }
            .sorted { $0.watts > $1.watts }.prefix(5)
        let e = BatteryLogEntry(t: now, pct: b.percent, watts: accWatts.reduce(0, +) / n, peakWatts: accWatts.max(),
                                charging: b.isCharging, onAC: b.onAC, cpu: accCPU.reduce(0, +) / n, temp: accTemp, apps: Array(apps),
                                btemp: b.temperatureC)
        accStart = nil; accWatts = []; accCPU = []; accTemp = nil; accApps = [:]
        log.append(e)
        let cutoff = now.addingTimeInterval(-3 * 86400)
        if let first = log.first, first.t < cutoff { log.removeAll { $0.t < cutoff }; queue.async { [log, fileURL] in Self.rewrite(log, to: fileURL) } }
        else { queue.async { [fileURL] in Self.append(e, to: fileURL) } }
        rebuild()
    }

    // MARK: Disk

    private static let enc: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
    private static let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()

    private func loadLog() -> [BatteryLogEntry] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let cutoff = Date().addingTimeInterval(-3 * 86400)
        return text.split(separator: "\n").compactMap { try? Self.dec.decode(BatteryLogEntry.self, from: Data($0.utf8)) }
            .filter { $0.t > cutoff }.sorted { $0.t < $1.t }
    }

    private static func append(_ e: BatteryLogEntry, to url: URL) {
        guard var data = try? enc.encode(e) else { return }
        data.append(0x0A)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd(); try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func rewrite(_ all: [BatteryLogEntry], to url: URL) {
        var data = Data()
        for e in all { if let d = try? enc.encode(e) { data.append(d); data.append(0x0A) } }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: macOS power log backfill ("Using Batt (Charge:87%)" on every sleep/wake/assertion event)

    private func refreshSystemLog() {
        lastSystemRead = Date()
        queue.async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            p.arguments = ["-g", "log"]
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            let points = Self.parsePowerLog(text)
            let events = Self.parseSleepEvents(text)
            DispatchQueue.main.async { self?.systemPoints = points; self?.sleepEvents = events; self?.rebuild() }
        }
    }

    static func parsePowerLog(_ text: String) -> [BatteryLogEntry] {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let cutoff = Date().addingTimeInterval(-3 * 86400)
        guard let re = try? NSRegularExpression(pattern: #"Using (AC|Batt|BATT) ?\(Charge: ?(\d+)"#) else { return [] }
        var out: [BatteryLogEntry] = []
        for line in text.split(separator: "\n") where line.contains("Charge") {
            let s = String(line)
            guard s.count > 25, let t = df.date(from: String(s.prefix(25))), t > cutoff else { continue }
            let ns = s as NSString
            guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { continue }
            let src = ns.substring(with: m.range(at: 1)), pct = Double(ns.substring(with: m.range(at: 2))) ?? 0
            let ac = src == "AC"
            out.append(BatteryLogEntry(t: t, pct: pct, watts: nil, peakWatts: nil, charging: ac && pct < 100, onAC: ac, cpu: nil, temp: nil))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// Sleep, Wake and DarkWake lines: "2026-12-14 07:37:52 -0500 DarkWake   ... Using BATT (Charge:62%) 45 secs"
    static func parseSleepEvents(_ text: String) -> [(t: Date, kind: String, pct: Double, ac: Bool)] {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let cutoff = Date().addingTimeInterval(-3 * 86400)
        let re = try? NSRegularExpression(pattern: #"Charge: ?(\d+)"#)
        var out: [(Date, String, Double, Bool)] = []
        for line in text.split(separator: "\n") {
            guard line.count > 46 else { continue }
            let s = String(line)
            let kind = s.dropFirst(26).prefix(20).trimmingCharacters(in: .whitespaces)
            guard kind == "Sleep" || kind == "Wake" || kind == "DarkWake",
                  let t = df.date(from: String(s.prefix(25))), t > cutoff else { continue }
            let ns = s as NSString
            let pct = re?.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)).flatMap { Double(ns.substring(with: $0.range(at: 1))) } ?? -1
            out.append((t, kind, pct, s.contains("Using AC")))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// Each sleep runs from "Sleep" until the next full "Wake"; DarkWakes in between are counted.
    static func sleepSpans(_ ev: [(t: Date, kind: String, pct: Double, ac: Bool)], from: Date) -> [SleepSpan] {
        var spans: [SleepSpan] = []
        var open: SleepSpan?
        for e in ev where e.t >= from.addingTimeInterval(-12 * 3600) {
            switch e.kind {
            case "Sleep":
                if open == nil { open = SleepSpan(start: e.t, end: e.t, pctStart: e.pct, pctEnd: e.pct, darkWakes: 0, onAC: e.ac) }
            case "DarkWake":
                open?.darkWakes += 1
            default:   // Wake
                if var o = open { o.end = e.t; if e.pct >= 0 { o.pctEnd = e.pct }; spans.append(o); open = nil }
            }
        }
        return spans.filter { $0.end > from && $0.duration > 60 }
    }

    // MARK: Range since last full charge, and peaks

    private func rebuild() {
        var all = log
        // macOS points fill in wherever Pulse wasn't recording (gaps over 2 minutes).
        if !systemPoints.isEmpty {
            let pulseTimes = log.map(\.t)
            for p in systemPoints {
                let i = pulseTimes.insertionIndex(of: p.t)
                let near = [i - 1, i].compactMap { pulseTimes.indices.contains($0) ? pulseTimes[$0] : nil }
                if !near.contains(where: { abs($0.timeIntervalSince(p.t)) < 120 }) { all.append(p) }
            }
            all.sort { $0.t < $1.t }
        }
        if let b = lastBattery {
            all.append(BatteryLogEntry(t: Date(), pct: b.percent, watts: nil, peakWatts: nil, charging: b.isCharging, onAC: b.onAC, cpu: nil, temp: nil))
        }
        guard !all.isEmpty else { entries = []; peaks = []; return }

        // Start at the most recent moment the battery was full (≥ 99 %) before running down;
        // if it never got there, at the most recent unplug.
        var startIndex = 0
        var foundFull = false
        if let lastFull = all.lastIndex(where: { $0.pct >= 99 }) {
            // Use the last full point that is followed by discharging (the moment you unplugged at 100 %).
            startIndex = lastFull; foundFull = true
        } else if let unplug = all.indices.reversed().first(where: { $0 > 0 && !all[$0].onAC && all[$0 - 1].onAC }) {
            startIndex = unplug - 1
        }
        // If it's sitting at 100 % on power right now, show the last couple of hours instead of an empty chart.
        var range = Array(all[startIndex...])
        if range.count < 3 { range = all.filter { $0.t > Date().addingTimeInterval(-2 * 3600) } }
        since = range.first?.t ?? Date()
        sinceFull = foundFull
        entries = range
        let detailed = range.filter(\.detailed)
        peaks = Self.findPeaks(in: detailed)
        detailedSince = detailed.first?.t
        sleeps = Self.sleepSpans(sleepEvents, from: since)

        // Battery used per app since unplugging (each logged slice is 20 s).
        var totals: [String: (Double, String?)] = [:]
        for e in detailed where !e.onAC {
            for a in e.apps { let c = totals[a.name]; totals[a.name] = ((c?.0 ?? 0) + a.watts * Self.interval / 3600, a.iconFile ?? c?.1) }
        }
        appEnergy = totals.map { AppEnergy(name: $0.key, iconFile: $0.value.1, wh: $0.value.0,
                                           percentOfBattery: capacityWh > 0 ? $0.value.0 / capacityWh * 100 : nil) }
            .filter { $0.wh > 0.005 }.sorted { $0.wh > $1.wh }

        // Drain rate while awake on battery: consecutive detailed slices only (no sleep gaps).
        var drop = 0.0, time = 0.0
        for (a, b) in zip(detailed, detailed.dropFirst()) where !a.onAC && !b.onAC {
            let dt = b.t.timeIntervalSince(a.t)
            guard dt < 120 else { continue }
            drop += a.pct - b.pct; time += dt
        }
        awakeDrainPerHour = time >= 600 && drop > 0 ? drop / (time / 3600) : nil
    }

    static func findPeaks(in e: [BatteryLogEntry]) -> [UsagePeak] {
        let usable = e.filter { !$0.onAC }
        guard usable.count >= 6 else { return [] }
        let w = usable.map { $0.watts ?? 0 }
        // 1-minute smoothing
        let smooth = w.indices.map { i -> Double in
            let lo = max(0, i - 1), hi = min(w.count - 1, i + 1)
            return w[lo...hi].reduce(0, +) / Double(hi - lo + 1)
        }
        let median = smooth.sorted()[smooth.count / 2]
        let threshold = max(median * 1.5, median + 4, 8)

        // Contiguous stretches above the threshold, merged when < 2 min apart.
        var segments: [ClosedRange<Int>] = []
        var i = 0
        while i < smooth.count {
            if smooth[i] >= threshold {
                var j = i
                while j + 1 < smooth.count && smooth[j + 1] >= threshold * 0.85 { j += 1 }
                if let last = segments.last, usable[i].t.timeIntervalSince(usable[last.upperBound].t) < 120 {
                    segments[segments.count - 1] = last.lowerBound...j
                } else {
                    segments.append(i...j)
                }
                i = j + 1
            } else { i += 1 }
        }

        var peaks: [UsagePeak] = segments.map { seg in
            let slice = Array(usable[seg])
            let top = seg.max { (usable[$0].peakWatts ?? 0) < (usable[$1].peakWatts ?? 0) } ?? seg.lowerBound
            var appTotals: [String: (Double, String?)] = [:]
            for s in slice { for a in s.apps { let c = appTotals[a.name]; appTotals[a.name] = ((c?.0 ?? 0) + a.watts, a.iconFile ?? c?.1) } }
            let n = Double(slice.count)
            let apps = appTotals.map { LoggedApp(name: $0.key, watts: $0.value.0 / n, iconFile: $0.value.1) }.sorted { $0.watts > $1.watts }
            let start = slice.first!.t.addingTimeInterval(-interval)
            let avg = slice.compactMap(\.watts).reduce(0, +) / n
            let cpus = slice.compactMap(\.cpu)
            return UsagePeak(start: start, end: slice.last!.t, peakTime: usable[top].t,
                             peakWatts: usable[top].peakWatts ?? usable[top].watts ?? avg, avgWatts: avg,
                             pctStart: slice.first!.pct, pctEnd: slice.last!.pct,
                             energyWh: avg * slice.last!.t.timeIntervalSince(start) / 3600,
                             avgCPU: cpus.isEmpty ? nil : cpus.reduce(0, +) / Double(cpus.count),
                             maxTemp: slice.compactMap(\.temp).max(), apps: Array(apps.prefix(5)))
        }
        // Keep the 8 most significant, shown in time order.
        peaks = Array(peaks.sorted { $0.energyWh > $1.energyWh }.prefix(8)).sorted { $0.peakTime < $1.peakTime }
        return peaks
    }

    /// The detailed slice closest to a moment (for clicking a non-peak spot).
    func entry(near t: Date) -> BatteryLogEntry? {
        entries.min { abs($0.t.timeIntervalSince(t)) < abs($1.t.timeIntervalSince(t)) }
    }

    var summary: (drop: Double, duration: TimeInterval, avgWatts: Double?) {
        guard let f = entries.first, let l = entries.last else { return (0, 0, nil) }
        let w = entries.filter { !$0.onAC }.compactMap(\.watts)
        return (f.pct - l.pct, l.t.timeIntervalSince(f.t), w.isEmpty ? nil : w.reduce(0, +) / Double(w.count))
    }
}

extension Array where Element == Date {
    /// Binary search: first index whose element is ≥ t.
    func insertionIndex(of t: Date) -> Int {
        var lo = 0, hi = count
        while lo < hi { let mid = (lo + hi) / 2; if self[mid] < t { lo = mid + 1 } else { hi = mid } }
        return lo
    }
}
