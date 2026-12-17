import SwiftUI
import Charts
import AppKit

enum AIColor {
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let codex = Color(red: 0.24, green: 0.72, blue: 0.62)
}

/// Dashboard tab: your Claude and ChatGPT/Codex subscription use, from their local logs.
struct AIUsageTab: View {
    @ObservedObject var usage: AIUsageMonitor

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    CodexLimitsCard(limits: usage.codexLimits, found: usage.codex.found)
                    ClaudeLimitsCard(found: usage.claude.found)
                }
                HStack(alignment: .top, spacing: 12) {
                    TokenTotalsCard(name: "Claude", detail: "Claude Code and the Claude app's Code tab", color: AIColor.claude, usage: usage.claude)
                    TokenTotalsCard(name: "ChatGPT · Codex", detail: "Codex app and CLI", color: AIColor.codex, usage: usage.codex)
                }
                DailyTokensCard(claude: usage.claude, codex: usage.codex)
                Text("Pulse reads these numbers from the logs Claude Code and Codex keep on this Mac (~/.claude and ~/.codex), every minute. Chats on claude.ai or chatgpt.com aren't logged on the Mac, so they aren't counted here.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { usage.refresh() }
    }
}

struct CodexLimitsCard: View {
    var limits: CodexLimits?
    var found: Bool

    var body: some View {
        Card(title: "ChatGPT plan limits\(limits?.plan.map { " · \($0.capitalized)" } ?? "")") {
            if let l = limits {
                if let w = l.weekly { LimitBar(window: w, color: AIColor.codex, big: true) }
                if let s = l.short { LimitBar(window: s, color: AIColor.codex, big: false) }
                Text("As of your last Codex reply, \(l.asOf.formatted(.relative(presentation: .named))). These limits are shared across Codex on all your devices.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(found ? "Codex hasn't reported your limits yet. They appear after your next Codex reply."
                           : "Codex isn't set up on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct LimitBar: View {
    var window: LimitWindow
    var color: Color
    var big: Bool

    var body: some View {
        let pct = window.currentPercent
        let barColor: Color = pct >= 90 ? .red : pct >= 70 ? .orange : color
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(big ? .callout.weight(.semibold) : .caption).foregroundStyle(big ? .primary : .secondary)
                Spacer()
                Text(String(format: "%.0f%% used", pct)).font(.system(size: big ? 22 : 13, weight: .bold, design: .rounded))
                    .foregroundStyle(barColor).monospacedDigit()
            }
            GeometryReader { g in
                Capsule().fill(Color.primary.opacity(0.1)).overlay(alignment: .leading) {
                    Capsule().fill(barColor).frame(width: max(big ? 8 : 5, g.size.width * min(pct, 100) / 100))
                }
            }
            .frame(height: big ? 10 : 6)
            if let r = window.resetsAt {
                Text(r < Date() ? "Reset \(r.formatted(.relative(presentation: .named)))" : "Resets \(resetText(r))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func resetText(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "today at \(d.formatted(date: .omitted, time: .shortened))" }
        if cal.isDateInTomorrow(d) { return "tomorrow at \(d.formatted(date: .omitted, time: .shortened))" }
        return d.formatted(.dateTime.weekday(.wide).hour().minute())
    }
}

struct ClaudeLimitsCard: View {
    var found: Bool

    var body: some View {
        Card(title: "Claude plan limits") {
            Text("Claude doesn't save your weekly limit on this Mac, so Pulse can't read it. Your token use is below.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button {
                if let u = URL(string: "https://claude.ai/settings/usage") { NSWorkspace.shared.open(u) }
            } label: { Label("See weekly usage on claude.ai", systemImage: "arrow.up.right.square") }
            .controlSize(.small)
        }
        .frame(width: 300)
    }
}

struct TokenTotalsCard: View {
    var name: String
    var detail: String
    var color: Color
    var usage: ProviderUsage

    var body: some View {
        Card(title: nil) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(name).font(.headline)
                Spacer()
                if let l = usage.lastUsed { Text("last used \(l.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary) }
            }
            Text(detail).font(.caption).foregroundStyle(.secondary)
            if !usage.found {
                Text("Not set up on this Mac.").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Last 7 days").font(.caption).foregroundStyle(.secondary)
                        Text(Fmt.tokens(usage.week.total)).font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("tokens").font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Today").font(.caption).foregroundStyle(.secondary)
                        Text(Fmt.tokens(usage.today.total)).font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("tokens").font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                breakdown
                if !usage.byModel.isEmpty {
                    Divider()
                    ForEach(usage.byModel.prefix(3)) { m in
                        HStack {
                            Text(m.model).font(.caption).lineLimit(1)
                            Spacer()
                            Text(Fmt.tokens(m.tokens)).font(.caption.weight(.semibold)).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private var breakdown: some View {
        let w = usage.week
        let parts: [(String, Double, Double)] = [("Cache reads", w.cacheRead, 0.35), ("Cache writes", w.cacheWrite, 0.55),
                                                 ("Input", w.input, 0.75), ("Output", w.output, 1.0)]
        return VStack(alignment: .leading, spacing: 5) {
            GeometryReader { g in
                HStack(spacing: 1.5) {
                    ForEach(parts.filter { $0.1 > 0 }, id: \.0) { p in
                        Rectangle().fill(color.opacity(p.2)).frame(width: max(2, g.size.width * p.1 / max(w.total, 1) - 1.5))
                    }
                }.clipShape(Capsule())
            }.frame(height: 7)
            HStack(spacing: 10) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(color.opacity(p.2)).frame(width: 7, height: 7)
                        Text("\(p.0) \(Fmt.tokens(p.1))").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .minimumScaleFactor(0.8)
            Text("Most tokens are cache reads: the AI re-reading your conversation on every reply. They cost far less to process than new input and output.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct DailyTokensCard: View {
    var claude: ProviderUsage
    var codex: ProviderUsage

    private struct Bar: Identifiable { var id: String { name + day.description }; var day: Date; var name: String; var tokens: Double }

    var body: some View {
        let bars = claude.days.map { Bar(day: $0.day, name: "Claude", tokens: $0.tokens) } + codex.days.map { Bar(day: $0.day, name: "Codex", tokens: $0.tokens) }
        Card(title: "Tokens per day · last 7 days") {
            Chart(bars) { b in
                BarMark(x: .value("Day", b.day, unit: .day), y: .value("Tokens", b.tokens))
                    .foregroundStyle(by: .value("App", b.name))
                    .cornerRadius(3)
            }
            .chartForegroundStyleScale(["Claude": AIColor.claude, "Codex": AIColor.codex])
            .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated)) } }
            .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.tokens(d)) } } } }
            .frame(height: 150)
        }
    }
}
