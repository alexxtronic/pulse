import Foundation
import Combine

/// Token counts for some stretch of AI use.
struct TokenCounts: Equatable {
    var input: Double = 0        // fresh input (not from cache)
    var output: Double = 0       // includes reasoning / thinking
    var cacheRead: Double = 0    // conversation re-read from the prompt cache
    var cacheWrite: Double = 0
    var total: Double { input + output + cacheRead + cacheWrite }

    static func + (a: TokenCounts, b: TokenCounts) -> TokenCounts {
        TokenCounts(input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }
}

struct UsageRecord {
    var t: Date
    var model: String
    var tokens: TokenCounts
}

/// One rate-limit window as Codex last reported it (e.g. 5 hours, or 7 days).
struct LimitWindow: Equatable {
    var usedPercent: Double
    var minutes: Int
    var resetsAt: Date?

    /// If the window has reset since the last report, nothing is used yet.
    var currentPercent: Double { if let r = resetsAt, r < Date() { return 0 }; return usedPercent }
    var label: String {
        switch minutes {
        case 10080: return "Weekly limit"
        case 1440: return "Daily limit"
        case ..<1440: return "\(Int((Double(minutes) / 60).rounded()))-hour limit"
        default: return "\(minutes / 1440)-day limit"
        }
    }
}

struct CodexLimits: Equatable {
    var asOf: Date
    var plan: String?
    var short: LimitWindow?
    var weekly: LimitWindow?
}

/// What one AI tool used.
struct ProviderUsage: Equatable {
    var found = false                       // its logs exist on this Mac
    var today = TokenCounts()
    var week = TokenCounts()                // last 7 days
    var days: [DayTokens] = []              // last 7 calendar days, oldest first
    var byModel: [ModelTokens] = []         // last 7 days, most first
    var lastUsed: Date?
}

struct DayTokens: Equatable, Identifiable { var id: Date { day }; var day: Date; var tokens: Double }
struct ModelTokens: Equatable, Identifiable { var id: String { model }; var model: String; var tokens: Double }

/// Reads Claude Code's and Codex's local session logs and adds up token use.
/// Claude Code (including the Claude app's Code tab) logs each reply's tokens to ~/.claude/projects;
/// Codex logs tokens plus your plan's rate-limit status to ~/.codex/sessions.
/// Files are read incrementally: only new lines are parsed on each pass.
final class AIUsageMonitor: ObservableObject {
    @Published private(set) var claude = ProviderUsage()
    @Published private(set) var codex = ProviderUsage()
    @Published private(set) var codexLimits: CodexLimits?
    @Published private(set) var lastScan: Date?

    private let queue = DispatchQueue(label: "pulse.ai-usage", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private static let keepDays = 8.0

    private struct FileState {
        var offset: UInt64 = 0
        var leftover = Data()
        var model = "unknown"
        var last = TokenCounts()          // Codex: running totals, to turn them into per-reply amounts
        var lastTotal: Double = 0
    }
    private var files: [String: FileState] = [:]
    private var claudeRecords: [UsageRecord] = []
    private var codexRecords: [UsageRecord] = []
    private var seenClaudeIDs = Set<String>()
    private var limits: CodexLimits?

    init(start: Bool = true) {
        guard start else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 60, leeway: .seconds(5))
        t.setEventHandler { [weak self] in self?.scan() }
        t.resume()
        timer = t
    }

    /// Re-read now (e.g. when the AI tab opens). Safe to call often.
    func refresh() { queue.async { [weak self] in self?.scan() } }

    /// Runs one pass synchronously (for tests).
    func scanNow() { queue.sync { scan() } }

    // MARK: Scanning

    private func scan() {
        let cutoff = Date().addingTimeInterval(-Self.keepDays * 86400)
        let claudeDir = home.appendingPathComponent(".claude/projects")
        let codexDirs = [home.appendingPathComponent(".codex/sessions"), home.appendingPathComponent(".codex/archived_sessions")]
        let claudeFiles = jsonl(in: claudeDir, newerThan: cutoff)
        let codexFiles = codexDirs.flatMap { jsonl(in: $0, newerThan: cutoff) }

        for f in claudeFiles { read(f, key: f.path) { self.claudeLine($0, state: &$1) } }
        // Codex moves old sessions to archived_sessions: key by file name so a move doesn't count twice.
        for f in codexFiles { read(f, key: "codex:" + f.lastPathComponent) { self.codexLine($0, state: &$1) } }

        claudeRecords.removeAll { $0.t < cutoff }
        codexRecords.removeAll { $0.t < cutoff }

        let c = Self.summarize(claudeRecords, found: FileManager.default.fileExists(atPath: claudeDir.path))
        let x = Self.summarize(codexRecords, found: codexDirs.contains { FileManager.default.fileExists(atPath: $0.path) })
        let l = limits
        DispatchQueue.main.async {
            if self.claude != c { self.claude = c }
            if self.codex != x { self.codex = x }
            if self.codexLimits != l { self.codexLimits = l }
            self.lastScan = Date()
        }
    }

    private func jsonl(in dir: URL, newerThan cutoff: Date) -> [URL] {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for case let u as URL in e where u.pathExtension == "jsonl" {
            let v = try? u.resourceValues(forKeys: [.contentModificationDateKey])
            if (v?.contentModificationDate ?? .distantPast) >= cutoff { out.append(u) }
        }
        return out
    }

    /// Reads whatever was appended since last time and hands each complete line to `handle`.
    private func read(_ url: URL, key: String, handle: (Data, inout FileState) -> Void) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value else { return }
        var st = files[key] ?? FileState()
        if size < st.offset { st = FileState() }           // file was replaced
        guard size > st.offset, let h = try? FileHandle(forReadingFrom: url) else { files[key] = st; return }
        defer { try? h.close() }
        try? h.seek(toOffset: st.offset)
        let nl = UInt8(ascii: "\n")
        // 4 MB at a time, so a big log doesn't balloon memory on the first pass.
        while st.offset < size {
            let chunk: Data? = autoreleasepool { try? h.read(upToCount: 4 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            st.offset += UInt64(chunk.count)
            autoreleasepool {
                let data = st.leftover + chunk
                var start = data.startIndex
                while let i = data[start...].firstIndex(of: nl) {
                    handle(data[start..<i], &st)
                    start = data.index(after: i)
                }
                st.leftover = Data(data[start...])
            }
        }
        files[key] = st
    }

    private static let usageMark = Data("\"usage\"".utf8)
    private static let tokenCountMark = Data("\"token_count\"".utf8)
    private static let turnContextMark = Data("\"turn_context\"".utf8)

    private func claudeLine(_ line: Data, state: inout FileState) {
        guard line.range(of: Self.usageMark) != nil,
              let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              o["type"] as? String == "assistant",
              let m = o["message"] as? [String: Any], let u = m["usage"] as? [String: Any],
              let t = Self.date(o["timestamp"]) else { return }
        let model = m["model"] as? String ?? "unknown"
        guard model != "<synthetic>" else { return }
        // A reply with several parts is logged once per part with the same usage: count it once.
        let id = (m["id"] as? String) ?? (o["requestId"] as? String) ?? (o["uuid"] as? String) ?? UUID().uuidString
        guard seenClaudeIDs.insert(id).inserted else { return }
        let tok = TokenCounts(input: Self.num(u["input_tokens"]), output: Self.num(u["output_tokens"]),
                              cacheRead: Self.num(u["cache_read_input_tokens"]), cacheWrite: Self.num(u["cache_creation_input_tokens"]))
        guard tok.total > 0 else { return }
        claudeRecords.append(UsageRecord(t: t, model: model, tokens: tok))
    }

    private func codexLine(_ line: Data, state: inout FileState) {
        if line.range(of: Self.turnContextMark) != nil,
           let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
           let p = o["payload"] as? [String: Any], let model = p["model"] as? String {
            state.model = model
            return
        }
        guard line.range(of: Self.tokenCountMark) != nil,
              let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let p = o["payload"] as? [String: Any], p["type"] as? String == "token_count",
              let t = Self.date(o["timestamp"]) else { return }

        if let info = p["info"] as? [String: Any], let tot = info["total_token_usage"] as? [String: Any] {
            let input = Self.num(tot["input_tokens"]), cached = Self.num(tot["cached_input_tokens"])
            let now = TokenCounts(input: max(0, input - cached), output: Self.num(tot["output_tokens"]),
                                  cacheRead: cached, cacheWrite: Self.num(tot["cache_write_input_tokens"]))
            let total = Self.num(tot["total_tokens"])
            if total > state.lastTotal {
                let prev = state.last
                let d = TokenCounts(input: max(0, now.input - prev.input), output: max(0, now.output - prev.output),
                                    cacheRead: max(0, now.cacheRead - prev.cacheRead), cacheWrite: max(0, now.cacheWrite - prev.cacheWrite))
                if d.total > 0 { codexRecords.append(UsageRecord(t: t, model: state.model, tokens: d)) }
            }
            if total >= state.lastTotal { state.last = now; state.lastTotal = total }
        }

        if let r = p["rate_limits"] as? [String: Any], (limits?.asOf ?? .distantPast) <= t {
            func window(_ k: String) -> LimitWindow? {
                guard let w = r[k] as? [String: Any], let pct = w["used_percent"] else { return nil }
                return LimitWindow(usedPercent: Self.num(pct), minutes: Int(Self.num(w["window_minutes"])),
                                   resetsAt: (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
            }
            let a = window("primary"), b = window("secondary")
            if a != nil || b != nil {
                // The longer window is the weekly one.
                let (short, long) = (a?.minutes ?? 0) <= (b?.minutes ?? 0) ? (a, b) : (b, a)
                limits = CodexLimits(asOf: t, plan: r["plan_type"] as? String, short: short, weekly: long)
            }
        }
    }

    // MARK: Summary

    private static func summarize(_ recs: [UsageRecord], found: Bool) -> ProviderUsage {
        let cal = Calendar.current
        let now = Date()
        let startToday = cal.startOfDay(for: now)
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        var u = ProviderUsage(found: found)
        var perDay: [Date: Double] = [:]
        var perModel: [String: Double] = [:]
        for r in recs {
            if r.t >= startToday { u.today = u.today + r.tokens }
            if r.t >= weekAgo {
                u.week = u.week + r.tokens
                perModel[r.model, default: 0] += r.tokens.total
            }
            perDay[cal.startOfDay(for: r.t), default: 0] += r.tokens.total
            if u.lastUsed == nil || r.t > u.lastUsed! { u.lastUsed = r.t }
        }
        u.days = (0..<7).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: startToday) }.map { DayTokens(day: $0, tokens: perDay[$0] ?? 0) }
        u.byModel = perModel.map { ModelTokens(model: $0.key, tokens: $0.value) }.sorted { $0.tokens > $1.tokens }
        return u
    }

    // MARK: Helpers

    private static func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }

    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let isoPlain = ISO8601DateFormatter()
    private static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }
}

extension Fmt {
    /// 950, 12.4K, 3.2M, 1.05B
    static func tokens(_ n: Double) -> String {
        switch n {
        case 1e9...: return String(format: "%.2fB", n / 1e9)
        case 1e6...: return String(format: "%.1fM", n / 1e6)
        case 1e3...: return String(format: "%.1fK", n / 1e3)
        default: return String(format: "%.0f", n)
        }
    }
}
