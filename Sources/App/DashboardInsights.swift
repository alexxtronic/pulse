import SwiftUI
import Charts

// MARK: - CPU tab: GPU and fans

struct CoolingCard: View {
    @ObservedObject var monitor: Monitor
    private var ins: Insights { monitor.insights }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Card(title: "Graphics · \(ins.gpuBusy.map { Fmt.percent($0) } ?? "—") busy") {
                Chart(monitor.history) { p in
                    if let g = p.gpuBusy {
                        AreaMark(x: .value("Time", p.date), y: .value("%", g * 100))
                            .foregroundStyle(LinearGradient(colors: [Color.purple.opacity(0.5), Color.purple.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.date), y: .value("%", g * 100)).foregroundStyle(Color.purple).interpolationMethod(.monotone)
                    }
                }
                .chartYScale(domain: 0...100)
                .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") } } }
                .frame(height: 90)
                HStack(spacing: 16) {
                    Text("Power \(Fmt.watts(monitor.gpuWatts))")
                    if ins.gpuMemory > 0 { Text("Memory in use \(Fmt.bytes(ins.gpuMemory))") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Card(title: "Fans") {
                if ins.fans.isEmpty {
                    Text("This Mac has no fans, or they can't be read.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(ins.fans) { f in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(ins.fans.count == 2 ? (f.id == 0 ? "Left fan" : "Right fan") : "Fan \(f.id + 1)").font(.system(size: 12))
                                Spacer()
                                Text(f.rpm < 1 ? "Off" : String(format: "%.0f rpm", f.rpm)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            }
                            GeometryReader { g in
                                Capsule().fill(Color.cyan.opacity(0.15)).overlay(alignment: .leading) {
                                    Capsule().fill(f.level > 0.7 ? Color.orange : Color.cyan).frame(width: f.rpm < 1 ? 0 : max(4, g.size.width * f.level))
                                }
                            }.frame(height: 6)
                        }
                    }
                    Text(fanNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 260)
        }
    }

    private var fanNote: String {
        let maxLevel = ins.fans.map(\.level).max() ?? 0
        let range = ins.fans.first.map { String(format: "%.0f–%.0f rpm", $0.minRPM, $0.maxRPM) } ?? ""
        if ins.fans.allSatisfy({ $0.rpm < 1 }) { return "Off: the Mac is cool enough to run silently. Range \(range)." }
        if maxLevel > 0.7 { return "Working hard to cool the chip. Range \(range)." }
        return "Spinning gently. Range \(range)."
    }
}

// MARK: - Battery tab

/// What macOS's charger status means, in plain words.
func chargeStatus(_ b: BatteryInfo) -> (text: String, detail: String?) {
    if !b.onAC { return ("On battery", nil) }
    if b.isCharging {
        if b.chargingThermallyLimited == true { return ("Charging slowly", "The battery is warm, so macOS is charging it gently.") }
        return ("Charging", nil)
    }
    if b.fullyCharged || b.percent >= 99 { return ("Full", "Running straight from the power adapter.") }
    if let t = b.temperatureC, t > 35 { return ("Paused: battery is warm", "Charging resumes once it cools down.") }
    if (75...85).contains(b.percent) {
        return ("Holding at \(Int(b.percent))%", "Optimized Battery Charging waits at about 80% and finishes before you usually unplug, to slow battery wear.")
    }
    return ("Paused by macOS", b.notChargingReason.map { "macOS reports reason code 0x\(String($0, radix: 16))." })
}

struct BatteryEstimates: View {
    var battery: BatteryInfo
    @ObservedObject var history: BatteryHistory

    var body: some View {
        let b = battery
        VStack(alignment: .leading, spacing: 4) {
            if b.onAC {
                if b.isCharging, b.amperage > 0.05, b.maxCapacity > b.currentCapacity {
                    let hours = Double(b.maxCapacity - b.currentCapacity) / (b.amperage * 1000)
                    line("Full in about", Fmt.minutes(Int(hours * 60)), "at \(Fmt.watts(b.batteryWatts)) into the battery")
                }
            } else {
                if let rate = history.awakeDrainPerHour {
                    line("At your pace", Fmt.minutes(Int(b.percent / rate * 60)), String(format: "using %.0f%% an hour while awake", rate))
                }
                if b.systemWatts > 0.5, b.capacityWh > 0 {
                    line("At this moment's draw", Fmt.minutes(Int(b.capacityWh * b.percent / 100 / b.systemWatts * 60)), Fmt.watts(b.systemWatts))
                }
                if let m = b.minutesRemaining { line("macOS estimate", Fmt.minutes(m), nil) }
            }
            if b.onAC && !b.isCharging {
                Text("Time-left estimates appear here when you unplug.").font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
    }

    private func line(_ label: String, _ value: String, _ note: String?) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
            if let note { Text("· " + note).foregroundStyle(.tertiary) }
        }
        .font(.system(size: 12))
    }
}

struct AppEnergyCard: View {
    @ObservedObject var history: BatteryHistory

    var body: some View {
        Card(title: history.sinceFull ? "Battery used by app since 100%" : "Battery used by app since unplugging") {
            let apps = Array(history.appEnergy.prefix(8))
            if apps.isEmpty {
                Text("Nothing yet. Pulse adds up each app's share while you're on battery, so this fills in after you unplug.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                let top = max(apps.first?.wh ?? 1, 0.0001)
                VStack(spacing: 7) {
                    ForEach(apps) { a in
                        HStack(spacing: 8) {
                            LoggedAppIcon(app: LoggedApp(name: a.name, watts: 0, iconFile: a.iconFile))
                            Text(a.name).lineLimit(1).frame(width: 150, alignment: .leading)
                            GeometryReader { g in
                                Capsule().fill(PulseColor.power.opacity(0.15)).overlay(alignment: .leading) {
                                    Capsule().fill(PulseColor.power).frame(width: max(3, g.size.width * a.wh / top))
                                }
                            }.frame(height: 6)
                            Text(a.percentOfBattery.map { String(format: "%.1f%%", $0) } ?? "—").fontWeight(.semibold).monospacedDigit()
                                .frame(width: 48, alignment: .trailing)
                            Text(String(format: "%.2f Wh", a.wh)).foregroundStyle(.secondary).monospacedDigit().frame(width: 64, alignment: .trailing)
                        }
                        .font(.system(size: 12))
                    }
                }
                if let lead = apps.first, let pct = lead.percentOfBattery {
                    Text("\(lead.name) used about \(String(format: "%.0f", max(pct, 1)))% of your battery\(history.detailedSince.map { " since \($0.formatted(date: .omitted, time: .shortened))" } ?? "").")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct SleepCard: View {
    @ObservedObject var history: BatteryHistory
    @ObservedObject var monitor: Monitor

    var body: some View {
        let sleeps = history.sleeps
        let asleep = sleeps.reduce(0) { $0 + $1.duration }
        let wakes = sleeps.reduce(0) { $0 + $1.darkWakes }
        let onBattery = sleeps.filter { !$0.onAC }
        let asleepOnBattery = onBattery.reduce(0) { $0 + $1.duration }
        let lost = onBattery.reduce(0.0) { $0 + max(0, ($1.pctStart >= 0 && $1.pctEnd >= 0) ? $1.pctStart - $1.pctEnd : 0) }
        Card(title: "Sleep & wake") {
            if sleeps.isEmpty {
                Text("No sleep since \(history.sinceFull ? "the last full charge" : "unplugging").").font(.caption).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Fact(label: "Asleep", value: Fmt.duration(asleep))
                        Fact(label: "Wake-ups", value: "\(wakes)")
                    }
                    GridRow {
                        Fact(label: "Lost asleep", value: onBattery.isEmpty ? "On power" : String(format: "%.0f%%", lost))
                        Fact(label: "Per hour asleep", value: asleepOnBattery > 1800 ? String(format: "%.1f%%", lost / (asleepOnBattery / 3600)) : "—")
                    }
                }
            }
            Divider()
            Text("KEEPING IT AWAKE NOW").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            let blockers = monitor.insights.blockers
            if blockers.isEmpty {
                Text("Nothing. Your Mac can sleep normally.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(blockers.prefix(5)) { bl in
                HStack(spacing: 6) {
                    if let app = monitor.snapshot.apps.first(where: { $0.processes.contains { $0.pid == bl.pid } }), app.isApp {
                        AppIconView(app: app, size: 16)
                    } else {
                        Image(systemName: bl.isSystem ? "gearshape" : "app").frame(width: 16).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(bl.process)\(bl.name.isEmpty ? "" : " · \(bl.name)")").font(.system(size: 11, weight: .medium)).lineLimit(1)
                        Text("\(bl.kind)\(bl.since.map { " · for \(Fmt.minutes(Int(Date().timeIntervalSince($0) / 60)))" } ?? "")")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .help(bl.isSystem ? "Part of macOS." : "This app has asked macOS not to sleep. Quit it or finish what it's doing to let the Mac sleep.")
            }
        }
        .frame(width: 300)
    }
}

struct BatteryTempCard: View {
    @ObservedObject var history: BatteryHistory
    var current: Double?

    var body: some View {
        let pts = history.entries.filter { $0.btemp != nil }
        let hottest = pts.compactMap(\.btemp).max()
        Card(title: "Battery temperature · \(Fmt.temp(current))") {
            if pts.count < 3 {
                Text("Pulse logs this every 20 seconds; the trend appears after a few minutes.").font(.caption).foregroundStyle(.secondary)
            } else {
                Chart(pts) { e in
                    LineMark(x: .value("Time", e.t), y: .value("°C", e.btemp ?? 0))
                        .foregroundStyle(Color.orange).interpolationMethod(.monotone)
                    RuleMark(y: .value("Ideal", 35)).foregroundStyle(Color.secondary.opacity(0.4)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                .chartYScale(domain: 15...50)
                .chartYAxis { AxisMarks(values: [20, 30, 40, 50]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)°") } } }
                .frame(height: 100)
            }
            Text(note(hottest)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 300)
    }

    private func note(_ hottest: Double?) -> String {
        let peak = hottest.map { " Peak \(Fmt.temp($0))." } ?? ""
        guard let t = current else { return "Batteries last longest below 35 °C." + peak }
        if t >= 40 { return "Hot. Heat wears batteries fastest; let it cool before charging." + peak }
        if t >= 35 { return "Warm. Under 35 °C is best for battery life." + peak }
        return "Comfortable. Under 35 °C is best for battery life." + peak
    }
}
