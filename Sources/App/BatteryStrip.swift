import SwiftUI
import AppKit

/// Which slice of the history is on screen. Scrolls from the last full charge to now.
final class StripViewport: ObservableObject {
    /// Seconds back from "now" that the right edge sits at (0 = live).
    @Published var offset: TimeInterval = 0
    var maxSpan: TimeInterval

    init(maxSpan: TimeInterval) { self.maxSpan = maxSpan }

    func window(_ h: BatteryHistory, now: Date = Date()) -> (start: Date, end: Date, total: TimeInterval, span: TimeInterval) {
        let total = max(now.timeIntervalSince(h.since), 60)
        let span = min(total, maxSpan)
        let off = min(max(offset, 0), total - span)
        let end = now.addingTimeInterval(-off)
        return (end.addingTimeInterval(-span), end, total, span)
    }

    /// Positive points scroll back in time (drag or swipe right).
    func scroll(points: CGFloat, width: CGFloat, history h: BatteryHistory) {
        let w = window(h)
        guard width > 0, w.total > w.span else { return }
        offset = min(max(offset + Double(points / width) * w.span, 0), w.total - w.span)
    }
}

/// What a click on the strip shows.
enum StripSelection: Identifiable {
    case peak(UsagePeak)
    case moment(BatteryLogEntry)
    case sleep(SleepSpan)
    var id: Date { switch self { case .peak(let p): return p.peakTime; case .moment(let e): return e.t; case .sleep(let s): return s.start } }
}

enum StripGeometry {
    static func x(_ t: Date, in rect: CGRect, start: Date, span: TimeInterval) -> CGFloat {
        rect.minX + CGFloat(t.timeIntervalSince(start) / span) * rect.width
    }
    static func maxWatts(_ h: BatteryHistory) -> Double { max(h.entries.compactMap(\.peakWatts).max() ?? 20, 20) }

    /// Peak first (if within 12 pt), else the nearest logged moment.
    static func hit(x: CGFloat, rect: CGRect, history h: BatteryHistory, viewport v: StripViewport) -> StripSelection? {
        let w = v.window(h)
        if let p = h.peaks.min(by: { abs(Self.x($0.peakTime, in: rect, start: w.start, span: w.span) - x) < abs(Self.x($1.peakTime, in: rect, start: w.start, span: w.span) - x) }),
           abs(Self.x(p.peakTime, in: rect, start: w.start, span: w.span) - x) < 12 {
            return .peak(p)
        }
        let t = w.start.addingTimeInterval(Double((x - rect.minX) / rect.width) * w.span)
        let visible = h.entries.filter { $0.t >= w.start.addingTimeInterval(-60) && $0.t <= w.end.addingTimeInterval(60) }
        let pick = visible.filter(\.detailed).min { abs($0.t.timeIntervalSince(t)) < abs($1.t.timeIntervalSince(t)) }
        if let pick, abs(pick.t.timeIntervalSince(t)) < 120 { return .moment(pick) }
        if let s = h.sleeps.first(where: { $0.start <= t && $0.end >= t }) { return .sleep(s) }
        return visible.min { abs($0.t.timeIntervalSince(t)) < abs($1.t.timeIntervalSince(t)) }.map { .moment($0) }
    }
}

/// Reports where the chart sits, so the live widget's AppKit click handler can hit-test it.
struct StripChartFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let n = nextValue(); if n != .zero { value = n } }
}

// MARK: - The strip: header, chart, time axis, scroll position

struct BatteryStrip: View {
    @Environment(\.pulseTheme) private var theme
    @ObservedObject var history: BatteryHistory
    @ObservedObject var viewport: StripViewport
    var chartHeight: CGFloat = 50
    var large = false

    var body: some View {
        let w = viewport.window(history)
        let sum = history.summary
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(theme.caption(history.sinceFull ? "Battery since 100%" : "Battery since unplugged"))
                    .font(theme.label(large ? 10 : 8.5)).tracking(theme.labelTracking).foregroundStyle(theme.secondary)
                Spacer(minLength: 4)
                Text(summaryText(sum)).font(theme.text(large ? 12 : 9.5, .semibold)).foregroundStyle(theme.primary).monospacedDigit().lineLimit(1)
            }
            BatteryStripChart(history: history, start: w.start, span: w.span, maxW: StripGeometry.maxWatts(history), large: large)
                .frame(height: chartHeight)
                .background(GeometryReader { g in
                    Color.clear.preference(key: StripChartFrameKey.self, value: g.frame(in: .named("pulseFace")))
                })
            HStack(spacing: 0) {
                ForEach(axisTicks(start: w.start, span: w.span), id: \.self) { t in
                    Text(t, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                        .font(theme.text(large ? 10 : 8)).foregroundStyle(theme.secondary)
                        .frame(maxWidth: .infinity)
                }
                if viewport.offset < 30 {
                    Text("now").font(theme.text(large ? 10 : 8, .semibold)).foregroundStyle(theme.primary).frame(width: large ? 30 : 22, alignment: .trailing)
                }
            }
            if w.total > w.span + 1 {   // scroll position: where this window sits between 100 % and now
                GeometryReader { g in
                    let frac = w.span / w.total
                    let pos = 1 - (viewport.offset / (w.total - w.span))
                    Capsule().fill(theme.primary.opacity(0.08))
                        .overlay(alignment: .leading) {
                            Capsule().fill(theme.primary.opacity(0.35))
                                .frame(width: max(10, g.size.width * frac))
                                .offset(x: (g.size.width - max(10, g.size.width * frac)) * pos)
                        }
                }
                .frame(height: 3)
            }
        }
    }

    private func summaryText(_ s: (drop: Double, duration: TimeInterval, avgWatts: Double?)) -> String {
        var parts: [String] = []
        if s.drop > 0.5 { parts.append(String(format: "−%.0f%%", s.drop)) } else if s.drop < -0.5 { parts.append(String(format: "+%.0f%%", -s.drop)) }
        parts.append(Fmt.duration(s.duration).replacingOccurrences(of: "0d ", with: ""))
        if let a = s.avgWatts { parts.append("avg \(Fmt.watts(a))") }
        if !history.peaks.isEmpty { parts.append("\(history.peaks.count) peak\(history.peaks.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private func axisTicks(start: Date, span: TimeInterval) -> [Date] {
        let n = large ? 6 : 4
        return (0..<n).map { start.addingTimeInterval(span * Double($0) / Double(n)) }
    }
}

struct BatteryStripChart: View {
    @Environment(\.pulseTheme) private var theme
    @ObservedObject var history: BatteryHistory
    var start: Date
    var span: TimeInterval
    var maxW: Double
    var large = false

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            let end = start.addingTimeInterval(span)
            let pts = history.entries.filter { $0.t >= start.addingTimeInterval(-span * 0.1) && $0.t <= end.addingTimeInterval(span * 0.1) }
            func x(_ t: Date) -> CGFloat { StripGeometry.x(t, in: rect, start: start, span: span) }
            func y(_ pct: Double) -> CGFloat { size.height * (1 - CGFloat(pct / 100)) }
            let powerH = size.height * 0.5

            // Guides at 50 % and 20 %
            for g in [50.0, 20.0] {
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y(g))); $0.addLine(to: CGPoint(x: size.width, y: y(g))) },
                           with: .color(theme.secondary.opacity(0.18)), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
            }
            // Asleep: a soft band, so overnight drain stands out from use
            for sp in history.sleeps where sp.end >= start && sp.start <= end {
                let r = CGRect(x: x(sp.start), y: 0, width: max(2, x(sp.end) - x(sp.start)), height: size.height)
                ctx.fill(Path(r), with: .color(Color.indigo.opacity(0.16)))
                if r.width > 26 {
                    let z = ctx.resolve(Text("zz").font(theme.text(large ? 10 : 8, .semibold)).foregroundColor(Color.indigo.opacity(0.9)))
                    ctx.draw(z, at: CGPoint(x: r.midX, y: size.height * 0.62))
                }
            }
            // Time on the charger
            for (a, b) in zip(pts, pts.dropFirst()) where a.onAC {
                ctx.fill(Path(CGRect(x: x(a.t), y: 0, width: max(1, x(b.t) - x(a.t)), height: size.height)), with: .color(.green.opacity(0.08)))
            }
            // Power draw bars (from Pulse's detailed log)
            let barW = max(1, size.width * CGFloat(BatteryHistory.interval / span) - 0.5)
            for e in pts where e.detailed {
                let h = CGFloat(min((e.watts ?? 0) / maxW, 1)) * powerH
                ctx.fill(Path(roundedRect: CGRect(x: x(e.t) - barW, y: size.height - h, width: barW, height: h), cornerRadius: min(1, barW / 2)),
                         with: .color(theme.power.opacity(0.45)))
            }
            // Battery level: line, dashed across gaps (sleep, or before Pulse was recording)
            if pts.count > 1 {
                var area = Path(); area.move(to: CGPoint(x: x(pts[0].t), y: size.height))
                for p in pts { area.addLine(to: CGPoint(x: x(p.t), y: y(p.pct))) }
                area.addLine(to: CGPoint(x: x(pts.last!.t), y: size.height)); area.closeSubpath()
                let level = theme.ramColor(1 - (pts.last?.pct ?? 100) / 100)
                ctx.fill(area, with: .linearGradient(Gradient(colors: [level.opacity(0.22), level.opacity(0.02)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                for (a, b) in zip(pts, pts.dropFirst()) {
                    let gap = b.t.timeIntervalSince(a.t) > 300
                    let seg = Path { $0.move(to: CGPoint(x: x(a.t), y: y(a.pct))); $0.addLine(to: CGPoint(x: x(b.t), y: y(b.pct))) }
                    ctx.stroke(seg, with: .color(theme.ramColor(1 - b.pct / 100)),
                               style: StrokeStyle(lineWidth: large ? 2 : 1.6, lineCap: .round, dash: gap ? [3, 3] : []))
                }
            }
            // Peaks: clickable markers on top of the power bars
            for p in history.peaks where p.peakTime >= start && p.peakTime <= end {
                let px = x(p.peakTime) - barW / 2
                let py = size.height - CGFloat(min(p.peakWatts / maxW, 1)) * powerH
                let r: CGFloat = large ? 5 : 4
                let dot = Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
                ctx.fill(Path(ellipseIn: CGRect(x: px - r * 2, y: py - r * 2, width: r * 4, height: r * 4)), with: .color(theme.power.opacity(0.22)))
                ctx.fill(dot, with: .color(theme.power))
                ctx.stroke(dot, with: .color(.white.opacity(0.9)), lineWidth: 1)
                let label = ctx.resolve(Text(Fmt.watts(p.peakWatts)).font(theme.text(large ? 10 : 8, .semibold)).foregroundColor(theme.primary))
                let ls = label.measure(in: size)
                let lx = min(max(px - ls.width / 2, 0), size.width - ls.width)
                ctx.draw(label, in: CGRect(x: lx, y: max(0, py - r - ls.height - 1), width: ls.width, height: ls.height))
            }
        }
    }
}

// MARK: - Popups

struct PeakDetailView: View {
    @Environment(\.pulseTheme) private var theme
    var peak: UsagePeak

    var body: some View {
        let mins = max(1, Int(peak.end.timeIntervalSince(peak.start) / 60))
        let top = max(peak.apps.first?.watts ?? 1, 0.001)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(theme.power)
                    .frame(width: 28, height: 28).background(theme.power.opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text("Usage spike").font(theme.text(14, .semibold)).foregroundStyle(theme.primary)
                    Text("\(timeRange(peak.start, peak.end)) · \(mins) min").font(theme.text(11)).foregroundStyle(theme.secondary)
                }
            }
            HStack(spacing: 0) {
                stat("Peak", Fmt.watts(peak.peakWatts))
                stat("Average", Fmt.watts(peak.avgWatts))
                stat("Battery", String(format: "−%.0f%%", max(0, peak.pctStart - peak.pctEnd)))
                stat("Used", String(format: "%.1f Wh", peak.energyWh))
            }
            Divider()
            Text(theme.caption("What was using power")).font(theme.label(9)).tracking(theme.labelTracking).foregroundStyle(theme.secondary)
            if peak.apps.isEmpty {
                Text("No app details for this period.").font(theme.text(11)).foregroundStyle(theme.secondary)
            }
            ForEach(peak.apps.prefix(4)) { a in
                HStack(spacing: 8) {
                    LoggedAppIcon(app: a)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(a.name).font(theme.text(12, .medium)).foregroundStyle(theme.primary).lineLimit(1)
                            Spacer()
                            Text(Fmt.watts(a.watts)).font(theme.text(12, .semibold)).foregroundStyle(theme.primary).monospacedDigit()
                        }
                        GeometryReader { g in
                            Capsule().fill(theme.power.opacity(0.15)).overlay(alignment: .leading) {
                                Capsule().fill(theme.power).frame(width: max(3, g.size.width * a.watts / top))
                            }
                        }.frame(height: 3)
                    }
                }
            }
            if peak.avgCPU != nil || peak.maxTemp != nil {
                HStack(spacing: 12) {
                    if let c = peak.avgCPU { Label(String(format: "CPU %.0f%%", c * 100), systemImage: "cpu") }
                    if let t = peak.maxTemp { Label("Chip up to \(Fmt.temp(t))", systemImage: "thermometer.medium") }
                    Spacer()
                }
                .font(theme.text(10)).foregroundStyle(theme.secondary)
            }
            if let lead = peak.apps.first {
                Text("\(lead.name) was the biggest draw — about \(Int((lead.watts / max(peak.avgWatts, 0.1) * 100).rounded()))% of the Mac's power during this spike.")
                    .font(theme.text(10)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func stat(_ l: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(l).font(theme.text(9)).foregroundStyle(theme.secondary)
            Text(v).font(theme.text(12, .semibold)).foregroundStyle(theme.primary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MomentDetailView: View {
    @Environment(\.pulseTheme) private var theme
    var entry: BatteryLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(entry.t, format: .dateTime.hour().minute()).font(theme.text(14, .semibold)).foregroundStyle(theme.primary)
                Spacer()
                Text(String(format: "%.0f%%", entry.pct)).font(theme.number(16)).foregroundStyle(theme.ramColor(1 - entry.pct / 100))
            }
            if let w = entry.watts {
                HStack(spacing: 12) {
                    Label(Fmt.watts(w), systemImage: "bolt")
                    if let c = entry.cpu { Label(String(format: "%.0f%%", c * 100), systemImage: "cpu") }
                    if let t = entry.temp { Label(Fmt.temp(t), systemImage: "thermometer.medium") }
                    if entry.onAC { Label("Charging", systemImage: "powerplug") }
                }
                .font(theme.text(11)).foregroundStyle(theme.secondary)
                ForEach(entry.apps.prefix(3)) { a in
                    HStack(spacing: 6) {
                        LoggedAppIcon(app: a, size: 14)
                        Text(a.name).lineLimit(1)
                        Spacer()
                        Text(Fmt.watts(a.watts)).monospacedDigit()
                    }.font(theme.text(11)).foregroundStyle(theme.primary)
                }
            } else {
                Text(entry.onAC ? "On the charger." : "On battery.").font(theme.text(11)).foregroundStyle(theme.secondary)
                Text("From macOS's power log; Pulse wasn't recording then, so there's no per-app detail.")
                    .font(theme.text(10)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 240)
    }
}

struct SleepDetailView: View {
    @Environment(\.pulseTheme) private var theme
    var span: SleepSpan

    var body: some View {
        let lost = !span.onAC && span.pctStart >= 0 && span.pctEnd >= 0 ? span.pctStart - span.pctEnd : nil
        let hours = span.duration / 3600
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "moon.zzz.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.indigo)
                    .frame(width: 26, height: 26).background(Color.indigo.opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text("Asleep for \(Fmt.duration(span.duration))").font(theme.text(13, .semibold)).foregroundStyle(theme.primary)
                    Text(timeRange(span.start, span.end)).font(theme.text(11)).foregroundStyle(theme.secondary)
                }
            }
            HStack(spacing: 14) {
                if let lost { Label(String(format: "−%.0f%%", max(0, lost)), systemImage: "battery.50") }
                if let lost, hours > 0.2 { Label(String(format: "%.1f%%/hr", max(0, lost) / hours), systemImage: "speedometer") }
                if span.onAC { Label("On power", systemImage: "powerplug") }
                Label("\(span.darkWakes) wake-ups", systemImage: "bell")
            }
            .font(theme.text(11)).foregroundStyle(theme.primary)
            Text(span.darkWakes > 20
                 ? "It woke up often in the background (mail, backups, network upkeep). Lots of wake-ups usually means more overnight drain."
                 : "Background wake-ups are macOS checking mail, syncing and keeping the network alive.")
                .font(theme.text(10)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 270)
    }
}

struct LoggedAppIcon: View {
    var app: LoggedApp
    var size: CGFloat = 18
    var body: some View {
        AppIconView(app: AppUsage(id: app.name, name: app.name, bundlePath: nil, iconFile: app.iconFile, watts: 0, avgWatts: 0,
                                  cpu: 0, memory: 0, processCount: 0, energyUsedWh: 0, isApp: app.iconFile != nil), size: size)
    }
}

struct StripSelectionView: View {
    var selection: StripSelection
    var body: some View {
        switch selection {
        case .peak(let p): PeakDetailView(peak: p)
        case .moment(let e): MomentDetailView(entry: e)
        case .sleep(let s): SleepDetailView(span: s)
        }
    }
}

private func timeRange(_ a: Date, _ b: Date) -> String {
    let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
    return "\(f.string(from: a))–\(f.string(from: b))"
}
