import WidgetKit
import SwiftUI
import ActivityKit

@main
struct TrippyWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextUpWidget()
        PlannerJobLiveActivity()
    }
}

/// A planner job on the lock screen and in the Dynamic Island while it works.
struct PlannerJobLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripJobAttributes.self) { ctx in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: ctx.state.finished ? (ctx.state.failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill") : "sparkles")
                        .foregroundStyle(ctx.state.failed ? Color.red : Color.trippy)
                    Text(ctx.attributes.trip).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text(ctx.state.finished ? (ctx.state.failed ? "Couldn't finish" : "Ready") : "Working").font(.caption.weight(.semibold))
                }
                Text(ctx.attributes.goal).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(ctx.state.step).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if !ctx.state.finished {
                    ProgressView(value: Double(ctx.state.done), total: Double(max(ctx.state.total, 1))).tint(Color.trippy)
                }
            }
            .padding()
            .activityBackgroundTint(Color(.systemBackground).opacity(0.6))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "sparkles").foregroundStyle(Color.trippy) }
                DynamicIslandExpandedRegion(.trailing) { Text("\(ctx.state.done)/\(ctx.state.total)").font(.caption.monospacedDigit()) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ctx.attributes.goal).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(ctx.state.step).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            } compactLeading: {
                Image(systemName: ctx.state.finished ? "checkmark.circle.fill" : "sparkles").foregroundStyle(Color.trippy)
            } compactTrailing: {
                Text(ctx.state.finished ? "Ready" : "\(ctx.state.done)/\(ctx.state.total)").font(.caption2.monospacedDigit())
            } minimal: {
                Image(systemName: ctx.state.finished ? "checkmark" : "sparkles").foregroundStyle(Color.trippy)
            }
        }
    }
}

struct TripEntry: TimelineEntry {
    var date: Date
    var snap: WidgetSnapshot?
}

struct TripProvider: TimelineProvider {
    func placeholder(in context: Context) -> TripEntry { TripEntry(date: Date(), snap: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (TripEntry) -> Void) {
        completion(TripEntry(date: Date(), snap: context.isPreview ? .sample : WidgetSnapshot.load() ?? .sample))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<TripEntry>) -> Void) {
        let snap = WidgetSnapshot.load()
        let now = Date()
        // One entry now and one each hour (so "next up" moves past finished items), plus midnight.
        var entries = [TripEntry(date: now, snap: snap)]
        for h in 1...6 { if let d = Calendar.current.date(byAdding: .hour, value: h, to: now) { entries.append(TripEntry(date: d, snap: snap)) } }
        completion(Timeline(entries: entries, policy: .after(Calendar.current.date(byAdding: .hour, value: 6, to: now) ?? now)))
    }
}

struct NextUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextUp", provider: TripProvider()) { e in
            NextUpView(entry: e).tint(Color.trippy).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Trip: next up")
        .description("The countdown to your trip, then what's next each day.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline, .accessoryCircular])
    }
}

struct NextUpView: View {
    @Environment(\.widgetFamily) private var family
    var entry: TripEntry

    private var today: String { WidgetSnapshot.iso(entry.date) }
    private var upcoming: [WidgetSnapshot.Item] {
        guard let s = entry.snap else { return [] }
        let nowTime = entry.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        return s.items.filter { $0.date > today || ($0.date == today && ($0.time.isEmpty || $0.time >= nowTime)) }
    }
    private var countdown: Int? {
        guard let s = entry.snap, !s.start.isEmpty, s.start > today else { return nil }
        return WidgetSnapshot.daysBetween(entry.date, s.start)
    }

    var body: some View {
        if let s = entry.snap {
            switch family {
            case .accessoryInline:
                if let n = countdown { Text("\(s.title) in \(n)d") } else if let i = upcoming.first { Text("\(i.time) \(i.title)") } else { Text(s.title) }
            case .accessoryCircular:
                if let n = countdown {
                    VStack(spacing: 0) { Text("\(n)").font(.title2.bold()); Text("days").font(.caption2) }
                } else { Image(systemName: upcoming.first?.symbol ?? "suitcase.rolling") }
            case .accessoryRectangular:
                VStack(alignment: .leading) {
                    Text(s.title).font(.headline).lineLimit(1)
                    if let n = countdown { Text("\(n) day\(n == 1 ? "" : "s") to go") }
                    else if let i = upcoming.first { Text("\(i.time.isEmpty ? "" : i.time + " ")\(i.title)").lineLimit(2) }
                    else { Text("Nothing planned next") }
                }
            case .systemMedium:
                HStack(alignment: .top) {
                    header(s).frame(maxWidth: 120, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(upcoming.prefix(3).enumerated()), id: \.offset) { _, i in itemRow(i) }
                        if upcoming.isEmpty { Text("Nothing planned next.").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            default:
                VStack(alignment: .leading, spacing: 6) {
                    header(s)
                    Spacer(minLength: 0)
                    if let i = upcoming.first { itemRow(i) }
                }
            }
        } else {
            Text("Open Trippy to load your trip.").font(.caption)
        }
    }

    private func header(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.title).font(.caption.weight(.bold)).lineLimit(2)
            if let n = countdown {
                Text("\(n)").font(.system(size: 36, weight: .bold, design: .rounded)).contentTransition(.numericText())
                Text(n == 1 ? "day to go" : "days to go").font(.caption2).foregroundStyle(.secondary)
            } else if let c = s.cityByDay[today] {
                Label(c, systemImage: "mappin").font(.caption2).foregroundStyle(.secondary)
            }
            if s.openTasks > 0 { Text("\(s.openTasks) to book").font(.caption2).foregroundStyle(Color.trippy) }
        }
    }

    private func itemRow(_ i: WidgetSnapshot.Item) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: i.symbol).font(.caption).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(i.title).font(.caption.weight(.semibold)).lineLimit(2)
                Text([i.date == today ? "Today" : WidgetSnapshot.date(i.date)?.formatted(.dateTime.weekday(.abbreviated).day()) ?? "", i.time, i.place].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
