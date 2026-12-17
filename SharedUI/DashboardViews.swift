import SwiftUI

enum UsageColors {
    static let canvas = Color(red: 0.044, green: 0.052, blue: 0.081)
    static let panel = Color(red: 0.088, green: 0.105, blue: 0.151)
    static let border = Color.white.opacity(0.10)
    static let quiet = Color(red: 0.64, green: 0.69, blue: 0.78)
}

extension UsageTint {
    var color: Color {
        switch self {
        case .mint: Color(red: 0.28, green: 0.91, blue: 0.67)
        case .amber: Color(red: 1, green: 0.72, blue: 0.42)
        case .blue: Color(red: 0.46, green: 0.67, blue: 1)
        case .orchid: Color(red: 0.77, green: 0.66, blue: 1)
        case .rose: Color(red: 1, green: 0.55, blue: 0.72)
        case .cyan: Color(red: 0.23, green: 0.86, blue: 0.97)
        }
    }
}

func percentLabel(_ remaining: Double?) -> String {
    guard let remaining else { return "—" }
    return remaining.formatted(.number.precision(.fractionLength(0...1))) + "%"
}

struct RingLegend: View {
    var compact = false

    var body: some View {
        Text("Outer: usage left · Inner: time left")
            .font(.system(size: compact ? 8 : 11))
            .foregroundStyle(UsageColors.quiet)
            .lineLimit(compact ? 1 : 2)
            .minimumScaleFactor(compact ? 0.76 : 0.92)
            .accessibilityLabel("Outer ring: remaining usage. Inner ring: time until reset, where known.")
    }
}

struct UsageRing: View {
    let fraction: Double?
    let color: Color
    var diameter: CGFloat = 47
    var dimmed = false
    var timeFraction: Double?

    private var usageDescription: String {
        fraction.map { "Usage remaining: " + percentLabel($0) } ?? "No usage reading"
    }

    private var resetDescription: String? {
        timeFraction.map { "Time remaining before reset: " + percentLabel($0 * 100) }
    }

    var body: some View {
        let inset = diameter * 0.15
        ZStack {
            Circle().strokeBorder(color.opacity(0.18), lineWidth: 3.5)
            if let fraction, fraction > 0 {
                Circle()
                    .trim(from: 0, to: min(max(fraction / 100, 0), 1))
                    .stroke(color.opacity(dimmed ? 0.48 : 1), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1.75)
            }
            if let timeFraction {
                Circle()
                    .stroke(UsageColors.quiet.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [1.5, 2.5]))
                    .padding(inset)
                if timeFraction > 0 {
                    Circle()
                        .trim(from: 0, to: timeFraction)
                        .stroke(color.opacity(0.70), style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(inset)
                }
            }
            Text(percentLabel(fraction))
                .font(.system(size: diameter * 0.28, weight: .semibold, design: .monospaced))
                .foregroundStyle(fraction == nil ? UsageColors.quiet : Color.white)
                .lineLimit(1).minimumScaleFactor(0.65)
                .frame(maxWidth: diameter - (timeFraction == nil ? 10 : 2 * inset + 3))
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([usageDescription, resetDescription].compactMap { $0 }.joined(separator: ". "))
    }
}

struct LimitCell: View {
    let target: UsageTarget
    let window: LimitWindow
    let observation: UsageObservation?
    let now: Date
    var compact = false
    var tight = false

    var reset: Date? { observation?.draft.resetAt }
    var expired: Bool { reset.map { $0 <= now } ?? false }

    var body: some View {
        VStack(spacing: tight ? 2 : compact ? 3 : 6) {
            UsageRing(fraction: observation?.draft.remainingPercent, color: target.tint.color,
                      diameter: tight ? 34 : compact ? 39 : 54, dimmed: expired,
                      timeFraction: window.resetTimeRemainingFraction(resetAt: reset, now: now))
            Text(window.title).font(.system(size: tight ? 9 : compact ? 10 : 12, weight: .semibold))
            if let reset, !expired {
                if compact {
                    VStack(spacing: 0) {
                        Text(reset.formatted(.dateTime.month(.twoDigits).day(.twoDigits)))
                        Text(reset.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Resets " + reset.formatted(.dateTime.month().day().hour().minute()))
                    .foregroundStyle(UsageColors.quiet)
                } else {
                    Text("Resets " + reset.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()))
                        .foregroundStyle(UsageColors.quiet)
                }
            } else if expired && compact {
                VStack(spacing: 0) { Text("After reset"); Text("Not updated") }
                    .foregroundStyle(UsageTint.amber.color)
            } else if compact && observation != nil && reset == nil {
                VStack(spacing: 0) { Text("Reset"); Text("unknown") }
                    .foregroundStyle(UsageColors.quiet)
            } else {
                Text(expired ? "Not updated after reset" : observation == nil ? "No data" : "Reset unknown")
                    .foregroundStyle(expired ? UsageTint.amber.color : UsageColors.quiet)
            }
            if !compact, let checkedAt = observation?.draft.observedAt {
                Text("Checked " + checkedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .foregroundStyle(UsageColors.quiet)
            }
        }
        .font(.system(size: tight ? 7 : compact ? 8 : 10))
        .foregroundStyle(.white)
        .lineLimit(1).minimumScaleFactor(0.72)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct TargetCard: View {
    let target: UsageTarget
    let state: UsageState
    let now: Date
    var compact = false
    var tight = false
    var body: some View {
        let rows = target.windows.compactMap { state.latest(target: target.id, window: $0, at: now) }
        let newest = rows.max { $0.draft.observedAt < $1.draft.observedAt }
        VStack(alignment: .leading, spacing: tight ? 3 : compact ? 6 : 12) {
            HStack(spacing: 5) {
                Circle().fill(target.tint.color).frame(width: 6, height: 6)
                Text(target.name).font(.system(size: tight ? 10 : compact ? 11 : 16, weight: .semibold))
                if !compact && !target.model.isEmpty {
                    Text(target.model).font(.caption2).foregroundStyle(UsageColors.quiet)
                }
                Spacer(minLength: 0)
                if !compact {
                    Text(newest?.origin.title ?? "No data").font(.caption2).foregroundStyle(UsageColors.quiet)
                }
            }
            .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.75)
            HStack(alignment: .top, spacing: 2) {
                ForEach(target.windows) { window in
                    LimitCell(target: target, window: window, observation: state.latest(target: target.id, window: window, at: now), now: now, compact: compact, tight: tight)
                }
            }
            if let label = newest?.draft.sourceLabel {
                Text(displaySourceLabel(label)).font(.system(size: tight ? 7 : compact ? 8 : 11)).foregroundStyle(UsageColors.quiet)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .padding(tight ? 6 : compact ? 8 : 14)
        .background(UsageColors.panel, in: RoundedRectangle(cornerRadius: compact ? 13 : 19))
        .overlay(RoundedRectangle(cornerRadius: compact ? 13 : 19).strokeBorder(UsageColors.border))
    }
}

struct TodayChart: View {
    let traces: [(UsageTarget, LimitWindow, [UsageChartPoint])]
    var compact = false
    var heightOverride: CGFloat?
    private var chartHeight: CGFloat { heightOverride ?? (compact ? 30 : 68) }
    var body: some View {
        let count = traces.reduce(0) { $0 + $1.2.count }
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Today’s usage").font(.system(size: compact ? 10 : 13, weight: .semibold)).foregroundStyle(.white)
                Spacer(minLength: 0)
                Text("Time · % used").font(.system(size: compact ? 8 : 10)).foregroundStyle(UsageColors.quiet)
            }
            HStack(alignment: .top, spacing: 5) {
                if !compact || heightOverride.map({ $0 > 50 }) == true {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("100"); Spacer(minLength: 0); Text("50"); Spacer(minLength: 0); Text("0")
                    }
                    .font(.system(size: 8)).foregroundStyle(UsageColors.quiet).frame(width: 20, height: chartHeight)
                    .accessibilityHidden(true)
                }
                GeometryReader { geo in
                    ZStack {
                    Canvas { context, size in
                        var grid = Path()
                        for f in [0.0, 0.5, 1.0] {
                            grid.move(to: CGPoint(x: 0, y: size.height * f))
                            grid.addLine(to: CGPoint(x: size.width, y: size.height * f))
                        }
                        context.stroke(grid, with: .color(UsageColors.border), lineWidth: 1)
                        for (target, _, points) in traces {
                            func pos(_ p: UsageChartPoint) -> CGPoint {
                                CGPoint(x: size.width * (Double(p.hour) + 0.5) / 24,
                                        y: size.height * (1 - p.used / 100))
                            }
                            var marks = Path()
                            for (previous, next) in zip(points, points.dropFirst()) where next.hour == previous.hour + 1 {
                                marks.move(to: pos(previous))
                                marks.addLine(to: pos(next))
                            }
                            context.stroke(marks, with: .color(target.tint.color), lineWidth: 2)
                            for p in points {
                                let point = pos(p)
                                context.fill(Path(ellipseIn: CGRect(x: point.x - 2.7, y: point.y - 2.7, width: 5.4, height: 5.4)), with: .color(target.tint.color))
                            }
                        }
                    }
                    if count == 0 {
                        Text("No readings today").font(.system(size: compact ? 9 : 12)).foregroundStyle(UsageColors.quiet)
                    }
                }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .frame(height: chartHeight)
            HStack {
                ForEach(["00", "06", "12", "18", "24"], id: \.self) { hour in
                    if hour != "00" { Spacer(minLength: 0) }
                    Text(hour).monospacedDigit()
                }
            }
            .padding(.leading, (!compact || heightOverride.map({ $0 > 50 }) == true) ? 25 : 0)
            .font(.system(size: compact ? 8 : 10)).foregroundStyle(UsageColors.quiet)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Today’s usage: \(count) readings, midnight to midnight")
    }
}

// Exported identifiers and labels must stay unchanged for deduplication and quota grouping.
private func displaySourceLabel(_ label: String) -> String {
    switch label {
    case "OpenAI · 공식 Codex 조회": "OpenAI · Codex"
    case "Claude Code · 공식 상태줄": "Claude Code · Status line"
    case "Gemini Apps · Usage Limits": "Gemini Apps · Snapshot"
    default: label
    }
}
