import SwiftUI

struct PlanView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @State private var editing: EditTarget?
    @State private var routeDay: String?

    var body: some View {
        NavigationStack {
            Group {
                if !store.hasTrip { loading } else { content }
            }
            .tripChrome(store.tripInfo?.title ?? "Trippy")
            .sheet(item: $editing) { RecordEditor(target: $0) }
            .sheet(item: Binding(get: { routeDay.map { IdentifiedString(value: $0) } }, set: { routeDay = $0?.value })) { d in
                DayRouteView(day: d.value)
            }
        }
    }

    private var loading: some View {
        Group {
            if store.status == .passcode {
                ContentUnavailableView { Label("Locked", systemImage: "lock") } description: { Text("Enter the trip passcode to load the shared plan.") }
            } else {
                ContentUnavailableView { Label("Loading the trip", systemImage: "icloud.and.arrow.down") } description: { Text("The plan loads the first time you're online. After that it works offline.") }
            }
        }
    }

    private var content: some View {
        let T = store.tripInfo!
        let days = Day.days(T.start, T.end)
        let legs = store.legs
        let items = store.planItems.filter { store.relevant($0.who) }
        let v = store.viewAs
        let mine: Set<String>? = v.isEmpty ? nil : store.resolve([v])
        let dayset = Set(days)
        let stray = items.filter { !dayset.contains($0.date) }.sorted { $0.date < $1.date }
        return List {
            Section {
                HeroCard(T: T, days: days, legs: legs, mine: mine) { if let r = store.get("trip") { editing = .edit(r) } }
                if !T.summary.isEmpty { Text(T.summary).font(.callout).foregroundStyle(.secondary) }
            }
            BackgroundJobsSection()
            TodayBriefSection(days: days)
            if let c = app.curator { ForYouSection(curator: c) }
            NudgesSection(T: T, days: days, legs: legs, items: items, mine: mine) { editing = $0 }

            Section {
                ForEach(legs.filter { store.relevant($0.who) }) { l in
                    Button { editing = .edit(store.get(l.id)!) } label: { StayRow(leg: l) }
                        .swipeActions { Button("Delete", role: .destructive) { app.removeWithUndo(l.id, what: "stay") } }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(store.cities) { c in
                            Button(c.name) { if let r = store.get(c.id) { editing = .edit(r) } }
                                .buttonStyle(.bordered).tint(c.color).controlSize(.small)
                        }
                        Button { editing = .new("city") } label: { Label("City", systemImage: "plus") }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            } header: {
                SectionHeader(title: "Stays") { editing = .new("leg", newStayDefaults(days: days, legs: legs, T: T)) }
            }

            ForEach(Array(days.enumerated()), id: \.element) { i, iso in
                DaySection(iso: iso, prev: i > 0 ? days[i - 1] : nil, isLast: i == days.count - 1, legs: legs, items: items.filter { $0.date == iso }, mine: mine,
                           edit: { editing = $0 }, route: { routeDay = iso })
            }

            if !stray.isEmpty {
                Section {
                    ForEach(stray) { p in
                        Button { if let r = store.get(p.id) { editing = .edit(r) } } label: {
                            Label { VStack(alignment: .leading) { Text(p.title); Text(Day.ok(p.date) ? Day.fmt(p.date) : "No date").font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: p.symbol) }
                        }
                    }
                } header: { Text("Outside the trip dates") } footer: { Text("These plan items are dated outside the trip. Tap one to move it to a trip day.") }
            }

            Section {
                ForEach(store.list("callout")) { r in
                    DisclosureGroup {
                        Text(r.data.str("body")).font(.callout)
                        if let link = r.data["link"]?.array, link.count > 1, let u = safeURL(link[1].string ?? "") {
                            SafariLink(title: link[0].string ?? "Link", url: u)
                        }
                        Button("Edit") { editing = .edit(r) }.font(.callout)
                    } label: { Label(r.data.str("title"), systemImage: "info.circle") }
                }
            } header: { SectionHeader(title: "Good to know") { editing = .new("callout") } }

            Section {
                let wishes = store.list("wish").filter { store.relevant($0.data.list("who")) }
                if wishes.isEmpty { Text("No ideas yet.").foregroundStyle(.secondary) }
                ForEach(wishes) { r in
                    Button { editing = .edit(r) } label: {
                        HStack(alignment: .top) {
                            Image(systemName: "lightbulb").foregroundStyle(.yellow)
                            VStack(alignment: .leading, spacing: 4) { Text(r.data.str("text")).foregroundStyle(Color.primary); WhoChip(who: r.data.list("who")) }
                        }
                    }
                    .swipeActions { Button("Delete", role: .destructive) { app.removeWithUndo(r.id, what: "idea") } }
                }
            } header: { SectionHeader(title: "Ideas") { editing = .new("wish", v.isEmpty ? [:] : ["who": .list([v])]) } }

            QuickAddSection { editing = $0 }
            DraftGuideSection(T: T, days: days)
        }
        .listStyle(.insetGrouped)
        .refreshable { await store.sync().value; await app.curator?.refresh(store, force: true) }
        .task(id: store.cities.map(\.id).joined() + store.legs.map(\.id).joined()) { await app.curator?.refresh(store) }
    }

    private func newStayDefaults(days: [String], legs: [Leg], T: TripInfo) -> JSONObject {
        let ids = store.cities.map(\.id)
        let n = Stays.next(days, legs, ids)
        let city = n.flatMap { ids.contains($0.city) ? $0.city : nil } ?? ids.first ?? "other"
        return ["city": .string(city), "from": .string(n?.from ?? T.start), "to": .string(n?.to ?? T.end), "who": []]
    }
}

struct IdentifiedString: Identifiable { var value: String; var id: String { value } }

struct SectionHeader: View {
    var title: String
    var add: (() -> Void)?
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let add { Button(action: add) { Image(systemName: "plus.circle.fill").font(.title3) }.accessibilityLabel("Add to \(title)") }
        }
    }
}

struct HeroCard: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let T: TripInfo
    let days: [String]
    let legs: [Leg]
    let mine: Set<String>?
    var onEdit: () -> Void

    var body: some View {
        let left = Day.between(Day.today, T.start), endIn = Day.between(Day.today, T.end)
        let openTasks = store.tasks.filter { !store.isDone(task: $0.id) && store.relevant($0.owner) }.count
        VStack(alignment: .leading, spacing: 14) {
            if T.hasDates {
                Text("\(Day.short(T.start)) – \(Day.fmt(T.end, .dateTime.month(.abbreviated).day().year())) · \(days.count) days")
                    .font(.caption.weight(.semibold)).textCase(.uppercase).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if left > 0 { Text("\(left)").font(.system(.largeTitle, design: .rounded, weight: .bold)); Text(left == 1 ? "day to go" : "days to go") }
                    else if endIn >= 0 { Text("Day \(1 - left)").font(.system(.largeTitle, design: .rounded, weight: .bold)); Text("of \(days.count)") }
                    else { Text("Done").font(.system(.largeTitle, design: .rounded, weight: .bold)); Text("welcome home") }
                }
                .contentTransition(.numericText())
            }
            let segs = citySegments()
            if !segs.isEmpty {
                GeometryReader { g in
                    HStack(spacing: 2) {
                        ForEach(Array(segs.enumerated()), id: \.offset) { _, s in
                            RoundedRectangle(cornerRadius: 3).fill(s.city.isEmpty ? Color.secondary.opacity(0.2) : store.cityColor(s.city))
                                .frame(width: max(4, g.size.width * CGFloat(s.n) / CGFloat(max(1, days.count)) - 2))
                        }
                    }
                }
                .frame(height: 8)
                .accessibilityLabel(segs.map { "\(store.cityName($0.city).isEmpty ? "Travel" : store.cityName($0.city)) \($0.n) days" }.joined(separator: ", "))
                HStack { ForEach(Array(segs.filter { !$0.city.isEmpty }.enumerated()), id: \.offset) { _, s in Text(store.cityName(s.city)).font(.caption2).foregroundStyle(.secondary).lineLimit(1) } }
            }
            HStack(spacing: 0) {
                stat("\(store.spots.count)", "places saved") { app.tab = .map }
                stat("\(openTasks)", "to book") { app.tab = .book }
                stat("\(store.people.count)", store.people.count == 1 ? "traveller" : "travellers") { app.tab = .people }
                stat(spent, "spent") { app.tab = .money }
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            Button(action: onEdit) { Image(systemName: "pencil.circle.fill").font(.title2).symbolRenderingMode(.hierarchical).foregroundStyle(.tint) }
                .padding(.top, 4).accessibilityLabel("Edit trip")
        }
    }

    /// The trip's spending in its main currency, for the header.
    private var spent: String {
        let byCur = Dictionary(grouping: store.expenses, by: \.currency).mapValues { $0.reduce(0) { $0 + $1.amount } }
        guard let top = byCur.max(by: { $0.value < $1.value }) else { return "0" }
        return top.value.formatted(.currency(code: top.key).precision(.fractionLength(0)))
    }

    private func stat(_ n: String, _ label: String, go: @escaping () -> Void) -> some View {
        Button(action: go) {
            VStack(alignment: .leading) { Text(n).font(.title3.bold()); Text(label).font(.caption) }.foregroundStyle(Color.primary).frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(.plain)
    }

    private struct Seg { var city: String; var n: Int }
    private func citySegments() -> [Seg] {
        var segs: [Seg] = []
        for iso in days {
            var tally: [String: Int] = [:]
            for (pid, leg) in whereOn(store, iso, legs) { if let leg, mine?.contains(pid) ?? true { tally[leg.city, default: 0] += 1 } }
            let city = tally.max { $0.value < $1.value }?.key ?? ""
            if let last = segs.last, last.city == city { segs[segs.count - 1].n += 1 } else { segs.append(Seg(city: city, n: 1)) }
        }
        return segs
    }
}

/// Where each person sleeps on a day: the stay that starts that day wins on handover days.
@MainActor
func whereOn(_ store: TripStore, _ iso: String, _ legs: [Leg]) -> [(String, Leg?)] {
    store.people.map { p in
        let on = legs.filter { iso >= $0.from && iso <= $0.to && store.resolve($0.who).contains(p.id) }.sorted { $0.from > $1.from }
        return (p.id, on.first)
    }
}

struct StayRow: View {
    @Environment(TripStore.self) private var store
    let leg: Leg
    var body: some View {
        let nights = Day.between(leg.from, leg.to)
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(store.cityColor(leg.city)).frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack { Text(store.cityName(leg.city)).font(.headline).foregroundStyle(Color.primary); WhoChip(who: leg.who); AITag(by: leg.by) }
                Text("\(Day.short(leg.from)) – \(leg.approx ? "~" : "")\(Day.short(leg.to)) · \(leg.approx ? "~" : "")\(nights) night\(nights == 1 ? "" : "s")").font(.subheadline).foregroundStyle(.secondary)
                if !leg.where_.isEmpty { Text(leg.where_).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
    }
}
