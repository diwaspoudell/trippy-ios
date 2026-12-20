import SwiftUI

struct DaySection: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let iso: String
    let prev: String?
    let isLast: Bool
    let legs: [Leg]
    let items: [PlanItem]
    let mine: Set<String>?
    var edit: (EditTarget) -> Void
    var route: () -> Void

    private struct Party: Identifiable { var id: String; var leg: Leg?; var ids: [String] }

    var body: some View {
        let parties = partiesOn(iso)
        let prevWhere: [String: String]? = prev.map { d in
            var m: [String: String] = [:]
            for (pid, leg) in whereOn(store, d, legs) { if let leg { m[pid] = leg.city } }
            return m
        }
        let cities = parties.compactMap { $0.leg?.city }
        let hol = store.holidays(on: iso, in: cities)
        let sorted = items.sorted { Day.timeKey($0.time) < Day.timeKey($1.time) }
        let stops = sorted.compactMap { store.spot($0.spot) }.filter { $0.coordinate != nil }
        Section {
            if !parties.isEmpty || !hol.isEmpty {
                FlowRow {
                    ForEach(parties) { p in
                        if let leg = p.leg {
                            let moved = prevWhere.map { pw in p.ids.contains { pw[$0] != leg.city } } ?? false
                            HStack(spacing: 4) {
                                Circle().fill(store.cityColor(leg.city)).frame(width: 8, height: 8)
                                Text(store.cityName(leg.city)).font(.caption.weight(.semibold))
                                if parties.count > 1 || mine != nil { Text(store.whoLabel(p.ids)).font(.caption).foregroundStyle(.secondary) }
                                if moved { Tag(text: (prevWhere.map { pw in p.ids.allSatisfy { pw[$0] == nil } } ?? false) ? "Arrive" : "Travel day", color: .blue, symbol: "tram.fill") }
                            }
                        } else if prev == nil || (prevWhere.map { pw in p.ids.contains { pw[$0] != nil } } ?? false) {
                            Text("\(store.whoLabel(p.ids)) · \(prev == nil ? "not on the trip yet" : isLast ? "heads home" : "leaves the trip")").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(hol, id: \.self) { h in Tag(text: h.name, color: .red, symbol: "flag.fill") }
                }
            }
            ForEach(sorted) { p in PlanItemRow(item: p, edit: edit) }
            if stops.count >= 2 {
                Button(action: route) { Label("Route for the day · \(stops.count) stops", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }.font(.callout)
            }
            if items.isEmpty, let city = parties.first(where: { $0.leg != nil })?.leg?.city {
                AskAIButton(question: dayPrompt(iso, city), label: "Plan this day with AI", background: true)
            }
        } header: {
            HStack {
                Text(Day.fmt(iso, .dateTime.weekday(.wide).month(.abbreviated).day())).font(.subheadline.weight(.semibold)).textCase(nil)
                    .foregroundStyle(iso == Day.today ? Color.accentColor : Color.primary)
                if iso == Day.today { Tag(text: "Today", color: .accentColor) }
                Spacer()
                Button { edit(.new("plan", ["date": .string(iso), "kind": "note", "who": store.viewAs.isEmpty ? [] : .list([store.viewAs])])) } label: { Image(systemName: "plus.circle") }
                    .accessibilityLabel("Add to \(Day.fmt(iso))")
            }
        }
    }

    private func partiesOn(_ iso: String) -> [Party] {
        var map: [String: Party] = [:], order: [String] = []
        for (pid, leg) in whereOn(store, iso, legs) {
            if let mine, !mine.contains(pid) { continue }
            let k = leg?.id ?? "none"
            if map[k] == nil { map[k] = Party(id: k, leg: leg, ids: []); order.append(k) }
            map[k]!.ids.append(pid)
        }
        return order.compactMap { map[$0] }.sorted { ($0.leg == nil ? 1 : 0) < ($1.leg == nil ? 1 : 0) }
    }
}

@MainActor
func dayPrompt(_ iso: String, _ city: String) -> String {
    let store = AppModel.shared.store
    let name = store?.cityName(city) ?? ""
    let long = Day.fmt(iso, .dateTime.weekday(.wide).month(.wide).day())
    return "Plan \(long) (\(iso))\(name.isEmpty || city == "other" ? "" : " in \(name)"). Suggest a few things to do and where to eat, with real places, as plan items on \(iso). Check our saved spots first."
}

struct PlanItemRow: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let item: PlanItem
    var edit: (EditTarget) -> Void
    var body: some View {
        Button { if let r = store.get(item.id) { edit(.edit(r)) } } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.symbol).foregroundStyle(.tint).frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        if !item.time.isEmpty { Text(item.time).font(.subheadline.monospacedDigit().weight(.semibold)) }
                        Text(item.title).foregroundStyle(Color.primary)
                    }
                    HStack {
                        if let sp = store.spot(item.spot) {
                            Button { AppleMaps.directions(to: sp) } label: { Label(sp.name, systemImage: "location.fill").font(.caption) }.buttonStyle(.borderless)
                        }
                        if !item.walk.isEmpty, store.get(item.walk) != nil {
                            Button { app.showOnMap(walk: item.walk) } label: { Label("Open the walk", systemImage: "camera").font(.caption) }.buttonStyle(.borderless)
                        }
                        WhoChip(who: item.who); AITag(by: item.by)
                    }
                }
            }
        }
        .swipeActions { Button("Delete", role: .destructive) { app.removeWithUndo(item.id, what: "plan item") } }
        .contextMenu {
            if let sp = store.spot(item.spot) {
                Button { AppleMaps.directions(to: sp) } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") }
                Button { app.showOnMap(hood: sp.hood, spot: sp.id) } label: { Label("Show on map", systemImage: "map") }
            }
            Button { if let r = store.get(item.id) { edit(.edit(r)) } } label: { Label("Edit", systemImage: "pencil") }
            Button(role: .destructive) { app.removeWithUndo(item.id, what: "plan item") } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

/// Wraps chips onto as many lines as they need.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > w { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing; row = max(row, s.height)
        }
        return CGSize(width: w, height: y + row)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > b.minX && x + s.width > b.maxX { x = b.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; row = max(row, s.height)
        }
    }
}

/// "Draft this trip with AI": each step asks the planner; nothing is added until someone taps Add.
struct DraftGuideSection: View {
    @Environment(TripStore.self) private var store
    @AppStorage private var hidden: Bool
    let T: TripInfo
    let days: [String]

    init(T: TripInfo, days: [String]) {
        self.T = T; self.days = days
        _hidden = AppStorage(wrappedValue: false, "draft-hidden:\(AppModel.shared.store?.trip.id ?? "")")
    }

    var body: some View {
        let steps = computeSteps()
        let next = steps.firstIndex { !$0.done }
        if !hidden, T.hasDates, let next {
            Section {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                    HStack {
                        Image(systemName: s.done ? "checkmark.circle.fill" : "\(i + 1).circle").foregroundStyle(s.done ? Color.green : i == next ? Color.accentColor : Color.secondary)
                        Text(s.label).foregroundStyle(s.done ? Color.secondary : Color.primary)
                        Spacer()
                        if !s.done { AskAIButton(question: s.question, label: "Draft", background: true) }
                    }
                }
            } header: {
                HStack { Label("Draft this trip with AI", systemImage: "sparkles"); Spacer(); Button("Hide") { hidden = true }.font(.caption) }
            } footer: { Text("Step by step. Nothing is added until you tap Add.") }
        }
    }

    private struct Step { var label: String; var done: Bool; var question: String }
    private func computeSteps() -> [Step] {
        let C = store.cities.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
        let cs = C.isEmpty ? "our destination" : C
        let legs = store.legs, nights = Stays.nights(days), P = store.people
        let staysDone = !legs.isEmpty && Stays.firstGap(nights, legs) == nil && P.allSatisfy { p in
            let t = Stays.tripLegs(legs.filter { store.resolve($0.who).contains(p.id) }, nights)
            return !t.isEmpty && Stays.ownGap(nights, t) == nil
        }
        let cityId: (String) -> String = { store.cityOf($0)?.id ?? "" }
        let stayCities = Array(Set(legs.map { cityId($0.city) }.filter { !$0.isEmpty }))
        let H = store.list("hood").map(TripStore.hood)
        let hoodCity: (Hood) -> String = { h in let c = cityId(h.city); return c.isEmpty ? (store.nearestCity(h.ll)?.id ?? "") : c }
        let S = store.spots
        let spotCity: (Spot) -> String = { s in
            if let h = H.first(where: { $0.id == s.hood }) { let c = hoodCity(h); if !c.isEmpty { return c } }
            return store.nearestCity(s.coordinate)?.id ?? ""
        }
        let hoodsDone = stayCities.isEmpty ? !H.isEmpty : stayCities.allSatisfy { c in H.contains { hoodCity($0) == c } }
        let placesDone = stayCities.isEmpty ? S.count >= 3 : stayCities.allSatisfy { c in S.filter { spotCity($0) == c }.count >= 3 }
        let dayset = Set(days), planned = Set(store.planItems.map(\.date).filter { dayset.contains($0) })
        return [
            Step(label: "Stays", done: staysDone, question: "Draft our stays: propose stays covering every night from \(T.start) to \(T.end) for everyone, across our cities: \(cs). Say roughly where in each city to stay and why. If a stop we'd enjoy is missing, propose it as a city first."),
            Step(label: "Neighborhoods", done: hoodsDone, question: "For each of our cities (\(cs)), propose 3 to 5 neighborhoods worth exploring for our interests."),
            Step(label: "Places", done: placesDone, question: "Propose a few must-see places and places to eat in our neighborhoods that suit our interests and every traveller's diet. Check what's saved first."),
            Step(label: "Day by day", done: !days.isEmpty && planned.count >= (days.count + 1) / 2, question: "Draft a day-by-day plan from \(T.start) to \(T.end): one to three plan items per day, using our stays and saved places, with travel days where we change city. Keep the pace we asked for."),
            Step(label: "Bookings", done: !store.list("task").isEmpty, question: "What needs booking ahead for this trip? Propose booking tasks with the date to book by, for transport, stays and popular places."),
        ]
    }
}

/// Gaps worth acting on, worked out on the phone from the trip data (no AI call).
struct NudgesSection: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let T: TripInfo
    let days: [String]
    let legs: [Leg]
    let items: [PlanItem]
    let mine: Set<String>?
    var edit: (EditTarget) -> Void

    private struct Nudge: Identifiable { var id: String; var symbol: String; var text: String; var sub: String; var action: AnyView }

    var body: some View {
        let hidden = Set(UserDefaults.standard.stringArray(forKey: "trip-nudges-hidden:\(store.trip.id)") ?? [])
        let list = compute().filter { !hidden.contains($0.id) }.prefix(3)
        if !list.isEmpty {
            Section("Worth a look") {
                ForEach(Array(list)) { n in
                    VStack(alignment: .leading, spacing: 6) {
                        Label { Text(n.text).font(.subheadline.weight(.semibold)) } icon: { Image(systemName: n.symbol).foregroundStyle(.orange) }
                        if !n.sub.isEmpty { Text(n.sub).font(.caption).foregroundStyle(.secondary) }
                        n.action
                    }
                    .swipeActions { Button("Hide") { hide(n.id) } }
                }
            }
        }
    }

    private func hide(_ key: String) {
        let k = "trip-nudges-hidden:\(store.trip.id)"
        var h = UserDefaults.standard.stringArray(forKey: k) ?? []
        h.append(key); UserDefaults.standard.set(Array(h.suffix(50)), forKey: k)
        store.viewAsRevision()
    }

    private func compute() -> [Nudge] {
        var out: [Nudge] = []
        let v = store.viewAs, forWho = v.isEmpty ? "" : " for \(store.whoLabel([v]))"
        let soon = store.tasks.filter { Day.ok($0.date) && !store.isDone(task: $0.id) && store.relevant($0.owner) && Day.between(Day.today, $0.date) <= 7 }.sorted { $0.date < $1.date }
        if let first = soon.first {
            out.append(Nudge(id: "book:" + soon.map(\.id).joined(separator: ","), symbol: "calendar",
                             text: "\(soon.count) booking\(soon.count == 1 ? "" : "s") \(Day.between(Day.today, first.date) <= 0 ? "already open" : "open this week")",
                             sub: first.title, action: AnyView(Button("Open Book") { app.tab = .book }.buttonStyle(.bordered).controlSize(.small))))
        }
        let stayBtn: (JSONObject) -> AnyView = { d in
            var data: JSONObject = ["city": .string(store.cities.first?.id ?? "other"), "who": []]
            d.forEach { data[$0.key] = $0.value }
            return AnyView(Button("Add a stay") { edit(.new("leg", data)) }.buttonStyle(.bordered).controlSize(.small))
        }
        if legs.isEmpty && !store.people.isEmpty && days.count > 1 {
            out.append(Nudge(id: "nostays", symbol: "bed.double", text: "No stays yet", sub: "Add where you sleep each night, so the plan knows which city you're in.",
                             action: stayBtn(["from": .string(days[0]), "to": .string(days.last!)])))
        }
        let nights = Stays.nights(days), inTrip = Stays.tripLegs(legs, nights)
        for p in store.people where mine?.contains(p.id) ?? true {
            if let o = Stays.overlap(inTrip.filter { store.resolve($0.who).contains(p.id) }, nights) {
                out.append(Nudge(id: "overlap:\(p.id)\(o.a.id)\(o.b.id)\(o.night)", symbol: "exclamationmark.triangle",
                                 text: "\(p.name) has two stays the night of \(Day.fmt(o.night))",
                                 sub: "\(store.cityName(o.a.city)) (\(Day.short(o.a.from))–\(Day.short(o.a.to))) and \(store.cityName(o.b.city)) (\(Day.short(o.b.from))–\(Day.short(o.b.to))) overlap. Check the dates.",
                                 action: AnyView(Button("Edit stay") { if let r = store.get(o.b.id) { edit(.edit(r)) } }.buttonStyle(.bordered).controlSize(.small))))
                break
            }
        }
        let byPerson = store.people.filter { mine?.contains($0.id) ?? true }.map { p in (p.id, inTrip.filter { store.resolve($0.who).contains(p.id) }) }.filter { !$0.1.isEmpty }
        if let gap = Stays.stayGap(nights, byPerson), !gap.ids.isEmpty {
            let all = gap.ids.count == byPerson.count && (mine == nil || byPerson.count > 1)
            let text = all ? "No stay the night of \(Day.fmt(gap.night))" : "\(gap.ids.map { store.nameOf($0) }.joined(separator: ", ")) \(gap.ids.count == 1 ? "has" : "have") no stay the night of \(Day.fmt(gap.night))"
            out.append(Nudge(id: "stay:\(gap.ids.joined(separator: ","))\(gap.night)", symbol: "bed.double", text: text, sub: "Check the stays, or add the missing one.",
                             action: stayBtn(["from": .string(gap.night), "to": .string(Day.add(gap.night, 1)), "who": all && mine == nil ? [] : .list(gap.ids)])))
        }
        let planned = Set(items.map(\.date))
        let empty = days.filter { iso in iso >= Day.today && !planned.contains(iso) && legs.contains { iso >= $0.from && iso <= $0.to && store.relevant($0.who) } }
        if let e = empty.first {
            let leg = legs.first { e >= $0.from && e <= $0.to && store.relevant($0.who) }
            out.append(Nudge(id: "empty:" + empty.joined(separator: ","), symbol: "calendar.badge.plus", text: "\(empty.count) day\(empty.count == 1 ? " has" : "s have") nothing planned\(forWho)",
                             sub: "Starting \(Day.fmt(e)).", action: AnyView(AskAIButton(question: dayPrompt(e, leg?.city ?? ""), label: "Plan \(Day.short(e)) with AI", background: true))))
        }
        return out
    }
}
