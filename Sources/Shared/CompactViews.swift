import SwiftUI
import AppKit

enum PulseColor {
    static let cpu = Color(red: 0.25, green: 0.62, blue: 1.0)
    static let memory = Color(red: 0.70, green: 0.45, blue: 1.0)
    static let power = Color(red: 1.0, green: 0.58, blue: 0.20)
    static let net = Color(red: 0.30, green: 0.80, blue: 0.75)

    static func battery(_ b: BatteryInfo?) -> Color {
        guard let b else { return .gray }
        if b.isCharging || b.onAC { return .green }
        if b.percent <= 10 { return .red }
        if b.percent <= 20 { return .orange }
        return .green
    }
    static func load(_ f: Double, base: Color) -> Color { f > 0.9 ? .red : f > 0.75 ? .orange : base }
    /// Chip temperature: green when cool, yellow when warm, orange when hot, red near throttling.
    static func temp(_ c: Double?) -> Color {
        guard let c else { return .gray }
        if c >= 90 { return .red }
        if c >= 75 { return .orange }
        if c >= 60 { return .yellow }
        return .green
    }
}

enum WidgetSizeKind: String, CaseIterable { case small, medium, large }

struct RingGauge: View {
    @Environment(\.pulseTheme) private var theme
    var value: Double
    var color: Color
    var title: String
    var center: String

    var body: some View {
        let w = theme.ringWidth
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(color.opacity(theme.trackOpacity), lineWidth: w)
                if theme.ringTicks {
                    // Sci-fi instrument ticks around the dial
                    Circle()
                        .stroke(theme.primary.opacity(0.35), style: StrokeStyle(lineWidth: 3, dash: [0.8, 5.2]))
                        .padding(-w * 2.5)
                }
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, value)))
                    .stroke(color, style: StrokeStyle(lineWidth: w, lineCap: theme.ringCap))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: theme.glow ? color.opacity(0.9) : .clear, radius: theme.glow ? 4 : 0)
                Text(center)
                    .font(theme.number(13))
                    .foregroundStyle(theme.primary)
                    .monospacedDigit()
                    .minimumScaleFactor(0.55)
                    .lineLimit(1)
                    .padding(.horizontal, max(w, 4))
                    .shadow(color: theme.glow ? color.opacity(0.6) : .clear, radius: theme.glow ? 3 : 0)
            }
            .padding(theme.ringTicks ? w * 2.5 : 0)
            Text(theme.caption(title))
                .font(theme.label(theme.uppercaseLabels ? 8.5 : 10))
                .tracking(theme.labelTracking)
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

struct AppIconView: View {
    var app: AppUsage
    var size: CGFloat = 16
    var body: some View {
        Group {
            if let f = app.iconFile, let img = NSImage(contentsOfFile: f) {
                Image(nsImage: img).resizable().interpolation(.high)
            } else {
                Image(systemName: app.isApp ? "app.dashed" : "gearshape")
                    .resizable().scaledToFit().foregroundStyle(.secondary).padding(size * 0.12)
            }
        }
        .frame(width: size, height: size)
    }
}

struct Sparkline: View {
    @Environment(\.pulseTheme) private var theme
    var values: [Double]
    var color: Color
    var maxValue: Double? = nil

    var body: some View {
        GeometryReader { geo in
            let vals = values.isEmpty ? [0] : values
            let top = max(maxValue ?? (vals.max() ?? 1), 0.0001)
            let step = vals.count > 1 ? geo.size.width / CGFloat(vals.count - 1) : 0
            let pts = vals.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * step, y: geo.size.height * (1 - CGFloat(min(v / top, 1))))
            }
            ZStack {
                Path { p in
                    guard let f = pts.first else { return }
                    p.move(to: CGPoint(x: f.x, y: geo.size.height)); p.addLine(to: f)
                    pts.dropFirst().forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height)); p.closeSubpath()
                }.fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                Path { p in
                    guard let f = pts.first else { return }
                    p.move(to: f); pts.dropFirst().forEach { p.addLine(to: $0) }
                }.stroke(color, style: StrokeStyle(lineWidth: theme.kind == .classy ? 1 : 1.5, lineJoin: .round))
                 .shadow(color: theme.glow ? color : .clear, radius: theme.glow ? 3 : 0)
            }
        }
    }
}

/// What the widget's app list ranks by.
enum ListMode: String, CaseIterable, Codable {
    case memory, battery, cpu

    var title: String {
        switch self {
        case .memory: return "Memory usage"
        case .battery: return "Battery drain"
        case .cpu: return "CPU usage"
        }
    }
    var color: Color {
        switch self {
        case .memory: return PulseColor.memory
        case .battery: return PulseColor.power
        case .cpu: return PulseColor.cpu
        }
    }
    func value(_ a: AppUsage) -> Double {
        switch self {
        case .memory: return Double(a.memory)
        case .battery: return a.avgWatts
        case .cpu: return a.cpu
        }
    }
    func label(_ a: AppUsage) -> String {
        switch self {
        case .memory: return Fmt.bytes(a.memory)
        case .battery: return Fmt.watts(a.avgWatts)
        case .cpu: return String(format: "%.0f%%", a.cpu)
        }
    }
}

/// Where the list header sits inside the widget, so the live widget can make it clickable.
struct ListHeaderFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let n = nextValue(); if n != .zero { value = n } }
}

/// One row of the app list.
struct AppStatRow: View {
    @Environment(\.pulseTheme) private var theme
    var app: AppUsage
    var mode: ListMode
    var maxValue: Double

    var body: some View {
        let c = theme.listColor(mode)
        HStack(spacing: 6) {
            AppIconView(app: app, size: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(app.name).font(theme.text(11, .medium)).foregroundStyle(theme.primary).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(mode.label(app)).font(theme.text(11, .semibold)).foregroundStyle(theme.primary).monospacedDigit()
                }
                GeometryReader { g in
                    Capsule().fill(c.opacity(theme.trackOpacity))
                        .overlay(alignment: .leading) {
                            Capsule().fill(c)
                                .frame(width: max(2, g.size.width * CGFloat(min(1, mode.value(app) / max(maxValue, 0.000001)))))
                                .shadow(color: theme.glow ? c : .clear, radius: theme.glow ? 3 : 0)
                        }
                }.frame(height: theme.barHeight)
            }
        }
    }
}

/// The face shared by the native widget and the live desktop widget.
struct PulseFace: View {
    @Environment(\.pulseTheme) private var theme
    var snapshot: Snapshot
    var size: WidgetSizeKind
    var mode: ListMode = .memory
    var interactive = false        // live widget: header is a dropdown

    private var b: BatteryInfo? { snapshot.battery }
    private var apps: [AppUsage] { snapshot.apps.filter(\.isApp).sorted { mode.value($0) > mode.value($1) } }
    private var topApps: [AppUsage] { Array(apps.prefix(size == .large ? 6 : 3)) }
    private var maxValue: Double { apps.first.map(mode.value) ?? 1 }

    var body: some View {
        Group {
            switch size {
            case .small: small.environment(\.pulseTheme, theme.compacted())
            case .medium: medium
            case .large: large
            }
        }
        .foregroundStyle(theme.primary)
    }

    private var cpuRing: some View {
        RingGauge(value: snapshot.cpu, color: theme.load(snapshot.cpu, base: theme.cpu), title: "CPU", center: Fmt.percent(snapshot.cpu))
    }
    private var ramRing: some View {
        let f = snapshot.memory.load
        return RingGauge(value: f, color: theme.ramColor(f), title: "RAM load", center: Fmt.percent(f))
    }
    private var batRing: some View {
        RingGauge(value: (b?.percent ?? 0) / 100, color: theme.battery(b), title: b?.isCharging == true ? "Charging" : "Battery",
                  center: b.map { String(format: "%.0f%%", $0.percent) } ?? "AC")
    }
    private var tempRing: some View {
        let t = snapshot.temps?.chipMax
        return RingGauge(value: (t ?? 0) / 105, color: theme.temp(t), title: "Chip temp",
                         center: t.map { String(format: "%.0f°", $0) } ?? "—")
    }

    private var tempSummary: String {
        var parts: [String] = []
        if let c = snapshot.temps?.chipMax { parts.append("Chip \(Fmt.temp(c))") }
        if let b = snapshot.temps?.battery ?? snapshot.battery?.temperatureC { parts.append("Battery \(Fmt.temp(b))") }
        if let d = snapshot.temps?.ssd { parts.append("SSD \(Fmt.temp(d))") }
        return parts.isEmpty ? snapshot.thermal : parts.joined(separator: " · ")
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(theme.caption(s)).font(theme.label(8.5)).tracking(theme.labelTracking).foregroundStyle(theme.secondary)
    }

    private var powerLine: some View {
        HStack(spacing: 4) {
            Image(systemName: b?.isCharging == true ? "bolt.fill" : "bolt").foregroundStyle(theme.power)
            Text(Fmt.watts(snapshot.systemWatts)).font(theme.text(11, .semibold)).monospacedDigit()
            if let b, !b.onAC, let m = b.minutesRemaining {
                Text("· \(Fmt.minutes(m)) left").foregroundStyle(theme.secondary)
            } else if let b, b.isCharging, let m = b.minutesRemaining {
                Text("· full in \(Fmt.minutes(m))").foregroundStyle(theme.secondary)
            }
        }
        .font(theme.text(11))
        .lineLimit(1)
    }

    private var drainHeader: some View {
        HStack(spacing: 3) {
            HStack(spacing: 3) {
                Text(mode.title.uppercased()).font(theme.label(9)).tracking(theme.labelTracking)
                if interactive {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
            }
            .foregroundStyle(theme.secondary)
            .padding(.vertical, 2)
            .padding(.horizontal, interactive ? 5 : 0)
            .background(interactive ? AnyShapeStyle(theme.chipBackground) : AnyShapeStyle(Color.clear), in: Capsule())
            .padding(.leading, interactive ? -5 : 0)
            .background(GeometryReader { g in
                Color.clear.preference(key: ListHeaderFrameKey.self, value: g.frame(in: .named("pulseFace")))
            })
            Spacer()
            if !snapshot.fromApp && mode != .memory {
                Text("open Pulse").font(theme.text(9)).foregroundStyle(theme.secondary.opacity(0.7))
            }
        }
    }

    @ViewBuilder private var drainList: some View {
        if topApps.isEmpty {
            Text(snapshot.fromApp ? "Measuring…" : "Open Pulse to see per-app details.")
                .font(theme.text(10)).foregroundStyle(theme.secondary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            VStack(spacing: 6) {
                ForEach(topApps) { AppStatRow(app: $0, mode: mode, maxValue: maxValue) }
            }
        }
    }

    private var small: some View {
        VStack(spacing: 7) {
            RamBar(memory: snapshot.memory, compact: true)
            HStack(spacing: 6) { cpuRing; ramRing; tempRing }.frame(height: 56)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill").foregroundStyle(theme.power)
                    Text(Fmt.watts(snapshot.systemWatts)).font(theme.text(11, .semibold)).monospacedDigit()
                    Spacer()
                    if let b {
                        Image(systemName: b.isCharging ? "battery.100.bolt" : b.onAC ? "powerplug" : "battery.75").foregroundStyle(theme.battery(b))
                        Text(String(format: "%.0f%%", b.percent)).font(theme.text(11, .semibold)).monospacedDigit()
                    }
                }.font(theme.text(11))
                if let top = apps.first {
                    HStack(spacing: 4) {
                        AppIconView(app: top, size: 12)
                        Text(top.name).lineLimit(1)
                        Spacer(minLength: 2)
                        Text(mode.label(top)).monospacedDigit()
                    }.font(theme.text(10)).foregroundStyle(theme.secondary)
                }
            }
        }
    }

    private var medium: some View {
        VStack(spacing: 10) {
            RamBar(memory: snapshot.memory)
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 6) {
                    HStack(spacing: 6) { cpuRing; ramRing; tempRing }.frame(height: 56)
                    powerLine
                    Sparkline(values: snapshot.powerHistory, color: theme.power).frame(height: 14)
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 5) {
                    drainHeader
                    drainList
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 8) {
            RamBar(memory: snapshot.memory)
            HStack(spacing: 10) { cpuRing; ramRing; batRing; tempRing }.frame(height: 62)
            powerLine
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    sectionLabel("Power")
                    Sparkline(values: snapshot.powerHistory, color: theme.power)
                }
                VStack(alignment: .leading, spacing: 2) {
                    sectionLabel("CPU")
                    Sparkline(values: snapshot.cpuHistory, color: theme.cpu, maxValue: 1)
                }
            }.frame(height: 30)
            drainHeader
            drainList
            Spacer(minLength: 0)
            HStack {
                Label("Pressure: \(snapshot.memory.pressureLabel)", systemImage: "memorychip")
                Spacer()
                Label(tempSummary, systemImage: "thermometer.medium")
            }
            .font(theme.text(9)).foregroundStyle(theme.secondary).lineLimit(1)
        }
    }
}

/// Quick-glance RAM bar: used vs. available, shifting green → yellow → red as memory fills.
struct RamBar: View {
    @Environment(\.pulseTheme) private var theme
    var memory: MemoryInfo
    var compact = false
    var height: CGFloat = 8

    /// Green up to 50 %, yellow around 75 %, red from 90 %.
    static func standardColor(_ f: Double) -> Color {
        let hue: Double
        switch f {
        case ..<0.5: hue = 0.33
        case ..<0.75: hue = 0.33 - (f - 0.5) / 0.25 * 0.18
        case ..<0.9: hue = 0.15 - (f - 0.75) / 0.15 * 0.15
        default: hue = 0
        }
        return Color(hue: hue, saturation: 0.85, brightness: 0.95)
    }

    var body: some View {
        let f = memory.load
        let c = theme.ramColor(f)
        let h = theme.kind == .classy || theme.kind == .dune ? max(3, height * 0.5) : height
        let available = memory.available
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("RAM").font(theme.label(9)).tracking(theme.labelTracking).foregroundStyle(theme.secondary)
                Text(compact ? "\(Fmt.bytes(memory.used)) / \(Fmt.bytes(memory.total, decimals: 0))"
                             : "\(Fmt.bytes(memory.used)) used of \(Fmt.bytes(memory.total, decimals: 0))")
                    .font(theme.text(10, .semibold)).foregroundStyle(theme.primary).monospacedDigit()
                Spacer(minLength: 2)
                Text(compact ? "load \(Fmt.percent(f))" : "\(Fmt.bytes(available)) available · load \(Fmt.percent(f))")
                    .font(theme.text(10)).foregroundStyle(theme.secondary).monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.kind == .standard || theme.kind == .glass ? Color.primary.opacity(0.12) : c.opacity(theme.trackOpacity))
                    Capsule().fill(c).frame(width: max(h, g.size.width * CGFloat(min(1, f))))
                        .shadow(color: theme.glow ? c : .clear, radius: theme.glow ? 4 : 0)
                }
            }
            .frame(height: h)
        }
    }
}
