import SwiftUI
import MapKit

/// The day's places in time order, routed with Apple Maps: walking lines on the map, and each
/// leg's time by foot and by public transport.
struct DayRouteView: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let day: String
    @State private var legs: [RouteLeg] = []

    struct RouteLeg: Identifiable {
        var id: Int
        var from: Spot
        var to: Spot
        var walk: MKRoute?
        var transitMinutes: Int?
    }

    private var stops: [Spot] {
        store.planItems.filter { $0.date == day && store.relevant($0.who) }
            .sorted { Day.timeKey($0.time) < Day.timeKey($1.time) }
            .compactMap { store.spot($0.spot) }.filter { $0.coordinate != nil }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Map {
                    ForEach(Array(stops.enumerated()), id: \.offset) { i, s in
                        Marker("\(i + 1). \(s.name)", systemImage: s.cat.symbol, coordinate: s.coordinate!.coordinate).tint(s.cat.color)
                    }
                    ForEach(legs) { l in if let r = l.walk { MapPolyline(r.polyline).stroke(.blue, lineWidth: 5) } }
                    UserAnnotation()
                }
                .mapControls { MapUserLocationButton(); MapCompass(); MapScaleView() }
                .frame(minHeight: 280)
                List {
                    ForEach(legs) { l in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(l.from.name) → \(l.to.name)").font(.subheadline.weight(.semibold))
                            HStack(spacing: 14) {
                                if let w = l.walk { Label("\(Int((w.expectedTravelTime / 60).rounded())) min", systemImage: "figure.walk") }
                                if let t = l.transitMinutes { Label("\(t) min", systemImage: "tram.fill") }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Button("Walk") { open(l, MKLaunchOptionsDirectionsModeWalking) }
                                Button("Transit") { open(l, MKLaunchOptionsDirectionsModeTransit) }
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    if legs.isEmpty { HStack { Spacer(); ProgressView("Asking Apple Maps for routes…"); Spacer() } }
                }
                .listStyle(.plain)
            }
            .navigationTitle(Day.fmt(day)).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await route() }
        }
    }

    private func open(_ l: RouteLeg, _ mode: String) {
        Task {
            let a = await AppleMaps.mapItem(for: l.from) ?? AppleMaps.pin(l.from.coordinate!, name: l.from.name)
            let b = await AppleMaps.mapItem(for: l.to) ?? AppleMaps.pin(l.to.coordinate!, name: l.to.name)
            MKMapItem.openMaps(with: [a, b], launchOptions: [MKLaunchOptionsDirectionsModeKey: mode])
        }
    }

    private func route() async {
        let s = stops
        guard s.count >= 2 else { return }
        var out: [RouteLeg] = []
        for i in 0..<(s.count - 1) {
            let a = s[i], b = s[i + 1]
            let req = MKDirections.Request()
            req.source = AppleMaps.pin(a.coordinate!, name: a.name)
            req.destination = AppleMaps.pin(b.coordinate!, name: b.name)
            req.transportType = .walking
            let walk = try? await MKDirections(request: req).calculate().routes.first
            req.transportType = .transit
            let eta = try? await MKDirections(request: req).calculateETA()
            out.append(RouteLeg(id: i, from: a, to: b, walk: walk, transitMinutes: eta.map { Int(($0.expectedTravelTime / 60).rounded()) }))
            legs = out
        }
    }
}
