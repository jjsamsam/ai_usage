import SwiftUI
import WidgetKit

private struct ReadingEntry: TimelineEntry {
    let date: Date
    let state: UsageState
    let available: Bool
}

private struct ReadingTimeline: TimelineProvider {
    func placeholder(in context: Context) -> ReadingEntry {
        .init(date: .now, state: .init(), available: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (ReadingEntry) -> Void) {
        completion(read())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
        let item = read()
        let refreshAt = UsageChart.widgetRefresh(after: item.date, state: item.state)
        let dates = UsageChart.widgetDisplayDates(after: item.date, refreshAt: refreshAt, state: item.state,
                                                  visibleTargets: context.family == .systemLarge ? 3 : 1)
        let entries = dates.map { ReadingEntry(date: $0, state: item.state, available: item.available) }
        completion(Timeline(entries: entries, policy: .after(refreshAt)))
    }

    private func read() -> ReadingEntry {
        do {
            let state = try UsageDisk.load(from: UsageDisk.sharedURL())
            return .init(date: .now, state: state, available: true)
        } catch { return .init(date: .now, state: .init(), available: false) }
    }
}

private struct UsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ReadingEntry

    var body: some View {
        GeometryReader { geometry in
            content(compactLarge: geometry.size.height < 330)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(.white)
        .containerBackground(UsageColors.canvas, for: .widget)
    }

    private func content(compactLarge: Bool) -> some View {
        let large = family == .systemLarge
        let medium = family == .systemMedium
        let small = family == .systemSmall
        let targets = Array(entry.state.targets.prefix(large ? 3 : 1))
        let traces = targets.compactMap { target -> (UsageTarget, LimitWindow, [UsageChartPoint])? in
            guard let window = target.windows.first else { return nil }
            return (target, window, UsageChart.points(state: entry.state, target: target, window: window, now: entry.date))
        }
        let last = entry.state.lastUpdate(at: entry.date)
        return VStack(alignment: .leading, spacing: large ? (compactLarge ? 8 : 10) : small ? 3 : 5) {
            HStack(spacing: 5) {
                Image(systemName: "waveform.path").foregroundStyle(UsageTint.mint.color)
                Text("AI Usage").fontWeight(.semibold)
                    .lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1)
                Spacer(minLength: 0)
                if let last {
                    let full = last.formatted(.dateTime.month(.abbreviated).day().hour().minute())
                    let brief = Calendar.autoupdatingCurrent.isDate(last, inSameDayAs: entry.date)
                        ? last.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                        : last.formatted(.dateTime.month(.abbreviated).day())
                    Text("Updated " + (small ? brief : full))
                        .font(.system(size: small ? 7 : 9)).foregroundStyle(UsageColors.quiet)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .accessibilityLabel("Updated " + full)
                }
            }
            .font(.system(size: large ? 15 : small ? 10 : 12))
            if !entry.available || targets.isEmpty {
                Spacer()
                Text(entry.available ? "Add a provider in the app" : "Check storage in the app")
                    .font(.caption).foregroundStyle(UsageColors.quiet)
                Spacer()
            } else if medium, let target = targets.first {
                HStack(spacing: 10) {
                    TargetCard(target: target, state: entry.state, now: entry.date, compact: true)
                        .frame(maxWidth: 130)
                    VStack(alignment: .leading, spacing: 5) {
                        TodayChart(traces: traces, compact: true, heightOverride: 37)
                        RingLegend(compact: true)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 5) {
                    ForEach(targets) { target in
                        TargetCard(target: target, state: entry.state, now: entry.date, compact: true, tight: small)
                    }
                }
                if large {
                    TodayChart(traces: traces, compact: true, heightOverride: compactLarge ? 58 : 78)
                    HStack(spacing: 6) {
                        ForEach(targets) { target in
                            Text(target.name + " " + (target.windows.first?.title ?? ""))
                                .font(.system(size: 8)).foregroundStyle(target.tint.color)
                                .lineLimit(1).minimumScaleFactor(0.68)
                        }
                    }
                    RingLegend(compact: true)
                } else {
                    RingLegend(compact: true)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(large ? (compactLarge ? 11 : 14) : small ? 7 : 9)
    }
}

@main
struct AIUsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: UsageDisk.widgetKind, provider: ReadingTimeline()) { entry in
            UsageWidgetView(entry: entry)
        }
        .configurationDisplayName("AI Usage")
        .description("Track remaining quota, time until reset, and today’s usage by provider.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
