import SwiftUI

/// The widget's visual designs, chosen from the live widget's right-click menu.
enum ThemeKind: String, CaseIterable, Codable {
    case standard, classy, retro, dune, glass

    var title: String {
        switch self {
        case .standard: return "Standard"
        case .classy: return "Ultra Classy"
        case .retro: return "Retro-Futurist"
        case .dune: return "Desert Sci-Fi (Dune)"
        case .glass: return "Liquid Glass"
        }
    }
}

private func hex(_ v: UInt32) -> (Double, Double, Double) {
    (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
}
private func color(_ v: UInt32) -> Color { let c = hex(v); return Color(red: c.0, green: c.1, blue: c.2) }

struct PulseTheme {
    var kind: ThemeKind
    var primary: Color
    var secondary: Color
    var cpu: Color
    var memory: Color
    var power: Color
    var good: UInt32, warn: UInt32, hot: UInt32, bad: UInt32
    var trackOpacity: Double
    var ringWidth: CGFloat
    var ringCap: CGLineCap
    var ringTicks: Bool
    var glow: Bool
    var barHeight: CGFloat
    var labelTracking: CGFloat
    var uppercaseLabels: Bool
    var chipBackground: Color
    var cornerRadius: CGFloat
    var forcesDark: Bool
    var compact = false     // small widget: tighter lettering so labels fit

    func compacted() -> PulseTheme { var t = self; t.compact = true; t.labelTracking *= 0.45; return t }

    // MARK: Type

    func number(_ size: CGFloat) -> Font {
        switch kind {
        case .standard, .glass: return .system(size: size, weight: .semibold, design: .rounded)
        case .classy: return .custom("Didot", size: size + 1.5)
        case .retro: return .custom("Futura", size: size).weight(.bold)
        case .dune: return .system(size: size, weight: .light).width(compact ? .standard : .expanded)
        }
    }
    func label(_ size: CGFloat) -> Font {
        switch kind {
        case .standard: return .system(size: size, weight: .medium)
        case .glass: return .system(size: size, weight: .semibold, design: .rounded)
        case .classy: return .custom("Avenir Next", size: size - 0.5).weight(.medium)
        case .retro: return .system(size: size - 0.5, weight: .bold, design: .monospaced)
        case .dune: return .system(size: size - 1, weight: .medium).width(compact ? .standard : .expanded)
        }
    }
    func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        switch kind {
        case .standard: return .system(size: size, weight: weight)
        case .glass: return .system(size: size, weight: weight, design: .rounded)
        case .classy: return .custom("Avenir Next", size: size).weight(weight == .regular ? .regular : .medium)
        case .retro: return .custom("Futura", size: size).weight(weight == .regular ? .medium : .bold)
        case .dune: return .system(size: size - 0.5, weight: weight == .regular ? .light : .regular).width(compact ? .standard : .expanded)
        }
    }
    func caption(_ s: String) -> String { uppercaseLabels ? s.uppercased() : s }

    // MARK: Status colours

    private func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> Color {
        let x = hex(a), y = hex(b), k = min(max(t, 0), 1)
        return Color(red: x.0 + (y.0 - x.0) * k, green: x.1 + (y.1 - x.1) * k, blue: x.2 + (y.2 - x.2) * k)
    }

    /// RAM fill: calm up to 50 %, warning around 75 %, alarm from 90 %.
    func ramColor(_ f: Double) -> Color {
        if kind == .standard { return RamBar.standardColor(f) }
        switch f {
        case ..<0.5: return color(good)
        case ..<0.75: return mix(good, warn, (f - 0.5) / 0.25)
        case ..<0.9: return mix(warn, bad, (f - 0.75) / 0.15)
        default: return color(bad)
        }
    }
    func load(_ f: Double, base: Color) -> Color { f > 0.9 ? color(bad) : f > 0.75 ? color(hot) : base }
    func battery(_ b: BatteryInfo?) -> Color {
        guard let b else { return secondary }
        if b.isCharging || b.onAC { return color(good) }
        if b.percent <= 10 { return color(bad) }
        if b.percent <= 20 { return color(hot) }
        return color(good)
    }
    func temp(_ c: Double?) -> Color {
        guard let c else { return secondary }
        if c >= 90 { return color(bad) }
        if c >= 75 { return color(hot) }
        if c >= 60 { return color(warn) }
        return color(good)
    }
    func listColor(_ m: ListMode) -> Color {
        switch m { case .memory: return memory; case .battery: return power; case .cpu: return cpu }
    }

    // MARK: The five designs

    static func make(_ k: ThemeKind) -> PulseTheme {
        switch k {
        case .standard:
            return PulseTheme(kind: k, primary: .primary, secondary: .secondary,
                              cpu: PulseColor.cpu, memory: PulseColor.memory, power: PulseColor.power,
                              good: 0x34C759, warn: 0xFFCC00, hot: 0xFF9500, bad: 0xFF3B30,
                              trackOpacity: 0.18, ringWidth: 6, ringCap: .round, ringTicks: false, glow: false,
                              barHeight: 3, labelTracking: 0, uppercaseLabels: false,
                              chipBackground: Color.primary.opacity(0.08), cornerRadius: 22, forcesDark: false)
        case .classy:
            return PulseTheme(kind: k, primary: color(0xEFE7D6), secondary: color(0x9F947F),
                              cpu: color(0xC9A96B), memory: color(0xD6A89B), power: color(0xC27D52),
                              good: 0x9FB59B, warn: 0xC9A96B, hot: 0xC27D52, bad: 0xA8443F,
                              trackOpacity: 0.16, ringWidth: 2.5, ringCap: .butt, ringTicks: false, glow: false,
                              barHeight: 1.5, labelTracking: 1.6, uppercaseLabels: true,
                              chipBackground: color(0xC9A96B).opacity(0.12), cornerRadius: 18, forcesDark: true)
        case .retro:
            return PulseTheme(kind: k, primary: .white, secondary: color(0xC7B3F5),
                              cpu: color(0x2DE2E6), memory: color(0xFF3EA5), power: color(0xFF8A3D),
                              good: 0x2DE2E6, warn: 0xFFD23F, hot: 0xFF8A3D, bad: 0xFF2E63,
                              trackOpacity: 0.2, ringWidth: 6, ringCap: .round, ringTicks: false, glow: true,
                              barHeight: 3, labelTracking: 1.4, uppercaseLabels: true,
                              chipBackground: color(0xFF3EA5).opacity(0.18), cornerRadius: 16, forcesDark: true)
        case .dune:
            return PulseTheme(kind: k, primary: color(0xF1E3C6), secondary: color(0xB09572),
                              cpu: color(0x5DB3EA), memory: color(0xDDA845), power: color(0xE2782B),
                              good: 0xD9C28E, warn: 0xE2A23A, hot: 0xE2782B, bad: 0xC2391C,
                              trackOpacity: 0.14, ringWidth: 2, ringCap: .butt, ringTicks: true, glow: false,
                              barHeight: 2, labelTracking: 2.4, uppercaseLabels: true,
                              chipBackground: color(0xF1E3C6).opacity(0.08), cornerRadius: 12, forcesDark: true)
        case .glass:
            return PulseTheme(kind: k, primary: .primary, secondary: .secondary,
                              cpu: color(0x64D2FF), memory: color(0xBF5AF2), power: color(0xFF9F0A),
                              good: 0x30D158, warn: 0xFFD60A, hot: 0xFF9F0A, bad: 0xFF453A,
                              trackOpacity: 0.16, ringWidth: 7, ringCap: .round, ringTicks: false, glow: false,
                              barHeight: 4, labelTracking: 0, uppercaseLabels: false,
                              chipBackground: Color.primary.opacity(0.07), cornerRadius: 26, forcesDark: false)
        }
    }
}

private struct PulseThemeKey: EnvironmentKey { static let defaultValue = PulseTheme.make(.standard) }
extension EnvironmentValues {
    var pulseTheme: PulseTheme {
        get { self[PulseThemeKey.self] }
        set { self[PulseThemeKey.self] = newValue }
    }
}

// MARK: - Background art (pure SwiftUI, so the native widget can use it too)

struct ThemeBackdrop: View {
    var kind: ThemeKind

    var body: some View {
        switch kind {
        case .standard: Color.clear
        case .classy: classy
        case .retro: retro
        case .dune: dune
        case .glass: glass
        }
    }

    private var classy: some View {
        ZStack {
            LinearGradient(colors: [color(0x1D1B20), color(0x0B0A0D)], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [color(0xC9A96B).opacity(0.16), .clear], center: .topLeading, startRadius: 0, endRadius: 280)
            RadialGradient(colors: [color(0xC9A96B).opacity(0.06), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 220)
        }
    }

    private var retro: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: [color(0x0B0220), color(0x24104A), color(0x4A1150)], startPoint: .top, endPoint: .bottom)
                // Striped synthwave sun sinking behind the horizon
                Canvas { ctx, size in
                    let d = size.width * 0.5
                    let rect = CGRect(x: size.width * 0.72 - d / 2, y: size.height * 0.74 - d * 0.62, width: d, height: d)
                    ctx.drawLayer { l in
                        l.fill(Path(ellipseIn: rect), with: .linearGradient(Gradient(colors: [color(0xFFD23F), color(0xFF3EA5)]),
                                                                          startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
                        l.blendMode = .destinationOut
                        for i in 0..<6 {
                            let y = rect.midY + CGFloat(i) * d * 0.075
                            l.fill(Path(CGRect(x: rect.minX, y: y, width: d, height: 1 + CGFloat(i) * 1.1)), with: .color(.black))
                        }
                    }
                }
                .opacity(0.24)
                // Perspective grid below the horizon
                Canvas { ctx, size in
                    let horizon = size.height * 0.74
                    var p = Path()
                    for i in 0...7 {
                        let t = Double(i) / 7
                        let y = horizon + (size.height - horizon) * t * t
                        p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    for i in -10...10 {
                        let x = size.width / 2 + CGFloat(i) * size.width / 14
                        p.move(to: CGPoint(x: size.width / 2 + CGFloat(i) * 6, y: horizon))
                        p.addLine(to: CGPoint(x: size.width / 2 + (x - size.width / 2) * 3.2, y: size.height))
                    }
                    ctx.stroke(p, with: .color(color(0xFF3EA5).opacity(0.2)), lineWidth: 0.7)
                    ctx.fill(Path(CGRect(x: 0, y: horizon - 0.5, width: size.width, height: 1)), with: .color(color(0x2DE2E6).opacity(0.25)))
                }
                // CRT scanlines
                Canvas { ctx, size in
                    var y: CGFloat = 0
                    while y < size.height { ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.black.opacity(0.16))); y += 3 }
                }
            }
        }
    }

    private var dune: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                LinearGradient(colors: [color(0x3B2416), color(0x24160D), color(0x130C07)], startPoint: .top, endPoint: .bottom)
                // Twin moons
                Circle().fill(color(0xF1E3C6).opacity(0.08)).frame(width: 70, height: 70).position(x: w - 46, y: 34)
                Circle().fill(color(0xF1E3C6).opacity(0.06)).frame(width: 22, height: 22).position(x: w - 96, y: 22)
                // Dune ridges
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h * 0.78))
                    p.addCurve(to: CGPoint(x: w, y: h * 0.70), control1: CGPoint(x: w * 0.35, y: h * 0.60), control2: CGPoint(x: w * 0.6, y: h * 0.86))
                    p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.closeSubpath()
                }.fill(color(0x7A4A22).opacity(0.30))
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h * 0.90))
                    p.addCurve(to: CGPoint(x: w, y: h * 0.84), control1: CGPoint(x: w * 0.4, y: h * 0.80), control2: CGPoint(x: w * 0.7, y: h * 0.95))
                    p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.closeSubpath()
                }.fill(color(0xA0662E).opacity(0.24))
                // HUD corner brackets
                Canvas { ctx, size in
                    let m: CGFloat = 7, l: CGFloat = 12
                    var p = Path()
                    for (x, y, dx, dy) in [(m, m, 1.0, 1.0), (size.width - m, m, -1.0, 1.0), (m, size.height - m, 1.0, -1.0), (size.width - m, size.height - m, -1.0, -1.0)] {
                        p.move(to: CGPoint(x: x + dx * l, y: y)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y + dy * l))
                    }
                    ctx.stroke(p, with: .color(color(0xF1E3C6).opacity(0.4)), lineWidth: 1)
                }
            }
        }
    }

    private var glass: some View {
        ZStack {
            LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.03), .white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
            // Specular sheen along the top edge
            LinearGradient(colors: [.white.opacity(0.22), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.18))
        }
    }
}

/// The edge treatment for each design.
struct ThemeBorder: View {
    var theme: PulseTheme

    var body: some View {
        let r = theme.cornerRadius
        switch theme.kind {
        case .standard:
            RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        case .classy:
            ZStack {
                RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(color(0xC9A96B).opacity(0.6), lineWidth: 0.8)
                RoundedRectangle(cornerRadius: r - 4, style: .continuous).strokeBorder(color(0xC9A96B).opacity(0.22), lineWidth: 0.5).padding(4)
            }
        case .retro:
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .strokeBorder(LinearGradient(colors: [color(0xFF3EA5), color(0x2DE2E6)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.4)
                .shadow(color: color(0xFF3EA5).opacity(0.7), radius: 5)
        case .dune:
            RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(color(0xF1E3C6).opacity(0.16), lineWidth: 0.6)
        case .glass:
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.08), .white.opacity(0.35)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2)
        }
    }
}

/// Forces dark appearance for designs painted on dark backgrounds.
struct DarkIf: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        if on { content.environment(\.colorScheme, .dark) } else { content }
    }
}
