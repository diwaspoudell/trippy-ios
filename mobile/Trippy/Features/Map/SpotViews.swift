import SwiftUI
import MapKit

struct HoodView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let hoodId: String
    @Binding var cat: Category?
    var edit: (EditTarget) -> Void
    var detail: (String) -> Void
    var walk: (WalkStart) -> Void
    @State private var filter = "all"
    @State private var showRemoved = false

    var body: some View {
        if let h = store.hood(hoodId) {
            let all = store.spots.filter { $0.hood == h.id && store.relevant($0.who) }
            let f = filter
            let keep: (Spot) -> Bool = { s in
                if f == "todo" { return !store.isDone(spot: s.id) }
                if f == "book" { return s.tags.contains("book") }
                if f == "ver" { return s.place == nil }
                return true
            }
            let removed = store.removedSpots.filter { $0.hood == h.id }
            List {
                Section {
                    if !h.gw.isEmpty { Label(h.gw, systemImage: "clock").font(.callout) }
                    let c = (all.filter { store.isDone(spot: $0.id) }.count, all.count)
                    VStack(alignment: .leading) {
                        Text("\(c.0) of \(c.1) done").font(.caption).foregroundStyle(.secondary)
                        ProgressView(value: Double(c.0), total: Double(max(1, c.1)))
                    }
                    AskAIButton(question: "Suggest a few places in \(h.name) (\(h.id)) that we haven't saved yet\(cat.map { ", only \($0.label)" } ?? ""). Check what's already saved there first.",
                                label: "Suggest \(cat.map { $0.label.lowercased() + " " } ?? "")places in \(h.label)")
                    Button { walk(WalkStart(name: h.name, ll: h.ll)) } label: { Label("Photo walk from \(h.label)", systemImage: "camera") }
                    Picker("Show", selection: $filter) {
                        Text("All").tag("all"); Text("To do").tag("todo"); Text("Book ahead").tag("book"); Text("No real place").tag("ver")
                    }.pickerStyle(.segmented)
                }
                ForEach(Category.allCases.filter { cat == nil || $0 == cat }) { k in
                    let its = all.filter { $0.cat == k && keep($0) }
                    if !its.isEmpty {
                        Section(k.label) {
                            ForEach(its) { s in SpotRow(spot: s, detail: { detail(s.id) }, edit: edit) }
                        }
                    }
                }
                if !removed.isEmpty {
                    Section {
                        DisclosureGroup("Removed places (\(removed.count))", isExpanded: $showRemoved) {
                            ForEach(removed) { s in
                                HStack { Text(s.name).strikethrough().foregroundStyle(.secondary); Spacer(); Button("Restore") { store.restore(s.id) } }
                            }
                        }
                    }
                }
            }
            .navigationTitle(h.name)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { edit(.new("spot", ["hood": .string(h.id), "cat": "eat", "tags": [], "who": []])) } label: { Label("Add a place", systemImage: "plus") }
                        Button { if let r = store.get(h.id) { edit(.edit(r)) } } label: { Label("Edit neighborhood", systemImage: "pencil") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        } else {
            ContentUnavailableView("This neighborhood was removed", systemImage: "mappin.slash")
        }
    }
}

struct SpotRow: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let spot: Spot
    var detail: () -> Void
    var edit: (EditTarget) -> Void

    var body: some View {
        let done = store.isDone(spot: spot.id)
        let v = store.viewAs
        let fit = store.dietFit(spot, who: v.isEmpty ? [] : [v])
        HStack(alignment: .top, spacing: 10) {
            Button { toggleDone() } label: { Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(done ? Color.green : Color.secondary) }
                .buttonStyle(.plain).accessibilityLabel(done ? "Mark not done" : "Mark done")
            Button(action: detail) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(spot.name).foregroundStyle(Color.primary).strikethrough(done)
                    if !spot.note.isEmpty { Text(spot.note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    FlowRow {
                        if spot.place == nil { Tag(text: "No real place yet", color: .orange) }
                        if spot.tags.contains("vegan") || (spot.place?.diet["vegan"] ?? "").contains("yes") { Tag(text: "Vegan", color: .green) }
                        if let fit { Tag(text: fit.label, color: fit.ok ? .green : fit.unknown ? .secondary : .red) }
                        ForEach(spot.tags.filter { $0 != "vegan" }, id: \.self) { t in Tag(text: TAGS.first { $0.0 == t }?.1 ?? t) }
                        if store.rating(spot.id) == -1 { Tag(text: "Not for you", color: .secondary, symbol: "hand.thumbsdown") }
                        else if !store.lovedBy(spot.id).isEmpty { Tag(text: "Loved by \(store.lovedBy(spot.id).joined(separator: ", "))", color: .pink, symbol: "heart.fill") }
                        AITag(by: spot.by)
                        WhoChip(who: spot.who)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .swipeActions(edge: .leading) { Button(done ? "Not done" : "Done") { toggleDone() }.tint(.green) }
        .swipeActions(edge: .trailing) { Button("Remove", role: .destructive) { app.removeWithUndo(spot.id, what: "place") } }
        .contextMenu {
            Button { AppleMaps.directions(to: spot) } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") }
            Button { AppleMaps.directions(to: spot, mode: MKLaunchOptionsDirectionsModeWalking) } label: { Label("Walking directions", systemImage: "figure.walk") }
            Button { app.showOnMap(hood: spot.hood, spot: spot.id) } label: { Label("Show on map", systemImage: "map") }
            Button { toggleDone() } label: { Label(done ? "Mark not done" : "Mark done", systemImage: "checkmark") }
            TasteMenu(spotId: spot.id)
            Button { if let r = store.get(spot.id) { edit(.edit(r)) } } label: { Label("Edit", systemImage: "pencil") }
            Button(role: .destructive) { app.removeWithUndo(spot.id, what: "place") } label: { Label("Remove place", systemImage: "trash") }
        }
        .sensoryFeedback(.success, trigger: done)
    }

    private func toggleDone() {
        let on = !store.isDone(spot: spot.id)
        store.setFlag("done:" + spot.id, kind: "done", on)
        if on, store.rating(spot.id) == 0, let x = store.tasteTarget(spot: spot.id), let ps = store.raters {
            app.say("Done. Loved \(x.name)?") { store.rate(x, 1, people: ps) }
        }
    }
}

/// Loved it / Not for me. On "Everyone" with several travellers, asks who's rating first.
struct TasteMenu: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let spotId: String
    var body: some View {
        let r = store.rating(spotId)
        if store.raters != nil {
            Button { rate(1) } label: { Label(r == 1 ? "Take back “Loved it”" : "Loved it", systemImage: r == 1 ? "heart.slash" : "heart") }
            Button { rate(-1) } label: { Label(r == -1 ? "Take back “Not for me”" : "Not for me", systemImage: "hand.thumbsdown") }
        } else {
            Menu {
                ForEach(store.people) { p in
                    Button(p.name) { store.setViewAs(p.id); rate(1) }
                }
            } label: { Label("Loved it… (who?)", systemImage: "heart") }
        }
    }
    private func rate(_ v: Int) {
        guard let x = store.tasteTarget(spot: spotId), let ps = store.raters else { return }
        let nv = store.rate(x, v, people: ps)
        let who = ps.map { store.nameOf($0) }.joined(separator: " & ")
        app.say(nv == 1 ? "\(who): loved \(x.name). The planner will look for more like it." : nv == -1 ? "\(x.name) won't be suggested to \(who) again." : "Took back \(who)'s rating of \(x.name).")
    }
}

/// A place: Apple's own place card (hours, photos, reviews), Look Around, and directions.
struct SpotDetailView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let spotId: String
    var edit: (EditTarget) -> Void
    @State private var item: MKMapItem?
    @State private var scene: MKLookAroundScene?
    @State private var showCard = false

    var body: some View {
        NavigationStack {
            if let s = store.spot(spotId) {
                List {
                    if let scene {
                        LookAroundPreview(initialScene: scene).frame(height: 190).listRowInsets(EdgeInsets())
                    }
                    Section {
                        if !s.note.isEmpty { Text(s.note) }
                        LabeledContent("Category", value: s.cat.label)
                        if let h = store.hood(s.hood) { LabeledContent("Neighborhood", value: h.name) }
                        if let p = s.place {
                            if !p.address.isEmpty { LabeledContent("Address", value: p.address) }
                            if !p.hours.isEmpty { LabeledContent("Hours", value: p.hours) }
                            if !p.phone.isEmpty, let u = URL(string: "tel:" + p.phone.filter { "+0123456789".contains($0) }) { Link(destination: u) { Label(p.phone, systemImage: "phone") } }
                            if let u = safeURL(p.website) { SafariLink(title: "Website", url: u) }
                        }
                        if !s.who.isEmpty { LabeledContent("For", value: store.whoLabel(s.who)) }
                    }
                    Section {
                        Button { AppleMaps.directions(to: s) } label: { Label("Directions in Apple Maps", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
                        Button { AppleMaps.directions(to: s, mode: MKLaunchOptionsDirectionsModeWalking) } label: { Label("Walking directions", systemImage: "figure.walk") }
                        if item != nil { Button { showCard = true } label: { Label("Hours, photos and reviews", systemImage: "info.circle") } }
                        Button { store.setFlag("done:" + s.id, kind: "done", !store.isDone(spot: s.id)) } label: {
                            Label(store.isDone(spot: s.id) ? "Mark not done" : "Mark done", systemImage: "checkmark.circle")
                        }
                        TasteMenu(spotId: s.id)
                    }
                }
                .navigationTitle(s.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button("Edit") { if let r = store.get(s.id) { dismiss(); edit(.edit(r)) } } }
                }
                .task {
                    item = await AppleMaps.mapItem(for: s)
                    if let ll = s.coordinate { scene = try? await MKLookAroundSceneRequest(coordinate: ll.coordinate).scene }
                }
                .modifier(PlaceCardSheet(item: item, show: $showCard))
            } else {
                ContentUnavailableView("This place was removed", systemImage: "mappin.slash")
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Apple's own place card (iOS 18 and later).
struct PlaceCardSheet: ViewModifier {
    var item: MKMapItem?
    @Binding var show: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.mapItemDetailSheet(item: Binding(get: { show ? item : nil }, set: { if $0 == nil { show = false } }))
        } else {
            content.onChange(of: show) { _, on in if on { item?.openInMaps(); show = false } }
        }
    }
}
