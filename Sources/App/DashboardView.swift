import SwiftUI
import Charts
import AppKit

enum DashTab: String, CaseIterable, Identifiable {
    case energy = "Energy", cpu = "CPU", memory = "Memory", battery = "Battery", ai = "AI"
    var id: String { rawValue }
}

struct DashboardView: View {
    @ObservedObject var monitor: Monitor
    var coreSummary: String
    @StateObject private var ui = DashUI()

    private var s: Snapshot { monitor.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            RamBar(memory: s.memory, height: 12)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
            statCards
            Picker("", selection: $ui.tab) {
                ForEach(DashTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 480)

            Group {
                switch ui.tab {
                case .energy: EnergyTab(monitor: monitor)
                case .cpu: CPUTab(monitor: monitor, coreSummary: coreSummary)
                case .memory: MemoryTab(monitor: monitor)
                case .battery: BatteryTab(monitor: monitor)
                case .ai: AIUsageTab(usage: monitor.aiUsage)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(minWidth: 860, minHeight: 670)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            HStack(spacing: 5) {
                Circle().fill(.green).frame(width: 7, height: 7)
                Text("Live · every second").font(.caption).foregroundStyle(.secondary)
            }
            if s.thermal != "Nominal" {
                Label("Running hot (\(s.thermal)) — macOS is slowing the chip to cool it", systemImage: "thermometer.sun.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(s.thermal == "Fair" ? Color.orange : Color.red))
                    .help("Thermal state: \(s.thermal). Fans speed up first; if that isn't enough, macOS lowers performance.")
            } else if let last = monitor.insights.lastThrottled, Date().timeIntervalSince(last) < 3600 {
                Label("Throttled \(Fmt.duration(Double(monitor.insights.throttledSeconds))) recently", systemImage: "thermometer.medium")
                    .font(.caption).foregroundStyle(.orange)
            }
            Spacer()
            Text("\(coreSummary) · up \(Fmt.duration(s.uptime))").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var statCards: some View {
        let h = monitor.history
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 7), spacing: 12) {
            StatCard(title: "CPU", value: Fmt.percent(s.cpu), detail: String(format: "user %.0f%% · sys %.0f%%", s.cpuUser * 100, s.cpuSystem * 100),
                     color: PulseColor.cpu, series: h.suffix(60).map(\.cpu), maxValue: 1)
            StatCard(title: "Memory", value: Fmt.bytes(s.memory.used), detail: "of \(Fmt.bytes(s.memory.total, decimals: 0)) · \(s.memory.pressureLabel)",
                     color: PulseColor.memory, series: h.suffix(60).map(\.memFraction), maxValue: 1)
            StatCard(title: "Power draw", value: Fmt.watts(s.systemWatts), detail: "apps \(Fmt.watts(monitor.cpuWatts + monitor.gpuWatts))",
                     color: PulseColor.power, series: h.suffix(60).map(\.systemWatts))
            StatCard(title: "Battery", value: s.battery.map { String(format: "%.0f%%", $0.percent) } ?? "—",
                     detail: batteryDetail, color: PulseColor.battery(s.battery), series: h.suffix(60).compactMap(\.batteryPercent), maxValue: 100)
            StatCard(title: "Temperature", value: Fmt.temp(s.temps?.chipMax),
                     detail: "batt \(s.temps?.battery.map { String(format: "%.0f°", $0) } ?? "—") · SSD \(s.temps?.ssd.map { String(format: "%.0f°", $0) } ?? "—")",
                     color: PulseColor.temp(s.temps?.chipMax), series: h.suffix(60).compactMap(\.chipTemp))
            StatCard(title: "Network", value: "↓ " + Fmt.rate(s.netIn), detail: "↑ " + Fmt.rate(s.netOut),
                     color: PulseColor.net, series: h.suffix(60).map { $0.netIn + $0.netOut })
            StatCard(title: "Disk", value: Fmt.bytes(s.diskFree, decimals: 0) + " free", detail: "of \(Fmt.bytes(s.diskTotal, decimals: 0))",
                     color: .gray, series: [], fraction: s.diskTotal > 0 ? 1 - Double(s.diskFree) / Double(s.diskTotal) : 0)
        }
    }

    private var batteryDetail: String {
        guard let b = s.battery else { return "No battery" }
        if b.fullyCharged || (b.onAC && !b.isCharging) { return "On power adapter" }
        if b.isCharging { return "Full in \(Fmt.minutes(b.minutesRemaining))" }
        return "\(Fmt.minutes(b.minutesRemaining)) remaining"
    }
}

final class DashUI: ObservableObject { @Published var tab: DashTab = .energy }

final class EnergyUI: ObservableObject {
    @Published var sortOrder = [KeyPathComparator(\AppUsage.avgWatts, order: .reverse)]
    @Published var selection: AppUsage.ID?
    @Published var showBackground = false
}

// MARK: - Building blocks

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

struct StatCard: View {
    var title: String, value: String, detail: String, color: Color
    var series: [Double]
    var maxValue: Double? = nil
    var fraction: Double? = nil
    var body: some View {
        Card(title: title) {
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1)).tint(color).frame(height: 18)
            } else {
                Sparkline(values: series, color: color, maxValue: maxValue).frame(height: 18)
            }
        }
    }
}

struct PowerRow: View {
    var label: String, value: Double, bold = false
    var body: some View {
        HStack {
            Text(label).foregroundStyle(bold ? .primary : .secondary)
            Spacer()
            Text(Fmt.watts(value)).fontWeight(bold ? .bold : .semibold).monospacedDigit()
        }
        .font(.system(size: 12))
    }
}

struct Fact: View {
    var label: String, value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UsageList: View {
    var apps: [AppUsage]
    var value: (AppUsage) -> Double
    var label: (AppUsage) -> String
    var color: Color
    var body: some View {
        let top = max(apps.map(value).max() ?? 1, 0.0001)
        VStack(spacing: 7) {
            ForEach(apps) { a in
                HStack(spacing: 8) {
                    AppIconView(app: a, size: 18)
                    Text(a.name).lineLimit(1).frame(width: 170, alignment: .leading)
                    GeometryReader { g in
                        Capsule().fill(color.opacity(0.15)).overlay(alignment: .leading) {
                            Capsule().fill(color).frame(width: max(3, g.size.width * value(a) / top))
                        }
                    }.frame(height: 6)
                    Text(label(a)).monospacedDigit().frame(width: 80, alignment: .trailing)
                }.font(.system(size: 12))
            }
        }
    }
}

// MARK: - Energy

struct EnergyTab: View {
    @ObservedObject var monitor: Monitor
    @StateObject private var ui = EnergyUI()

    private var s: Snapshot { monitor.snapshot }
    private var otherWatts: Double { max(0, s.systemWatts - monitor.cpuWatts - monitor.gpuWatts) }
    private var capacityWh: Double { s.battery?.capacityWh ?? 0 }
    private var rows: [AppUsage] {
        (ui.showBackground ? s.apps : s.apps.filter(\.isApp)).sorted(using: ui.sortOrder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Card(title: "Power over the last 5 minutes") {
                    Chart(monitor.history) { p in
                        AreaMark(x: .value("Time", p.date), y: .value("W", p.appsWatts + p.gpuWatts), series: .value("s", "Apps"))
                            .foregroundStyle(by: .value("Source", "Apps (CPU + GPU)"))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.date), y: .value("W", p.systemWatts), series: .value("s", "Mac"))
                            .foregroundStyle(by: .value("Source", "Whole Mac"))
                            .interpolationMethod(.monotone)
                    }
                    .chartForegroundStyleScale(["Apps (CPU + GPU)": PulseColor.power.opacity(0.45), "Whole Mac": PulseColor.power])
                    .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Double.self) ?? 0, specifier: "%.0f") W") } } }
                    .frame(height: 120)
                }
                Card(title: "Where the power goes now") {
                    VStack(spacing: 7) {
                        PowerRow(label: "Whole Mac", value: s.systemWatts, bold: true)
                        PowerRow(label: "Apps · CPU", value: monitor.cpuWatts)
                        PowerRow(label: "Apps · GPU", value: monitor.gpuWatts)
                        PowerRow(label: "Display & other hardware", value: otherWatts)
                    }
                    if capacityWh > 0, s.systemWatts > 0.5 {
                        Text("At this rate a full battery lasts \(Fmt.minutes(Int(capacityWh / s.systemWatts * 60))).")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: 230)
            }

            HStack {
                Text("Apps · power, network and disk").font(.headline)
                Spacer()
                Toggle("Include background processes", isOn: $ui.showBackground).toggleStyle(.checkbox).font(.caption)
            }

            Table(rows, selection: $ui.selection, sortOrder: $ui.sortOrder) {
                TableColumn("App", value: \.name) { a in
                    HStack(spacing: 6) { AppIconView(app: a, size: 16); Text(a.name).lineLimit(1) }
                }.width(min: 160, ideal: 200)
                TableColumn("Power", value: \.avgWatts) { a in
                    Text(Fmt.watts(a.avgWatts)).monospacedDigit().fontWeight(.semibold).help("1-minute average · now \(Fmt.watts(a.watts))")
                }.width(60)
                TableColumn("Share", value: \.avgWatts) { a in
                    Text(s.systemWatts > 0 ? String(format: "%.1f%%", a.avgWatts / s.systemWatts * 100) : "—").monospacedDigit()
                        .help("Share of the whole Mac's power")
                }.width(55)
                TableColumn("Battery / hr", value: \.avgWatts) { a in
                    Text(capacityWh > 0 ? String(format: "%.1f%%", a.avgWatts / capacityWh * 100) : "—").monospacedDigit()
                }.width(75)
                TableColumn("Used", value: \.energyUsedWh) { a in
                    Text(String(format: "%.2f Wh", a.energyUsedWh)).monospacedDigit()
                        .help(capacityWh > 0 ? String(format: "%.2f%% of a full battery since Pulse started watching", a.energyUsedWh / capacityWh * 100) : "")
                }.width(65)
                TableColumn("CPU", value: \.cpu) { Text(String(format: "%.1f%%", $0.cpu)).monospacedDigit() }.width(55)
                TableColumn("Memory", value: \.memory) { Text(Fmt.bytes($0.memory)).monospacedDigit() }.width(70)
                TableColumn("Network /s", value: \.netTotal) { a in
                    Text(a.netTotal < 1 ? "—" : "↓\(shortRate(a.netIn)) ↑\(shortRate(a.netOut))").monospacedDigit().lineLimit(1)
                        .help("Download \(Fmt.rate(a.netIn)) · upload \(Fmt.rate(a.netOut))")
                }.width(min: 95, ideal: 105)
                TableColumn("Disk /s", value: \.diskTotal) { a in
                    Text(a.diskTotal < 1 ? "—" : "R \(shortRate(a.diskRead)) W \(shortRate(a.diskWrite))").monospacedDigit().lineLimit(1)
                        .help("Reading \(Fmt.rate(a.diskRead)) · writing \(Fmt.rate(a.diskWrite))")
                }.width(min: 105, ideal: 115)
            }
            .frame(minHeight: 150)

            if let id = ui.selection, let app = s.apps.first(where: { $0.id == id }) {
                ProcessBreakdown(app: app)
            } else {
                Text("Select an app to see its individual processes. Power is a 1-minute average; “Share” is that app’s portion of the whole Mac’s power; “Battery / hr” is how much of a full charge it would use in an hour at this rate; “Used” is energy since Pulse started. Network and disk are live transfer rates. Click any column to sort, hover for details.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Compact rate for table cells: 512B, 4K, 1.2M (per second).
func shortRate(_ bps: Double) -> String {
    if bps >= 1_048_576 { return String(format: "%.1fM", bps / 1_048_576) }
    if bps >= 1024 { return String(format: "%.0fK", bps / 1024) }
    return String(format: "%.0fB", bps)
}

struct ProcessBreakdown: View {
    var app: AppUsage
    var body: some View {
        Card(title: "\(app.name) · \(app.processCount) processes") {
            HStack(spacing: 10) {
                if let p = app.bundlePath {
                    Button("Show in Finder") { NSWorkspace.shared.selectFile(p, inFileViewerRootedAtPath: "") }
                }
                Spacer()
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(app.processes.prefix(30)) { p in
                        HStack {
                            Text(p.name).lineLimit(1)
                            Text("pid \(p.pid)").foregroundStyle(.tertiary)
                            Spacer()
                            Text(Fmt.watts(p.watts)).frame(width: 70, alignment: .trailing)
                            Text(String(format: "%.1f%%", p.cpu)).frame(width: 60, alignment: .trailing)
                            Text(Fmt.bytes(p.memory)).frame(width: 70, alignment: .trailing)
                        }
                        .font(.system(size: 11)).monospacedDigit()
                    }
                }
            }
            .frame(maxHeight: 90)
        }
    }
}

// MARK: - CPU

struct CPUTab: View {
    @ObservedObject var monitor: Monitor
    var coreSummary: String
    private var s: Snapshot { monitor.snapshot }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Card(title: "CPU usage over the last 5 minutes") {
                        Chart(monitor.history) { p in
                            AreaMark(x: .value("Time", p.date), y: .value("%", p.cpuUser * 100))
                                .foregroundStyle(by: .value("Kind", "User"))
                            AreaMark(x: .value("Time", p.date), y: .value("%", p.cpuSystem * 100))
                                .foregroundStyle(by: .value("Kind", "System"))
                        }
                        .chartForegroundStyleScale(["User": PulseColor.cpu, "System": Color.red.opacity(0.7)])
                        .chartYScale(domain: 0...100)
                        .frame(height: 150)
                    }
                    Card(title: "Chip temperature · \(Fmt.temp(s.temps?.chipMax))") {
                        Chart(monitor.history) { p in
                            if let t = p.chipTemp {
                                LineMark(x: .value("Time", p.date), y: .value("°C", t))
                                    .foregroundStyle(PulseColor.temp(s.temps?.chipMax))
                                    .interpolationMethod(.monotone)
                            }
                        }
                        .chartYScale(domain: 20...110)
                        .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Double.self) ?? 0, specifier: "%.0f")°") } } }
                        .frame(height: 150)
                    }
                    .frame(width: 300)
                }
                HStack(alignment: .top, spacing: 12) {
                    Card(title: "Cores (\(s.perCore.count))") {
                        HStack(alignment: .bottom, spacing: 4) {
                            ForEach(Array(s.perCore.enumerated()), id: \.offset) { i, v in
                                VStack(spacing: 3) {
                                    GeometryReader { g in
                                        VStack { Spacer(minLength: 0)
                                            RoundedRectangle(cornerRadius: 3).fill(PulseColor.load(v, base: PulseColor.cpu))
                                                .frame(height: max(2, g.size.height * v))
                                        }
                                        .background(RoundedRectangle(cornerRadius: 3).fill(PulseColor.cpu.opacity(0.1)))
                                    }
                                    Text("\(i + 1)").font(.system(size: 9)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(height: 110)
                        Text(coreSummary).font(.caption).foregroundStyle(.secondary)
                    }
                    Card(title: "System") {
                        Fact(label: "Load average (1 / 5 / 15 min)", value: s.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: " / "))
                        Fact(label: "Chip temperature (hottest / average)", value: "\(Fmt.temp(s.temps?.chipMax)) / \(Fmt.temp(s.temps?.chipAvg))")
                        Fact(label: "Battery · SSD", value: "\(Fmt.temp(s.temps?.battery)) · \(Fmt.temp(s.temps?.ssd))")
                        Fact(label: "Thermal state", value: s.thermal + (monitor.insights.throttledSeconds > 0
                            ? " · throttled \(Fmt.duration(Double(monitor.insights.throttledSeconds)))" : ""))
                        Fact(label: "Uptime", value: Fmt.duration(s.uptime))
                        Fact(label: "Running processes", value: "\(s.apps.reduce(0) { $0 + $1.processCount })")
                    }
                    .frame(width: 240)
                }
                CoolingCard(monitor: monitor)
                Card(title: "Top CPU users (100% = one full core)") {
                    UsageList(apps: Array(s.apps.sorted { $0.cpu > $1.cpu }.prefix(10)), value: \.cpu,
                              label: { String(format: "%.1f%%", $0.cpu) }, color: PulseColor.cpu)
                }
            }
        }
    }
}

// MARK: - Memory

struct MemoryTab: View {
    @ObservedObject var monitor: Monitor
    private var m: MemoryInfo { monitor.snapshot.memory }

    private var swapNow: String {
        let page = Double(vm_kernel_page_size)
        let i = monitor.insights.swapInRate * page, o = monitor.insights.swapOutRate * page
        return i + o < 1 ? "None" : "in \(Fmt.rate(i)) · out \(Fmt.rate(o))"
    }

    /// Is this Mac short on memory? Pressure, swap and compression together tell the story.
    private var verdict: String {
        let swapping = monitor.insights.swapInRate + monitor.insights.swapOutRate > 0
        if m.pressure >= 4 { return "Memory is critically short: macOS is swapping to disk and apps will feel slow. Quit something heavy." }
        if m.pressure >= 2 || swapping { return "Memory is getting tight: macOS is \(swapping ? "swapping to disk" : "compressing hard") to make room." }
        if m.swapUsed > 0 { return "Fine right now. Some memory was swapped to disk earlier, which is normal after heavy use." }
        return "Plenty of memory: no swapping, and compression is doing its job quietly."
    }

    var body: some View {
        let parts: [(String, UInt64, Color)] = [
            ("App", m.app, PulseColor.memory), ("Wired", m.wired, .orange), ("Compressed", m.compressed, .pink),
            ("Cached files", m.cached, .teal), ("Free", m.free, .gray.opacity(0.35)),
        ]
        ScrollView {
            VStack(spacing: 12) {
                Card(title: "Memory breakdown · \(Fmt.bytes(m.total, decimals: 0)) total") {
                    GeometryReader { g in
                        HStack(spacing: 2) {
                            ForEach(parts, id: \.0) { p in
                                RoundedRectangle(cornerRadius: 4).fill(p.2)
                                    .frame(width: max(0, g.size.width * Double(p.1) / Double(max(m.total, 1)) - 2))
                            }
                        }
                    }.frame(height: 22)
                    HStack(spacing: 16) {
                        ForEach(parts, id: \.0) { p in
                            HStack(spacing: 5) {
                                Circle().fill(p.2).frame(width: 8, height: 8)
                                Text(p.0).foregroundStyle(.secondary)
                                Text(Fmt.bytes(p.1)).fontWeight(.semibold).monospacedDigit()
                            }.font(.caption)
                        }
                    }
                }
                MemoryHistoryCard(history: monitor.memoryHistory)
                HStack(alignment: .top, spacing: 12) {
                    Card(title: "Top memory users") {
                        UsageList(apps: Array(monitor.snapshot.apps.sorted { $0.memory > $1.memory }.prefix(10)), value: { Double($0.memory) },
                                  label: { Fmt.bytes($0.memory) }, color: PulseColor.memory)
                    }
                    Card(title: "Health") {
                        Fact(label: "Memory pressure", value: m.pressureLabel)
                        Fact(label: "Memory load", value: "\(Fmt.percent(m.load)) · \(Fmt.bytes(m.available)) available")
                        Fact(label: "In use", value: "\(Fmt.bytes(m.used)) (\(Fmt.percent(m.usedFraction)) incl. compressed)")
                        Fact(label: "Swap used", value: m.swapTotal > 0 ? "\(Fmt.bytes(m.swapUsed)) of \(Fmt.bytes(m.swapTotal))" : "None")
                        if let r = m.compressionRatio, let orig = m.compressedOriginal {
                            Fact(label: "Compression", value: "\(Fmt.bytes(orig)) → \(Fmt.bytes(m.compressed)) (\(String(format: "%.1f×", r)))")
                        }
                        Fact(label: "Swap activity now", value: swapNow)
                        Text(verdict).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 280)
                }
            }
        }
    }
}

// MARK: - Battery

final class DashStripState: ObservableObject {
    let viewport = StripViewport(maxSpan: 3 * 3600)
    @Published var selection: StripSelection?
    var anchor: CGPoint = .zero
    var chartRect: CGRect = .zero
    var lastDrag: CGFloat = 0
}

/// Battery since the last full charge: drag to scroll back, click a peak (or any moment) for details.
struct BatteryHistoryCard: View {
    @ObservedObject var history: BatteryHistory
    @StateObject private var st = DashStripState()

    var body: some View {
        Card(title: nil) {
            BatteryStrip(history: history, viewport: st.viewport, chartHeight: 150, large: true)
                .coordinateSpace(name: "pulseFace")
                .onPreferenceChange(StripChartFrameKey.self) { st.chartRect = $0 }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4)
                    .onChanged { v in
                        st.viewport.scroll(points: v.translation.width - st.lastDrag, width: st.chartRect.width, history: history)
                        st.lastDrag = v.translation.width
                    }
                    .onEnded { _ in st.lastDrag = 0 })
                .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named("pulseFace")).onEnded { v in
                    guard st.chartRect.insetBy(dx: 0, dy: -8).contains(v.location),
                          let sel = StripGeometry.hit(x: v.location.x, rect: st.chartRect, history: history, viewport: st.viewport) else { return }
                    st.anchor = v.location
                    st.selection = sel
                })
                .popover(item: $st.selection, attachmentAnchor: .rect(.rect(CGRect(origin: st.anchor, size: CGSize(width: 1, height: 1)))), arrowEdge: .top) {
                    StripSelectionView(selection: $0)
                }
            HStack(spacing: 8) {
                Button { st.viewport.scroll(points: 200, width: max(st.chartRect.width, 1), history: history) } label: { Label("Earlier", systemImage: "chevron.left") }
                Button { st.viewport.scroll(points: -200, width: max(st.chartRect.width, 1), history: history) } label: { Label("Later", systemImage: "chevron.right") }
                Button("Now") { st.viewport.offset = 0 }.disabled(st.viewport.offset < 1)
                Spacer()
                Text("Drag the chart to scroll back to your last full charge. Click a ● peak or any moment for details.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .controlSize(.small)
        }
    }
}

struct BatteryTab: View {
    @ObservedObject var monitor: Monitor
    private var s: Snapshot { monitor.snapshot }

    var body: some View {
        if let b = s.battery {
            ScrollView {
                VStack(spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        Card(title: "Charge") {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(String(format: "%.0f%%", b.percent)).font(.system(size: 44, weight: .bold, design: .rounded))
                                    .foregroundStyle(PulseColor.battery(b))
                                Text(state(b)).foregroundStyle(.secondary)
                            }
                            ProgressView(value: b.percent / 100).tint(PulseColor.battery(b))
                            BatteryEstimates(battery: b, history: monitor.batteryHistory)
                        }
                        Card(title: "Power") {
                            Fact(label: "Whole Mac is using", value: Fmt.watts(b.systemWatts))
                            Fact(label: b.batteryWatts >= 0 ? "Flowing into battery" : "Drawn from battery", value: Fmt.watts(abs(b.batteryWatts)))
                            Fact(label: "Power adapter", value: adapterText(b))
                            let st = chargeStatus(b)
                            Fact(label: "Charging", value: st.text)
                            if let d = st.detail { Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        }
                        .frame(width: 300)
                    }
                    BatteryHistoryCard(history: monitor.batteryHistory)
                    HStack(alignment: .top, spacing: 12) {
                        AppEnergyCard(history: monitor.batteryHistory)
                        SleepCard(history: monitor.batteryHistory, monitor: monitor)
                    }
                    HStack(alignment: .top, spacing: 12) {
                    Card(title: "Battery level and draw over the last 5 minutes") {
                        Chart(monitor.history) { p in
                            LineMark(x: .value("Time", p.date), y: .value("W", p.systemWatts), series: .value("s", "Draw"))
                                .foregroundStyle(by: .value("Series", "Power draw (W)"))
                            if let pct = p.batteryPercent {
                                LineMark(x: .value("Time", p.date), y: .value("W", pct / 100 * max(20, (monitor.history.map(\.systemWatts).max() ?? 20))), series: .value("s", "Level"))
                                    .foregroundStyle(by: .value("Series", "Charge level (scaled)"))
                            }
                        }
                        .chartForegroundStyleScale(["Power draw (W)": PulseColor.power, "Charge level (scaled)": Color.green])
                        .frame(height: 130)
                    }
                    BatteryTempCard(history: monitor.batteryHistory, current: b.temperatureC)
                    }
                    Card(title: "Battery details") {
                        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 14) {
                            GridRow {
                                Fact(label: "Health", value: String(format: "%.0f%%", b.healthPercent))
                                Fact(label: "Condition", value: b.condition)
                                Fact(label: "Cycle count", value: "\(b.cycleCount)")
                                Fact(label: "Temperature", value: b.temperatureC.map { String(format: "%.1f °C", $0) } ?? "—")
                            }
                            GridRow {
                                Fact(label: "Full-charge capacity", value: "\(b.maxCapacity) mAh")
                                Fact(label: "Design capacity", value: "\(b.designCapacity) mAh")
                                Fact(label: "Charge now", value: "\(b.currentCapacity) mAh")
                                Fact(label: "Energy when full", value: String(format: "%.1f Wh", b.capacityWh))
                            }
                            GridRow {
                                Fact(label: "Voltage", value: String(format: "%.2f V", b.voltage))
                                Fact(label: "Current", value: String(format: "%.2f A", b.amperage))
                                Fact(label: b.isCharging ? "Time to full" : "Time remaining", value: Fmt.minutes(b.minutesRemaining))
                                Fact(label: "Full battery at this draw", value: b.systemWatts > 0.5 ? Fmt.minutes(Int(b.capacityWh / b.systemWatts * 60)) : "—")
                            }
                        }
                    }
                }
            }
        } else {
            Text("This Mac has no battery.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func adapterText(_ b: BatteryInfo) -> String {
        guard b.onAC else { return "Not connected" }
        var parts: [String] = []
        if let n = b.adapterName { parts.append(n) }
        if let w = b.adapterWatts, !(b.adapterName ?? "").contains("W") { parts.append("\(w) W") }
        if let v = b.adapterVolts { parts.append(String(format: "%.0f V", v)) }
        return parts.isEmpty ? "Connected" : parts.joined(separator: " · ")
    }

    private func state(_ b: BatteryInfo) -> String {
        if b.fullyCharged { return "Fully charged" }
        if b.isCharging { return "Charging · full in \(Fmt.minutes(b.minutesRemaining))" }
        if b.onAC { return "On power adapter, not charging" }
        return "On battery · \(Fmt.minutes(b.minutesRemaining)) left"
    }
}
