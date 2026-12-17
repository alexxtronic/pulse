import WidgetKit
import SwiftUI

struct PulseEntry: TimelineEntry {
    var date: Date
    var snapshot: Snapshot
}

struct PulseProvider: TimelineProvider {
    func placeholder(in context: Context) -> PulseEntry { PulseEntry(date: Date(), snapshot: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (PulseEntry) -> Void) {
        completion(PulseEntry(date: Date(), snapshot: context.isPreview ? (PulseStore.load() ?? Self.sample) : current()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PulseEntry>) -> Void) {
        let entry = PulseEntry(date: Date(), snapshot: current())
        // Ask to be refreshed again in a minute; Pulse also nudges WidgetKit while it runs.
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(60))))
    }

    /// Fresh data from the Pulse app if it's running, otherwise measure the basics here.
    private func current() -> Snapshot {
        if let s = PulseStore.load(), Date().timeIntervalSince(s.date) < 90 { return s }
        let r = SystemReader()
        var s = Snapshot()
        let cpu = r.readCPUBlocking()
        s.cpu = cpu.total; s.cpuUser = cpu.user; s.cpuSystem = cpu.system
        s.memory = r.readMemory()
        s.battery = r.readBattery()
        s.thermal = SystemReader.thermalLabel()
        s.temps = TemperatureReader().read()
        s.fromApp = false
        return s
    }

    static let sample: Snapshot = {
        var s = Snapshot()
        s.cpu = 0.23; s.memory = MemoryInfo(total: 24 << 30, app: 9 << 30, wired: 3 << 30, compressed: 1 << 30)
        s.battery = BatteryInfo(percent: 82, minutesRemaining: 312, systemWatts: 9.4)
        s.temps = Thermals(chipMax: 48, chipAvg: 45, battery: 33, ssd: 38)
        s.apps = [
            AppUsage(id: "a", name: "Safari", watts: 2.1, avgWatts: 2.1, cpu: 12, memory: 1 << 30, processCount: 6, energyUsedWh: 0, isApp: true),
            AppUsage(id: "b", name: "Music", watts: 0.6, avgWatts: 0.6, cpu: 3, memory: 300 << 20, processCount: 2, energyUsedWh: 0, isApp: true),
            AppUsage(id: "c", name: "Mail", watts: 0.2, avgWatts: 0.2, cpu: 1, memory: 200 << 20, processCount: 1, energyUsedWh: 0, isApp: true),
        ]
        s.powerHistory = [6, 7, 9, 8, 10, 9, 12, 9, 8, 9]
        s.cpuHistory = [0.1, 0.2, 0.3, 0.2, 0.25, 0.2, 0.3, 0.23]
        return s
    }()
}

struct PulseWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: PulseEntry

    var body: some View {
        let theme = PulseTheme.make(entry.snapshot.theme ?? .standard)
        PulseFace(snapshot: entry.snapshot, size: family == .systemSmall ? .small : family == .systemLarge ? .large : .medium,
                  mode: entry.snapshot.listMode ?? .memory)
            .widgetURL(URL(string: "pulse://dashboard"))
            .environment(\.pulseTheme, theme)
            .modifier(DarkIf(on: theme.forcesDark))
            .containerBackground(for: .widget) { ThemeBackdrop(kind: theme.kind) }
    }
}

@main
struct PulseWidgetBundle: WidgetBundle {
    var body: some Widget { PulseWidget() }
}

struct PulseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PulseWidget", provider: PulseProvider()) { PulseWidgetView(entry: $0) }
            .configurationDisplayName("Pulse")
            .description("CPU, memory, battery and which apps are draining your battery. Click for details.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
