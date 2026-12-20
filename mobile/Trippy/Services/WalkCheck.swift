#if DEBUG
import Foundation
import MapKit

/// Test builds only: -TrippyWalkTest "Frankfurt Hbf|Roma Termini" plans a two-hour loop from each
/// start with WalkPlanner and writes the stops to Documents/walkcheck.json, which CI reads to
/// check that a walk from a main station reaches the town's centre and main sights.
@MainActor
enum WalkCheck {
    /// The Ask loop seen on Dec 20: the model alternating "brewery openings" and "brewery events".
    /// Replayed against the tool budget: only the first of each may run, repeats get a nudge,
    /// and after the limit every call is told to answer.
    static func toolLoop() -> JSONValue {
        let b = ToolBudget()
        var ran = 0, repeats = 0, stopped = 0
        for i in 0..<12 {
            let key = "searchplaces|query: brewery \(i % 2 == 0 ? "openings" : "events"), near: frankfurt"
            if let early = b.gate(key) { if early.hasPrefix("No more") { stopped += 1 } else { repeats += 1 } }
            else { ran += 1; b.record(key, "result") }
        }
        return ["ran": .number(Double(ran)), "repeats": .number(Double(repeats)), "stopped": .number(Double(stopped))]
    }

    static func run(_ list: String) async {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? JSONEncoder().encode(toolLoop()).write(to: docs.appendingPathComponent("toolloop.json"))
        var out: [JSONValue] = []
        for (n, name) in list.split(separator: "|").map({ $0.trimmingCharacters(in: .whitespaces) }).enumerated() {
            // Apple limits how many searches an app makes a minute; one walk uses about twenty.
            if n > 0 { try? await Task.sleep(for: .seconds(45)) }
            // "Name@lat,lon" starts exactly there; a bare name is looked up in Apple Maps.
            let parts = name.split(separator: "@").map(String.init)
            var start: LatLon?
            if parts.count == 2 {
                let c = parts[1].split(separator: ",").compactMap { Double($0) }
                if c.count == 2 { start = LatLon(lat: c[0], lon: c[1]) }
            } else {
                let req = MKLocalSearch.Request()
                req.naturalLanguageQuery = name
                req.resultTypes = [.pointOfInterest, .address]
                start = await WalkPlanner.search(req).first.map { LatLon(coordinate: $0.placemark.coordinate) }
            }
            guard let ll = start else { out.append(["start": .string(name), "error": "Apple Maps couldn't find the start"]); continue }
            let label = parts[0]
            do {
                let w = try await WalkPlanner.plan(.init(start: ll, end: nil, minutes: 120))
                out.append(["start": .string(label), "ll": ll.json, "walk": .object(w)])
            } catch {
                out.append(["start": .string(label), "ll": ll.json, "error": .string(error.localizedDescription)])
            }
        }
        // With a trip open, save the first walk to it and show it on the map, as a person would.
        if let store = AppModel.shared.store, let w = out.first?.object?["walk"]?.object {
            let first = out.first?.object?.str("start") ?? "Start"
            let p: JSONObject = ["type": "walk", "walk": .object(w), "from": .string(first), "to": "", "title": .string("\(first) loop"), "date": "", "who": []]
            let id = AskModel.accept(p, store: store)
            if !id.isEmpty { AppModel.shared.showOnMap(walk: id) }
        }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("walkcheck.json")
        try? JSONEncoder().encode(JSONValue.array(out)).write(to: url)
    }
}
#endif
