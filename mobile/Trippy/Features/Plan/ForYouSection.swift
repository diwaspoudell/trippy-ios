import SwiftUI
import MapKit

/// The autopilot shelf on the Trip tab: stays, sights and food Trippy picked with Apple Maps.
/// Swipe right to keep, left to remove (and say why, if you like); tap for Apple's place card.
struct ForYouSection: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let curator: Curator
    @State private var shelf: Shelf = .see
    @State private var removing: Pick?
    @State private var card: Pick?

    var body: some View {
        let list = curator.picks[shelf] ?? []
        Section {
            Picker("Show", selection: $shelf) {
                ForEach(Shelf.allCases) { Label($0.short, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.segmented).listRowSeparator(.hidden)
            if shelf == .eat { DietQuestion() }
            if curator.working.contains(shelf) && list.isEmpty {
                HStack { ProgressView(); Text(curator.stage[shelf] ?? "Finding \(shelf.title.lowercased()) in Apple Maps").foregroundStyle(.secondary) }
            } else if list.isEmpty {
                Text(curator.error.isEmpty ? "Nothing new to suggest here. Pull down to look again." : curator.error).foregroundStyle(.secondary)
            }
            ForEach(list) { p in
                Button { card = p } label: { PickRow(p: p, centre: curator.centreName) }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading) {
                        Button { keep(p) } label: { Label("Keep", systemImage: "plus") }.tint(.green)
                    }
                    .swipeActions(edge: .trailing) {
                        Button { removing = p } label: { Label("Remove", systemImage: "xmark") }.tint(.red)
                    }
                    .contextMenu {
                        Button { keep(p) } label: { Label("Keep", systemImage: "plus") }
                        Button(role: .destructive) { removing = p } label: { Label("Remove", systemImage: "xmark") }
                    }
            }
        } header: {
            HStack {
                Text(curator.centreName.isEmpty ? "For you" : "For you in \(curator.centreName)")
                Spacer()
                if !curator.working.isEmpty { ProgressView().controlSize(.mini) }
            }
        } footer: {
            if !list.isEmpty {
                Text(curator.byTeam.contains(shelf)
                     ? "Picked by Trippy's \(shelf.short.lowercased()) expert and checked by the trip manager, on this iPhone. Swipe right to keep, left to remove."
                     : "Swipe right to keep, left to remove. Trippy learns from what you remove.")
            }
        }
        .confirmationDialog("Why remove \(removing?.name ?? "it")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            if let p = removing {
                ForEach(RemoveReason.options(for: p.shelf)) { r in Button(r.label) { curator.remove(p, why: r, store); app.say("Removed. I'll pick with that in mind.") } }
                Button("Just remove it") { curator.remove(p, why: nil, store) }
            }
        }
        .placeCard($card)
    }

    private func keep(_ p: Pick) {
        let id = curator.keep(p, store)
        app.say(p.shelf == .stay && store.get(id)?.kind == "leg" ? "\(p.name) is your stay in \(curator.centreName)." : "Kept \(p.name).") {
            if let r = store.get(id), r.kind == "spot" { store.remove(id) } else if store.get(id)?.kind == "leg" { store.update(id, ["where": ""]) }
        }
    }
}

struct PickRow: View {
    let p: Pick
    let centre: String
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: p.shelf.symbol)
                .font(.body).foregroundStyle(.tint)
                .frame(width: 36, height: 36).background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.body).lineLimit(1)
                Text([p.why, p.area].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the place card. Swipe to keep or remove.")
    }
}

/// Asked once, only when there's food to pick and nobody's diet is known.
struct DietQuestion: View {
    @Environment(TripStore.self) private var store
    @AppStorage("diet-asked") private var asked = ""

    var body: some View {
        if asked != store.trip.id, store.people.allSatisfy({ $0.diet == "any" }) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Anyone vegetarian or vegan?").font(.subheadline.weight(.semibold))
                HStack {
                    Button("No") { asked = store.trip.id }
                    Button("Vegetarian") { set("vegetarian") }
                    Button("Vegan") { set("vegan") }
                }.buttonStyle(.bordered).controlSize(.small)
            }
        }
    }
    private func set(_ d: String) {
        if store.people.isEmpty { store.put(TripStore.newId("person"), kind: "person", data: ["name": "Me", "diet": .string(d), "order": 0]) }
        else { for p in store.people { store.update(p.id, ["diet": .string(d)]) } }
        // A card to show staff, which the iPhone translates into the local language.
        if !store.list("diet").contains(where: { $0.data.str("diet") == d }) {
            let en = d == "vegan"
                ? "I am vegan. I don't eat meat, fish, seafood, eggs, dairy or honey, and no meat or fish stock or sauces. Thank you!"
                : "I am vegetarian. I don't eat meat, fish or seafood, and no meat or fish stock or sauces. Eggs and dairy are fine. Thank you!"
            store.put(TripStore.newId("diet"), kind: "diet", data: ["title": .string(d == "vegan" ? "Vegan" : "Vegetarian"), "diet": .string(d), "en": .string(en), "ja": "", "order": 0])
        }
        asked = store.trip.id
    }
}

/// Apple's own place card for a pick: hours, photos, ratings and directions from Apple Maps.
struct PlaceCardModifier: ViewModifier {
    @Binding var pick: Pick?
    @State private var item: MKMapItem?
    func body(content: Content) -> some View {
        Group {
            if #available(iOS 18.0, *) { content.mapItemDetailSheet(item: $item) }
            else { content.sheet(item: Binding(get: { item.map { IdentifiedItem(item: $0) } }, set: { item = $0?.item })) { LookAroundCard(item: $0.item) } }
        }
        .onChange(of: pick) { _, p in
            guard let p else { return }
            Task { item = await Self.resolve(p); pick = nil }
        }
    }
    static func resolve(_ p: Pick) async -> MKMapItem {
        if #available(iOS 18.0, *), let raw = p.place["apple"]?.string, !raw.isEmpty, let id = MKMapItem.Identifier(rawValue: raw),
           let it = try? await MKMapItemRequest(mapItemIdentifier: id).mapItem { return it }
        return AppleMaps.pin(p.ll, name: p.name)
    }
}
struct IdentifiedItem: Identifiable { let id = UUID(); let item: MKMapItem }
struct LookAroundCard: View {
    let item: MKMapItem
    @State private var scene: MKLookAroundScene?
    var body: some View {
        NavigationStack {
            List {
                if let scene { LookAroundPreview(initialScene: scene).frame(height: 220).listRowInsets(EdgeInsets()) }
                Button { item.openInMaps() } label: { Label("Open in Apple Maps", systemImage: "map") }
            }
            .navigationTitle(item.name ?? "Place").navigationBarTitleDisplayMode(.inline)
            .task { scene = try? await MKLookAroundSceneRequest(mapItem: item).scene }
        }
        .presentationDetents([.medium, .large])
    }
}
extension View { func placeCard(_ pick: Binding<Pick?>) -> some View { modifier(PlaceCardModifier(pick: pick)) } }
