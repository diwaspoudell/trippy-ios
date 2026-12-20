import SwiftUI
import MapKit

/// "Real place": found with Apple Maps. Picking one fills the name, the pin and the category.
struct PlaceField: View {
    @Environment(TripStore.self) private var store
    let cities: Bool
    @Binding var draft: JSONObject
    let kind: String
    @State private var searching = false

    var body: some View {
        let place = draft["place"]?.object
        Section {
            if let place {
                VStack(alignment: .leading, spacing: 2) {
                    Label(place.str("name"), systemImage: "mappin.circle")
                        .font(.body.weight(.medium))
                    let sub = [place.str("address"), place.str("region")].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Button(place == nil ? (cities ? "Search for the city" : "Search Apple Maps") : "Change") { searching = true }
            if place != nil && !cities { Button("Not linked to a place", role: .destructive) { draft["place"] = nil } }
        } header: { Text(cities ? "Find the city" : "Real place") } footer: {
            if !cities { Text("Linking the real place gives it a pin, Apple's place card, hours and directions.") }
        }
        .sheet(isPresented: $searching) {
            if cities {
                CitySearchSheet { c in
                    draft["place"] = ["name": .string(c.name), "ll": c.ll.json, "country": .string(c.country), "region": .string(c.region), "src": "apple"]
                    draft["name"] = .string(c.name)
                }
            } else {
                PlaceSearchSheet(near: store.hood(draft.str("hood"))?.ll ?? store.tripCenter) { item in
                    let json = AppleMaps.placeJSON(item)
                    draft["place"] = .object(json)
                    if draft.str("name").isEmpty { draft["name"] = json["name"] }
                    draft["ll"] = json["ll"]
                    if kind == "spot", let c = item.pointOfInterestCategory { draft["cat"] = .string(AppleMaps.category(c).rawValue) }
                    if draft.str("hood").isEmpty, let h = store.nearestHood(json["ll"]?.latLon) { draft["hood"] = .string(h.id) }
                }
            }
        }
    }
}

struct PlaceSearchSheet: View {
    var near: LatLon?
    var pointsOnly = false
    var picked: (MKMapItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search: PlaceSearch?

    var body: some View {
        NavigationStack {
            Group {
                if let search {
                    @Bindable var search = search
                    List(search.completions, id: \.self) { c in
                        Button {
                            Task { if let item = await search.resolve(c) { picked(item); dismiss() } }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(c.title).foregroundStyle(Color.primary)
                                if !c.subtitle.isEmpty { Text(c.subtitle).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    .overlay { if search.query.isEmpty { ContentUnavailableView("Search Apple Maps", systemImage: "magnifyingglass", description: Text("Type a place's name, like a café or a museum.")) } }
                    .searchable(text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Place name")
                }
            }
            .navigationTitle("Find a place").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear { if search == nil { search = PlaceSearch(near: near, pointsOnly: pointsOnly) } }
    }
}

struct CitySearchSheet: View {
    var picked: (AppleMaps.CityResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""
    @State private var results: [AppleMaps.CityResult] = []
    @State private var note = ""

    var body: some View {
        NavigationStack {
            List(results) { c in
                Button { picked(c); dismiss() } label: {
                    VStack(alignment: .leading) { Text(c.name).foregroundStyle(Color.primary); Text(c.region).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .overlay { if results.isEmpty { ContentUnavailableView(note.isEmpty ? "Search a city" : note, systemImage: "building.2", description: Text("For example Lisbon or Porto.")) } }
            .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "City or town")
            .task(id: q) {
                guard q.count >= 2 else { results = []; return }
                try? await Task.sleep(for: .milliseconds(300))
                do { results = try await AppleMaps.searchCities(q); note = results.isEmpty ? "Nothing found" : "" }
                catch { results = []; note = "Search isn't available right now" }
            }
            .navigationTitle("Find a city").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
