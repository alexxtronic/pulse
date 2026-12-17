import SwiftUI
import AppKit

/// Which part of the last 5 hours is on screen.
final class MemViewState: ObservableObject {
    @Published var span: TimeInterval = MemoryHistory.range      // zoom: 1 h, 2 h or 5 h
    @Published var offset: TimeInterval = 0                      // seconds back from now at the right edge
    @Published var selection: MemSelection?
    var anchor: CGPoint = .zero
    var chartRect: CGRect = .zero
    var lastDrag: CGFloat = 0

    func window(now: Date = Date()) -> (start: Date, end: Date, span: TimeInterval) {
        let off = min(max(offset, 0), MemoryHistory.range - span)
        let end = now.addingTimeInterval(-off)
        return (end.addingTimeInterval(-span), end, span)
    }

    /// Positive points scroll back in time.
    func scroll(points: CGFloat, width: CGFloat) {
        guard width > 0, span < MemoryHistory.range else { return }
        offset = min(max(offset + Double(points / width) * span, 0), MemoryHistory.range - span)
    }
}

enum MemSelection: Identifiable {
    case spike(MemorySpike)
    case moment(MemoryLogEntry)
    var id: Date { switch self { case .spike(let s): return s.peakTime; case .moment(let e): return e.t } }
}

private func memX(_ t: Date, _ rect: CGRect, _ start: Date, _ span: TimeInterval) -> CGFloat {
    rect.minX + CGFloat(t.timeIntervalSince(start) / span) * rect.width
}

/// Memory over the last 5 hours: zoom, drag to scroll, click a spike (or any moment) to see which apps caused it.
struct MemoryHistoryCard: View {
    @ObservedObject var history: MemoryHistory
    @StateObject private var st = MemViewState()

    var body: some View {
        let w = st.window()
        let sum = history.summary
        Card(title: nil) {
            HStack(spacing: 6) {
                Text("MEMORY · LAST 5 HOURS").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                Spacer()
                Text(summaryText(sum)).font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1)
            }
            VStack(spacing: 4) {
                MemoryChart(history: history, start: w.start, span: w.span)
                    .frame(height: 150)
                    .background(GeometryReader { g in Color.clear.preference(key: StripChartFrameKey.self, value: g.frame(in: .named("memChart"))) })
                HStack(spacing: 0) {
                    ForEach((0..<6).map { w.start.addingTimeInterval(w.span * Double($0) / 6) }, id: \.self) { t in
                        Text(t, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                            .font(.system(size: 10)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                    if st.offset < 30 { Text("now").font(.system(size: 10, weight: .semibold)).frame(width: 30, alignment: .trailing) }
                }
            }
            .coordinateSpace(name: "memChart")
            .onPreferenceChange(StripChartFrameKey.self) { st.chartRect = $0 }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { v in st.scroll(points: v.translation.width - st.lastDrag, width: st.chartRect.width); st.lastDrag = v.translation.width }
                .onEnded { _ in st.lastDrag = 0 })
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named("memChart")).onEnded { v in
                guard st.chartRect.insetBy(dx: 0, dy: -8).contains(v.location), let sel = hit(x: v.location.x) else { return }
                st.anchor = v.location
                st.selection = sel
            })
            .popover(item: $st.selection, attachmentAnchor: .rect(.rect(CGRect(origin: st.anchor, size: CGSize(width: 1, height: 1)))), arrowEdge: .top) { sel in
                switch sel {
                case .spike(let s): MemorySpikeDetailView(spike: s)
                case .moment(let e): MemoryMomentView(entry: e)
                }
            }
            HStack(spacing: 8) {
                Picker("", selection: $st.span) {
                    Text("1h").tag(3600.0); Text("2h").tag(7200.0); Text("5h").tag(MemoryHistory.range)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 130)
                .onChange(of: st.span) { _ in st.offset = min(st.offset, MemoryHistory.range - st.span) }
                if st.span < MemoryHistory.range {
                    Button { st.scroll(points: 200, width: max(st.chartRect.width, 1)) } label: { Label("Earlier", systemImage: "chevron.left") }
                    Button { st.scroll(points: -200, width: max(st.chartRect.width, 1)) } label: { Label("Later", systemImage: "chevron.right") }
                    Button("Now") { st.offset = 0 }.disabled(st.offset < 1)
                }
                Spacer()
                Text("Click a ● spike or any moment to see which apps were using memory.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .controlSize(.small)
        }
    }

    private func summaryText(_ s: (now: Double?, peak: Double?, total: Double)) -> String {
        var parts: [String] = []
        if let n = s.now { parts.append("now \(Fmt.bytes(UInt64(n)))") }
        if let p = s.peak { parts.append("peak \(Fmt.bytes(UInt64(p)))") }
        let n = history.spikes.count
        if history.entries.count > 1 { parts.append(n == 0 ? "no spikes" : "\(n) spike\(n == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// Spike first (within 12 pt), else the nearest logged moment.
    private func hit(x: CGFloat) -> MemSelection? {
        let w = st.window(), rect = st.chartRect
        if let s = history.spikes.min(by: { abs(memX($0.peakTime, rect, w.start, w.span) - x) < abs(memX($1.peakTime, rect, w.start, w.span) - x) }),
           abs(memX(s.peakTime, rect, w.start, w.span) - x) < 12 {
            return .spike(s)
        }
        let t = w.start.addingTimeInterval(Double((x - rect.minX) / max(rect.width, 1)) * w.span)
        guard let e = history.entries.min(by: { abs($0.t.timeIntervalSince(t)) < abs($1.t.timeIntervalSince(t)) }),
              abs(e.t.timeIntervalSince(t)) < max(120, w.span / 150) else { return nil }
        return .moment(e)
    }
}

struct MemoryChart: View {
    @ObservedObject var history: MemoryHistory
    var start: Date
    var span: TimeInterval

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            let end = start.addingTimeInterval(span)
            let pts = history.entries.filter { $0.t >= start.addingTimeInterval(-60) && $0.t <= end.addingTimeInterval(60) }
            let total = history.entries.last?.total ?? 1
            func x(_ t: Date) -> CGFloat { memX(t, rect, start, span) }
            func y(_ b: Double) -> CGFloat { size.height * (1 - CGFloat(min(b / total, 1))) }

            // Guides at 50 % and 75 % of RAM, labelled in GB
            for f in [0.5, 0.75] where !history.entries.isEmpty {
                let gy = y(total * f)
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: gy)); $0.addLine(to: CGPoint(x: size.width, y: gy)) },
                           with: .color(.secondary.opacity(0.2)), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                let l = ctx.resolve(Text(Fmt.bytes(UInt64(total * f), decimals: 0)).font(.system(size: 9)).foregroundColor(.secondary))
                ctx.draw(l, at: CGPoint(x: 3, y: gy - 2), anchor: .bottomLeading)
            }

            // Before Pulse started recording
            if let first = history.entries.first, first.t > start {
                let r = CGRect(x: 0, y: 0, width: max(0, x(first.t)), height: size.height)
                ctx.fill(Path(r), with: .color(.secondary.opacity(0.05)))
                let f = DateFormatter(); f.timeStyle = .short
                let t = ctx.resolve(Text("Recording started \(f.string(from: first.t))").font(.system(size: 11)).foregroundColor(.secondary))
                if r.width > t.measure(in: size).width + 16 { ctx.draw(t, at: CGPoint(x: r.midX, y: size.height / 2)) }
            } else if history.entries.isEmpty {
                let t = ctx.resolve(Text("Pulse records memory every 20 seconds. History appears here shortly.").font(.system(size: 11)).foregroundColor(.secondary))
                ctx.draw(t, at: CGPoint(x: size.width / 2, y: size.height / 2))
            }

            // Memory pressure: amber / red bands where macOS was short
            for (a, b) in zip(pts, pts.dropFirst()) where a.pressure >= 2 && b.t.timeIntervalSince(a.t) < 120 {
                ctx.fill(Path(CGRect(x: x(a.t), y: 0, width: max(1, x(b.t) - x(a.t)), height: size.height)),
                         with: .color((a.pressure >= 4 ? Color.red : Color.orange).opacity(0.14)))
            }

            // Used memory: filled area per continuous run, line coloured green → yellow → red
            var runs: [[MemoryLogEntry]] = []
            for p in pts {
                if let last = runs.last?.last, p.t.timeIntervalSince(last.t) < 120 { runs[runs.count - 1].append(p) } else { runs.append([p]) }
            }
            for run in runs {
                guard let f = run.first, let l = run.last else { continue }
                var area = Path(); area.move(to: CGPoint(x: x(f.t), y: size.height))
                for p in run { area.addLine(to: CGPoint(x: x(p.t), y: y(p.used))) }
                area.addLine(to: CGPoint(x: x(l.t), y: size.height)); area.closeSubpath()
                let c = RamBar.standardColor(l.fraction)
                ctx.fill(area, with: .linearGradient(Gradient(colors: [c.opacity(0.35), c.opacity(0.04)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                if run.count == 1 {
                    ctx.fill(Path(ellipseIn: CGRect(x: x(f.t) - 1.5, y: y(f.used) - 1.5, width: 3, height: 3)), with: .color(c))
                }
                for (a, b) in zip(run, run.dropFirst()) {
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x(a.t), y: y(a.used))); $0.addLine(to: CGPoint(x: x(b.t), y: y(b.used))) },
                               with: .color(RamBar.standardColor(b.fraction)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
            }
            // Gaps (asleep or Pulse not running): dashed line across
            for (a, b) in zip(pts, pts.dropFirst()) where b.t.timeIntervalSince(a.t) >= 120 {
                ctx.stroke(Path { $0.move(to: CGPoint(x: x(a.t), y: y(a.used))); $0.addLine(to: CGPoint(x: x(b.t), y: y(b.used))) },
                           with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }

            // Spikes: clickable markers labelled with how much memory jumped
            for s in history.spikes where s.peakTime >= start && s.peakTime <= end {
                let px = x(s.peakTime), py = y(s.peakUsed)
                let r: CGFloat = 5
                let dot = Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
                let c = s.maxPressure >= 2 ? Color.orange : PulseColor.memory
                ctx.fill(Path(ellipseIn: CGRect(x: px - r * 2, y: py - r * 2, width: r * 4, height: r * 4)), with: .color(c.opacity(0.22)))
                ctx.fill(dot, with: .color(c))
                ctx.stroke(dot, with: .color(.white.opacity(0.9)), lineWidth: 1)
                let label = ctx.resolve(Text("+" + Fmt.bytes(UInt64(max(0, s.rise)))).font(.system(size: 10, weight: .semibold)).foregroundColor(.primary))
                let ls = label.measure(in: size)
                let lx = min(max(px - ls.width / 2, 0), size.width - ls.width)
                ctx.draw(label, in: CGRect(x: lx, y: max(0, py - r - ls.height - 2), width: ls.width, height: ls.height))
            }
        }
    }
}

// MARK: - Popups

struct MemorySpikeDetailView: View {
    var spike: MemorySpike

    var body: some View {
        let mins = max(1, Int(spike.end.timeIntervalSince(spike.start) / 60))
        let top = max(spike.grew.first?.delta ?? 1, 1)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "memorychip.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(PulseColor.memory)
                    .frame(width: 28, height: 28).background(PulseColor.memory.opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text("Memory spike").font(.system(size: 14, weight: .semibold))
                    Text("\(memTimeRange(spike.start, spike.end)) · \(mins) min").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 0) {
                stat("Peak", Fmt.bytes(UInt64(spike.peakUsed)), sub: Fmt.percent(spike.peakUsed / max(spike.total, 1)))
                stat("Jumped", "+" + Fmt.bytes(UInt64(max(0, spike.rise))), sub: "from \(Fmt.bytes(UInt64(spike.baseUsed)))")
                stat("Pressure", spike.maxPressure >= 4 ? "Critical" : spike.maxPressure >= 2 ? "Elevated" : "Normal", sub: nil,
                     color: spike.maxPressure >= 4 ? .red : spike.maxPressure >= 2 ? .orange : nil)
            }
            Divider()
            Text("WHAT GREW").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            if spike.grew.isEmpty {
                Text("No single app grew much; the jump came from macOS itself (system memory, file cache or the compressor).")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(spike.grew.prefix(4)) { g in
                HStack(spacing: 8) {
                    LoggedAppIcon(app: LoggedApp(name: g.name, watts: 0, iconFile: g.iconFile))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(g.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer()
                            Text("+" + Fmt.bytes(UInt64(g.delta))).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        }
                        GeometryReader { geo in
                            Capsule().fill(PulseColor.memory.opacity(0.15)).overlay(alignment: .leading) {
                                Capsule().fill(PulseColor.memory).frame(width: max(3, geo.size.width * g.delta / top))
                            }
                        }.frame(height: 3)
                        Text(g.before.map { "\(Fmt.bytes(UInt64($0))) → \(Fmt.bytes(UInt64(g.after)))" } ?? "Opened or woke up · now \(Fmt.bytes(UInt64(g.after)))")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }
            let extras = extraLines
            if !extras.isEmpty {
                HStack(spacing: 12) {
                    ForEach(extras, id: \.0) { Label($0.0, systemImage: $0.1) }
                    Spacer()
                }.font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(explanation).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 310)
    }

    private var extraLines: [(String, String)] {
        var out: [(String, String)] = []
        if abs(spike.compressedDelta) > 200 * 1_048_576 {
            out.append(((spike.compressedDelta > 0 ? "Compressed +" : "Compressed −") + Fmt.bytes(UInt64(abs(spike.compressedDelta))), "arrow.down.right.and.arrow.up.left"))
        }
        if spike.swapDelta > 50 * 1_048_576 { out.append(("Swapped +" + Fmt.bytes(UInt64(spike.swapDelta)) + " to disk", "externaldrive")) }
        return out
    }

    private var explanation: String {
        guard let lead = spike.grew.first else {
            return "Apps' own memory stayed about the same while total use rose."
        }
        let share = Int((lead.delta / max(spike.rise, 1) * 100).rounded())
        var s = "\(lead.name) grew the most"
        if share >= 20 && share <= 150 { s += ", about \(min(share, 100))% of the jump" }
        s += "."
        if spike.maxPressure >= 2 { s += " macOS ran short of memory and had to \(spike.swapDelta > 0 ? "swap to disk" : "compress hard"), which can make things feel slow." }
        return s
    }

    private func stat(_ l: String, _ v: String, sub: String?, color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(l).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(v).font(.system(size: 12, weight: .semibold)).foregroundStyle(color ?? .primary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if let sub { Text(sub).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MemoryMomentView: View {
    var entry: MemoryLogEntry

    var body: some View {
        let top = max(entry.apps.first?.bytes ?? 1, 1)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.t, format: .dateTime.hour().minute()).font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(Fmt.bytes(UInt64(entry.used))).font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(RamBar.standardColor(entry.fraction))
                Text(Fmt.percent(entry.fraction)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Label(entry.pressure >= 4 ? "Critical" : entry.pressure >= 2 ? "Elevated" : "Normal", systemImage: "gauge.medium")
                Label("Compressed \(Fmt.bytes(UInt64(entry.compressed)))", systemImage: "arrow.down.right.and.arrow.up.left")
                if entry.swap > 0 { Label("Swap \(Fmt.bytes(UInt64(entry.swap)))", systemImage: "externaldrive") }
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
            Text("BIGGEST USERS").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            ForEach(entry.apps.prefix(5)) { a in
                HStack(spacing: 6) {
                    LoggedAppIcon(app: LoggedApp(name: a.name, watts: 0, iconFile: a.iconFile), size: 14)
                    Text(a.name).lineLimit(1)
                    Spacer()
                    Capsule().fill(PulseColor.memory.opacity(0.7)).frame(width: max(3, 50 * a.bytes / top), height: 3)
                    Text(Fmt.bytes(UInt64(a.bytes))).monospacedDigit().frame(width: 58, alignment: .trailing)
                }.font(.system(size: 11))
            }
        }
        .padding(12)
        .frame(width: 270)
    }
}

private func memTimeRange(_ a: Date, _ b: Date) -> String {
    let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
    return "\(f.string(from: a))–\(f.string(from: b))"
}
