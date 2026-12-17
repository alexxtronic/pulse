import Foundation
import Combine

/// One app's memory in a logged slice.
struct MemLoggedApp: Codable, Equatable, Identifiable {
    var id: String { name }
    var name: String
    var bytes: Double
    var iconFile: String?
}

/// A 20-second slice of memory history.
struct MemoryLogEntry: Codable, Equatable, Identifiable {
    var id: Date { t }
    var t: Date
    var used: Double            // bytes, averaged over the slice
    var peak: Double            // bytes, highest in the slice
    var total: Double
    var pressure: Int           // highest in the slice: 1 normal, 2 elevated, 4 critical
    var swap: Double            // swap in use, bytes
    var compressed: Double      // bytes held by the compressor
    var apps: [MemLoggedApp]    // top 12 by memory, highest first

    var fraction: Double { total > 0 ? used / total : 0 }
    func bytes(of name: String) -> Double? { apps.first { $0.name == name }?.bytes }
}

/// An app's change in memory between before a spike and its peak.
struct MemGrowth: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var iconFile: String?
    var before: Double?         // nil = not among the top apps before (it was small or not running)
    var after: Double
    var delta: Double { after - (before ?? 0) }
}

/// A stretch where memory use jumped, with what caused it.
struct MemorySpike: Identifiable, Equatable {
    var id: Date { peakTime }
    var start: Date
    var end: Date
    var peakTime: Date
    var baseTime: Date
    var peakUsed: Double
    var baseUsed: Double
    var total: Double
    var maxPressure: Int
    var swapDelta: Double
    var compressedDelta: Double
    var grew: [MemGrowth]          // apps that grew, most first
    var topAtPeak: [MemLoggedApp]

    var rise: Double { peakUsed - baseUsed }
}

/// Records memory use and the top apps every 20 s, keeps a day on disk,
/// and finds the spikes in the last 5 hours.
final class MemoryHistory: ObservableObject {
    static let interval: TimeInterval = 20
    static let range: TimeInterval = 5 * 3600

    @Published private(set) var entries: [MemoryLogEntry] = []   // last 5 hours
    @Published private(set) var spikes: [MemorySpike] = []

    private var log: [MemoryLogEntry] = []
    private let fileURL = PulseStore.directory.appendingPathComponent("memory-log.jsonl")
    private let queue = DispatchQueue(label: "pulse.memory-history", qos: .utility)
    private static let keep: TimeInterval = 24 * 3600

    private var accStart: Date?
    private var accUsed: [Double] = []
    private var accPressure = 1
    private var accApps: [String: (bytes: Double, icon: String?)] = [:]
    private var lastRebuild = Date.distantPast

    init() {
        log = loadLog()
        rebuild()
    }

    /// For previews and tests: fixed data, nothing read from or written to disk.
    init(preview: [MemoryLogEntry]) {
        log = preview
        entries = preview
        spikes = Self.findSpikes(in: preview)
        fileless = true
    }
    private var fileless = false

    // MARK: Ingest (once a second, main thread)

    func ingest(_ s: Snapshot) {
        let m = s.memory
        guard m.total > 0 else { return }
        let now = s.date
        if accStart == nil { accStart = now }
        accUsed.append(Double(m.used))
        accPressure = max(accPressure, m.pressure)
        for a in s.apps where a.memory > 0 {
            let cur = accApps[a.name]
            accApps[a.name] = ((cur?.bytes ?? 0) + Double(a.memory), a.iconFile ?? cur?.icon)
        }
        if let start = accStart, now.timeIntervalSince(start) >= Self.interval { flush(m, at: now) }
    }

    private func flush(_ m: MemoryInfo, at now: Date) {
        let n = Double(max(accUsed.count, 1))
        let apps = accApps.map { MemLoggedApp(name: $0.key, bytes: $0.value.bytes / n, iconFile: $0.value.icon) }
            .sorted { $0.bytes > $1.bytes }.prefix(12)
        let e = MemoryLogEntry(t: now, used: accUsed.reduce(0, +) / n, peak: accUsed.max() ?? 0, total: Double(m.total),
                               pressure: accPressure, swap: Double(m.swapUsed), compressed: Double(m.compressed), apps: Array(apps))
        accStart = nil; accUsed = []; accPressure = 1; accApps = [:]
        log.append(e)
        if !fileless {
            let cutoff = now.addingTimeInterval(-Self.keep)
            if let first = log.first, first.t < cutoff.addingTimeInterval(-3600) {   // trim about once an hour
                log.removeAll { $0.t < cutoff }
                queue.async { [log, fileURL] in Self.rewrite(log, to: fileURL) }
            } else {
                queue.async { [fileURL] in Self.append(e, to: fileURL) }
            }
        }
        rebuild()
    }

    // MARK: Disk

    private static let enc: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
    private static let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()

    private func loadLog() -> [MemoryLogEntry] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let cutoff = Date().addingTimeInterval(-Self.keep)
        return text.split(separator: "\n").compactMap { try? Self.dec.decode(MemoryLogEntry.self, from: Data($0.utf8)) }
            .filter { $0.t > cutoff }.sorted { $0.t < $1.t }
    }

    private static func append(_ e: MemoryLogEntry, to url: URL) {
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

    private static func rewrite(_ all: [MemoryLogEntry], to url: URL) {
        var data = Data()
        for e in all { if let d = try? enc.encode(e) { data.append(d); data.append(0x0A) } }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Last 5 hours and spikes

    private func rebuild() {
        let from = Date().addingTimeInterval(-Self.range - 600)   // 10 extra minutes so early spikes have a "before"
        let recent = log.filter { $0.t >= from }
        entries = recent.filter { $0.t >= Date().addingTimeInterval(-Self.range) }
        spikes = Self.findSpikes(in: recent).filter { $0.peakTime >= Date().addingTimeInterval(-Self.range) }
    }

    /// A spike is memory rising well above where it sat in the 10 minutes before (or pressure going up).
    static func findSpikes(in e: [MemoryLogEntry]) -> [MemorySpike] {
        guard e.count >= 6, let total = e.last?.total, total > 0 else { return [] }
        let u = e.indices.map { i -> Double in     // 1-minute smoothing
            let lo = max(0, i - 1), hi = min(e.count - 1, i + 1)
            return e[lo...hi].map(\.used).reduce(0, +) / Double(hi - lo + 1)
        }
        let threshold = max(0.75 * 1_073_741_824, total * 0.04)

        // Lowest point in the 10 minutes before each slice (only across continuous recording).
        var base: [Int?] = Array(repeating: nil, count: e.count)
        for i in e.indices {
            var j = i - 1, best: Int?
            while j >= 0, e[i].t.timeIntervalSince(e[j].t) <= 600, e[j + 1].t.timeIntervalSince(e[j].t) < 120 {
                if best == nil || u[j] < u[best!] { best = j }
                j -= 1
            }
            base[i] = best
        }
        func isHigh(_ i: Int) -> Bool {
            if e[i].pressure >= 2 { return true }
            guard let b = base[i] else { return false }
            return u[i] - u[b] >= threshold
        }

        var segments: [ClosedRange<Int>] = []
        var i = 0
        while i < e.count {
            guard isHigh(i) else { i += 1; continue }
            var j = i
            while j + 1 < e.count && isHigh(j + 1) { j += 1 }
            if let last = segments.last, e[i].t.timeIntervalSince(e[last.upperBound].t) < 120 {
                segments[segments.count - 1] = last.lowerBound...j
            } else {
                segments.append(i...j)
            }
            i = j + 1
        }

        var spikes: [MemorySpike] = segments.compactMap { seg in
            let top = seg.max { e[$0].peak < e[$1].peak } ?? seg.lowerBound
            let b = base[seg.lowerBound] ?? seg.lowerBound
            let peakE = e[top], baseE = e[b]
            let maxP = e[seg].map(\.pressure).max() ?? 1
            guard peakE.peak - baseE.used >= threshold * 0.8 || maxP >= 2 else { return nil }
            var grew = peakE.apps.map { MemGrowth(name: $0.name, iconFile: $0.iconFile, before: baseE.bytes(of: $0.name), after: $0.bytes) }
                .filter { $0.delta > 50 * 1_048_576 }
                .sorted { $0.delta > $1.delta }
            grew = Array(grew.prefix(5))
            return MemorySpike(start: e[seg.lowerBound].t.addingTimeInterval(-interval), end: e[seg.upperBound].t,
                               peakTime: peakE.t, baseTime: baseE.t, peakUsed: peakE.peak, baseUsed: baseE.used, total: peakE.total,
                               maxPressure: maxP, swapDelta: peakE.swap - baseE.swap, compressedDelta: peakE.compressed - baseE.compressed,
                               grew: grew, topAtPeak: Array(peakE.apps.prefix(5)))
        }
        // The 8 biggest, in time order.
        spikes = Array(spikes.sorted { $0.rise + Double($0.maxPressure) * 1e9 > $1.rise + Double($1.maxPressure) * 1e9 }.prefix(8))
            .sorted { $0.peakTime < $1.peakTime }
        return spikes
    }

    var summary: (now: Double?, peak: Double?, total: Double) {
        (entries.last?.used, entries.map(\.peak).max(), entries.last?.total ?? 0)
    }
}
