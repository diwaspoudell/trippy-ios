import SwiftUI
import CoreLocation

/// Starting a trip takes one answer: where. Dates are optional. Trippy then picks stays, sights
/// and food on its own, and asks about anything else (diets, who's going) only when it matters.
struct SetupView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var cities: [AppleMaps.CityResult] = []
    @State private var withDates = false
    @State private var start = Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
    @State private var end = Calendar.current.date(byAdding: .day, value: 34, to: Date()) ?? Date()
    @State private var busy = false
    @State private var locating = false
    @State private var error = ""
    @State private var searching = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { useLocation() } label: {
                        HStack { Label("Where I am now", systemImage: "location.fill"); if locating { Spacer(); ProgressView() } }
                    }
                    Button { searching = true } label: { Label(cities.isEmpty ? "Choose a city" : "Add another city", systemImage: "magnifyingglass") }
                    ForEach(cities) { c in
                        LabeledContent(c.name, value: c.region)
                            .swipeActions { Button("Remove", role: .destructive) { cities.removeAll { $0 == c } } }
                    }
                } header: { Text("Where to?") } footer: { Text("That's all Trippy needs. It picks places to stay, see and eat with Apple Maps, and you keep or remove them.") }
                Section {
                    Toggle("I know the dates", isOn: $withDates.animation())
                    if withDates {
                        DatePicker("From", selection: $start, displayedComponents: .date)
                        DatePicker("To", selection: $end, in: start..., displayedComponents: .date)
                    }
                }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("New trip").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Start") { create() }.fontWeight(.semibold).disabled(cities.isEmpty) }
                }
            }
            .sheet(isPresented: $searching) { CitySearchSheet { c in if !cities.contains(c) { cities.append(c) } } }
        }
        .interactiveDismissDisabled(busy)
    }

    private func useLocation() {
        locating = true; error = ""
        Task {
            defer { locating = false }
            guard let ll = await LocationService.shared.current() else { error = "Trippy couldn't get your location. Choose a city instead."; return }
            let pm = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: ll.lat, longitude: ll.lon)).first
            let c = AppleMaps.CityResult(name: pm?.locality ?? pm?.name ?? "Here", region: [pm?.administrativeArea, pm?.country].compactMap { $0 }.joined(separator: ", "),
                                         country: (pm?.isoCountryCode ?? "").uppercased(), ll: ll)
            if !cities.contains(where: { $0.name == c.name }) { cities.insert(c, at: 0) }
        }
    }

    private func create() {
        busy = true
        Task {
            do {
                let ref = try await API.createTrip()
                let now = (Date().timeIntervalSince1970 * 1000).rounded()
                let name = cities.count == 1 ? "\(cities[0].name) trip" : cities.prefix(3).map(\.name).joined(separator: ", ")
                var recs = [Record(id: "trip", kind: "trip", data: [
                    "title": .string(name), "start": .string(withDates ? Day.iso(start) : ""), "end": .string(withDates ? Day.iso(end) : ""), "summary": "",
                    "interests": [], "pace": "balanced", "budget": "mid", "notes": "",
                    "countries": .list(Array(NSOrderedSet(array: cities.map(\.country).filter { !$0.isEmpty })).compactMap { $0 as? String }),
                ], ts: now)]
                var ids: [String] = []
                for (i, c) in cities.enumerated() {
                    let id = TripStore.newId("city"); ids.append(id)
                    recs.append(Record(id: id, kind: "city", data: ["name": .string(c.name), "ll": c.ll.json, "country": .string(c.country), "osm": "", "order": .number(Double(i))], ts: now))
                }
                // With dates and one city, the whole stay is known already.
                if withDates, ids.count == 1 {
                    recs.append(Record(id: TripStore.newId("leg"), kind: "leg", data: ["from": .string(Day.iso(start)), "to": .string(Day.iso(end)), "city": .string(ids[0]),
                                                                                       "where": "", "who": [], "approx": false, "order": 0], ts: now))
                }
                // One traveller to start with, so keeps and removals have someone to count for.
                recs.append(Record(id: TripStore.newId("person"), kind: "person", data: ["name": "Me", "diet": "any", "order": 0], ts: now))
                app.registry.add(TripRef(id: ref.id, key: ref.key, title: name))
                app.open(tripId: ref.id)
                app.store?.seed(recs)
                app.tab = .plan
                dismiss()
            } catch {
                self.error = (error as? API.Failure)?.errorDescription ?? "Couldn't start the trip. \(error.localizedDescription)"
            }
            busy = false
        }
    }
}
