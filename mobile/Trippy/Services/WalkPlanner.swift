import Foundation
import MapKit
import CoreLocation

/// Plans a walk on the phone with Apple Maps: which sights are within reach, in what order,
/// and the walking route between them. It feeds the photo walk and the planner's walking tours.
///
/// Apple Maps has no photo counts, ratings or "most visited" numbers for apps, so a spot's
/// weight comes from what Apple does give: its category (landmark, castle, monument, museum,
/// park), how many different sightseeing searches return it, how high it ranks in them, and
/// what the group saved or loved. Starting at a station or a hotel, the walk also looks around
/// the town's centre and old town, so a walk from a main station reaches the sights people
/// walk to and not only what is next to the tracks.
enum WalkPlanner {
    struct Options: Sendable {
        var start: LatLon
        var end: LatLon?            // nil: back to the start
        var minutes: Int
        var easy = false            // longer stops
        var saved: [Saved] = []     // places the group saved (bonus) and turned down (avoid)
        var avoid: [LatLon] = []
    }
    struct Saved: Sendable { var name: String; var ll: LatLon; var bonus: Double }

    struct Candidate: Sendable {
        var name: String
        var ll: LatLon
        var kind: String
        var area: String
        var score: Double
        var hits: Int
        var saved: String
        var apple: String
        var famous = 99                 // best place in a "tourist attractions"/"historic sites" search
        var queries: Set<String> = []   // the different searches that returned it
    }

    /// Steps it reports while it works, for the job card.
    typealias Report = @Sendable (String, String) async -> Void

    static let walkKmh = 4.5
    static let detour = 1.3

    // MARK: Plan

    static func plan(_ o: Options, report: Report? = nil) async throws -> JSONObject {
        let dwell = o.easy ? 15 : 7
        let budget = Double(o.minutes)
        let walkKm = budget * (o.easy ? 0.55 : 0.68) / 60 * walkKmh
        let direct = o.end.map { o.start.metres(to: $0) / 1000 } ?? 0
        let reach = o.end == nil ? min(6, max(0.9, walkKm * 0.42)) : min(8, max(1.2, direct / 2 + walkKm * 0.35))

        await report?("Find the town centre with Apple Maps", "")
        let anchors = await anchors(o.start, end: o.end, reach: reach)
        await report?("", anchors.map(\.1).joined(separator: ", "))

        await report?("Search Apple Maps for sights within reach", "")
        var pool = await candidates(anchors: anchors, reach: reach, o: o)
        await report?("", "\(pool.count) places within \(String(format: "%.1f", reach)) km")
        if pool.isEmpty { throw WalkError.nothingNearby }

        await report?("Pick the stops that fit your time", "")
        var route = choose(pool: &pool, o: o, dwell: dwell, budget: budget)
        await report?("", route.isEmpty ? "No stop fits" : route.prefix(4).map(\.name).joined(separator: ", ") + (route.count > 4 ? "…" : ""))

        await report?("Route it on foot with Apple Maps", "")
        var legs = await walkLegs([o.start] + route.map(\.ll) + [o.end ?? o.start])
        // Real paths are longer than straight lines: drop the weakest stop until it fits.
        while route.count > 1, total(legs, stops: route.count, dwell: dwell) > budget * 1.03 {
            if let worst = route.indices.min(by: { route[$0].score < route[$1].score }) { route.remove(at: worst) }
            legs = await walkLegs([o.start] + route.map(\.ll) + [o.end ?? o.start])
        }
        let routed = legs.allSatisfy(\.routed)
        await report?("", routed ? "\(fmtMin(Int(total(legs, stops: route.count, dwell: dwell).rounded()))) in all" : "Times are estimates")

        var rec = record(o: o, route: route, legs: legs, dwell: dwell, reach: reach, pool: pool.count, direct: direct, routed: routed)
        #if DEBUG
        rec["debug"] = .list(debugLog + pool.prefix(15).map { "pool \($0.name) score \(String(format: "%.1f", $0.score)) famous \($0.famous) searches \($0.queries.count) \(Int($0.ll.metres(to: o.start))) m" })
        #endif
        return rec
    }

    enum WalkError: LocalizedError {
        case nothingNearby
        var errorDescription: String? { "Apple Maps found no sights within reach of that start. Try a longer walk or another start." }
    }

    // MARK: Apple Maps calls

    /// One Apple Maps search, waiting and trying again when Apple asks the app to slow down.
    static func search(_ req: MKLocalSearch.Request) async -> [MKMapItem] {
        for attempt in 0..<3 {
            do { return try await MKLocalSearch(request: req).start().mapItems }
            catch let e as MKError where e.code == .loadingThrottled { try? await Task.sleep(for: .seconds(6 * (attempt + 1))) }
            catch { return [] }
        }
        return []
    }
    static func search(_ req: MKLocalPointsOfInterestRequest) async -> [MKMapItem] {
        for attempt in 0..<3 {
            do { return try await MKLocalSearch(request: req).start().mapItems }
            catch let e as MKError where e.code == .loadingThrottled { try? await Task.sleep(for: .seconds(6 * (attempt + 1))) }
            catch { return [] }
        }
        return []
    }

    // MARK: Where to look

    /// The start, the end, and the town's centre and old town when they are within reach.
    static func anchors(_ start: LatLon, end: LatLon?, reach: Double) async -> [(LatLon, String)] {
        var out: [(LatLon, String)] = [(start, "the start")]
        if let end { out.append((end, "the end")) }
        guard let pm = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: start.lat, longitude: start.lon)).first,
              let town = pm.locality else { return out }
        let country = pm.country ?? ""
        for (q, label) in [("\(town), \(country)", "\(town) centre"), ("Altstadt \(town)", "old town"), ("old town, \(town)", "old town"), ("historic centre, \(town)", "old town")] {
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = q
            req.region = MKCoordinateRegion(center: start.coordinate, latitudinalMeters: 30000, longitudinalMeters: 30000)
            req.resultTypes = label == "old town" ? [.address, .pointOfInterest] : .address
            guard let item = await search(req).first else { continue }
            let ll = LatLon(coordinate: item.placemark.coordinate)
            // Only a place that belongs to this town, within reach, and not on top of another anchor.
            guard item.placemark.locality == nil || item.placemark.locality == town else { continue }
            guard ll.metres(to: start) <= reach * 1000 * 1.1 || (end.map { ll.metres(to: $0) <= reach * 1000 } ?? false) else { continue }
            guard !out.contains(where: { $0.0.metres(to: ll) < 500 }) else { continue }
            out.append((ll, label))
            if label == "old town" { break }
        }
        return out
    }

    /// What people go out to see, with how much weight each search carries. Apple ranks the
    /// results of a search by how well known a place is, so a high place in "tourist
    /// attractions" or "historic sites" counts for a lot.
    static let searches: [(String, Double)] = [
        ("tourist attractions", 4), ("historic sites", 3.5), ("landmarks", 3), ("old town", 3.5), ("cathedral", 3),
        ("viewpoint", 3), ("square", 2), ("museum", 2), ("park", 1.5),
    ]
    /// Searches run around the town centre and old town too (fewer, to stay within Apple's limits).
    static let centreSearches: Set<String> = ["tourist attractions", "historic sites", "landmarks", "old town"]
    static let famous: Set<String> = ["tourist attractions", "historic sites"]

    #if DEBUG
    nonisolated(unsafe) static var debugLog: [String] = []
    #endif

    static func candidates(anchors: [(LatLon, String)], reach: Double, o: Options) async -> [Candidate] {
        var found: [Candidate] = []
        #if DEBUG
        debugLog = ["anchors: " + anchors.map { "\($0.1) \(Int($0.0.metres(to: o.start))) m" }.joined(separator: ", ")]
        #endif
        for (n, (ll, _)) in anchors.enumerated() {
            let r = n == 0 ? reach * 1000 : min(reach * 1000, 1300)
            if n == 0 {
                // Apple's own sightseeing categories around the start.
                let req = MKLocalPointsOfInterestRequest(center: ll.coordinate, radius: r)
                req.pointOfInterestFilter = MKPointOfInterestFilter(including: sightCategories)
                for it in await search(req) { found.append(candidate(it, weight: categoryWeight(it.pointOfInterestCategory), rank: 99, query: "category")) }
            }
            for (q, w) in searches where n == 0 || centreSearches.contains(q) {
                let s = MKLocalSearch.Request()
                s.naturalLanguageQuery = q
                s.region = MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: r * 2, longitudinalMeters: r * 2)
                s.resultTypes = .pointOfInterest
                s.pointOfInterestFilter = MKPointOfInterestFilter(excluding: notSights)
                let items = await search(s)
                #if DEBUG
                debugLog.append("\(n) \(q): " + items.prefix(8).compactMap(\.name).joined(separator: " | "))
                #endif
                for (i, it) in items.prefix(15).enumerated() where !isStreet(it) {
                    // Apple's "well known" order counts around the start and the town centre; around
                    // a looser anchor (an "old town" match) it only counts as one more search.
                    found.append(candidate(it, weight: max(w, categoryWeight(it.pointOfInterestCategory)), rank: n <= 1 ? i : 99, query: n <= 1 ? q : q + " \(n)"))
                }
            }
        }
        for s in o.saved { found.append(Candidate(name: s.name, ll: s.ll, kind: "saved", area: "", score: 4 + s.bonus * 2, hits: 1, saved: s.name, apple: "", queries: ["saved"])) }

        // Keep sights within walking reach that the group didn't turn down.
        let fits: (LatLon) -> Bool = { ll in
            if let end = o.end { return (o.start.metres(to: ll) + ll.metres(to: end)) / 1000 <= reach * 2 + 0.3 }
            return o.start.metres(to: ll) / 1000 <= reach
        }
        var merged: [Candidate] = []
        for c in found where fits(c.ll) && !o.avoid.contains(where: { $0.metres(to: c.ll) < 60 }) {
            if c.ll.metres(to: o.start) < 120 { continue }   // the start itself (the station, the hotel)
            // The same place from another search: same name nearby, or practically the same spot.
            if let i = merged.firstIndex(where: { ($0.name == c.name && $0.ll.metres(to: c.ll) < 400) || $0.ll.metres(to: c.ll) < 25 }) {
                var keep = merged[i].famous <= c.famous ? merged[i] : c
                keep.score = max(merged[i].score, c.score)
                keep.famous = min(merged[i].famous, c.famous)
                keep.queries = merged[i].queries.union(c.queries)
                keep.hits = merged[i].hits + c.hits
                if keep.saved.isEmpty { keep.saved = merged[i].saved.isEmpty ? c.saved : merged[i].saved }
                if keep.apple.isEmpty { keep.apple = merged[i].apple.isEmpty ? c.apple : merged[i].apple }
                merged[i] = keep
            } else { merged.append(c) }
        }
        // Apple's own order in "tourist attractions" and "historic sites" says how well known a
        // place is, so that counts most; being returned by several different searches counts too.
        return merged.map { c in
            var c = c
            c.score += c.famous < 3 ? 8 : c.famous < 8 ? 6 : c.famous < 15 ? 3 : 0
            c.score += min(4, Double(max(0, c.queries.count - 1)))
            return c
        }.sorted { $0.score > $1.score }
    }

    static func candidate(_ it: MKMapItem, weight: Double, rank: Int, query: String) -> Candidate {
        var apple = ""
        if #available(iOS 18.0, *) { apple = it.identifier?.rawValue ?? "" }
        let kind = it.pointOfInterestCategory.map(AppleMaps.kindLabel) ?? "Sight"
        return Candidate(name: it.name ?? "Place", ll: LatLon(coordinate: it.placemark.coordinate), kind: kind,
                         area: it.placemark.subLocality ?? "", score: weight + (rank < 3 ? 1 : 0), hits: 1, saved: "", apple: apple,
                         famous: famous.contains(query) ? rank : 99, queries: [query])
    }

    /// A street or an address that a search returned as a place: not somewhere to stop.
    static func isStreet(_ it: MKMapItem) -> Bool {
        let name = (it.name ?? "").lowercased(), pm = it.placemark
        if let t = pm.thoroughfare?.lowercased(), !t.isEmpty, name == t || name.hasPrefix(t + " ") && name.dropFirst(t.count).trimmingCharacters(in: .whitespaces).first?.isNumber == true { return true }
        return name.last?.isNumber == true && name.contains(where: \.isLetter) && (pm.subThoroughfare.map { name.contains($0.lowercased()) } ?? false)
    }

    static var sightCategories: [MKPointOfInterestCategory] {
        var c: [MKPointOfInterestCategory] = [.museum, .park, .nationalPark, .theater, .library, .university, .marina, .beach, .zoo, .aquarium]
        if #available(iOS 18.0, *) { c += [.landmark, .castle, .fortress, .nationalMonument, .planetarium] }
        return c
    }
    static var notSights: [MKPointOfInterestCategory] {
        [.restaurant, .cafe, .bakery, .brewery, .winery, .nightlife, .hotel, .store, .foodMarket, .pharmacy, .hospital, .gasStation, .evCharger,
         .parking, .publicTransport, .airport, .carRental, .atm, .bank, .police, .postOffice, .restroom, .laundry, .fitnessCenter, .school]
    }
    static func categoryWeight(_ c: MKPointOfInterestCategory?) -> Double {
        guard let c else { return 2 }
        if #available(iOS 18.0, *), [.castle, .fortress, .nationalMonument].contains(c) { return 4 }
        if #available(iOS 18.0, *), c == .landmark { return 2.5 }
        switch c {
        case .museum: return 3
        case .park, .nationalPark, .marina, .beach: return 2.5
        case .theater, .library, .university, .zoo, .aquarium: return 2
        default: return 1.5
        }
    }

    // MARK: Choosing stops

    static func minutes(_ a: LatLon, _ b: LatLon) -> Double { a.metres(to: b) / 1000 * detour / walkKmh * 60 }

    /// Greedy insertion: keep adding the stop that gives the most for the extra time it costs,
    /// in the best place along the walk, while the whole walk fits the time.
    static func choose(pool: inout [Candidate], o: Options, dwell: Int, budget: Double) -> [Candidate] {
        let end = o.end ?? o.start
        var route: [Candidate] = []
        func cost(_ r: [Candidate]) -> Double {
            let pts = [o.start] + r.map(\.ll) + [end]
            return zip(pts, pts.dropFirst()).reduce(0) { $0 + minutes($1.0, $1.1) } + Double(r.count * dwell)
        }
        var left = Array(pool.prefix(80))
        // The best-known sights go in first, each where it costs least, as long as the walk fits;
        // only then is the time left filled with what gives most for the minutes it costs.
        let top = left.prefix(6).filter { $0.score >= (left.first?.score ?? 0) * 0.6 }
        for c in top {
            var best: (Int, Double)?
            for pos in 0...route.count {
                var r = route; r.insert(c, at: pos)
                let nc = cost(r)
                if nc <= budget * 0.95, best == nil || nc < best!.1 { best = (pos, nc) }
            }
            if let b = best { route.insert(c, at: b.0); left.removeAll { $0.name == c.name && $0.ll == c.ll } }
        }
        while route.count < 12 {
            var best: (Int, Int, Double, Double)?   // candidate, position, ratio, new cost
            let base = cost(route)
            for (ci, c) in left.enumerated() {
                for pos in 0...route.count {
                    var r = route; r.insert(c, at: pos)
                    let nc = cost(r)
                    guard nc <= budget * 0.95 else { continue }
                    let ratio = c.score / max(1, nc - base)
                    if best == nil || ratio > best!.2 { best = (ci, pos, ratio, nc) }
                }
            }
            guard let b = best else { break }
            route.insert(left[b.0], at: b.1)
            left.remove(at: b.0)
        }
        return route
    }

    // MARK: Routing

    struct Leg: Sendable { var minutes: Double; var km: Double; var line: [LatLon]; var routed: Bool }

    static func walkLegs(_ pts: [LatLon]) async -> [Leg] {
        var legs: [Leg] = []
        for (a, b) in zip(pts, pts.dropFirst()) {
            if a.metres(to: b) < 15 { legs.append(Leg(minutes: 0, km: 0, line: [a, b], routed: true)); continue }
            let req = MKDirections.Request()
            req.source = MKMapItem(placemark: MKPlacemark(coordinate: a.coordinate))
            req.destination = MKMapItem(placemark: MKPlacemark(coordinate: b.coordinate))
            req.transportType = .walking
            if let r = try? await MKDirections(request: req).calculate().routes.first {
                let n = r.polyline.pointCount
                var coords = [CLLocationCoordinate2D](repeating: .init(), count: n)
                r.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: n))
                legs.append(Leg(minutes: r.expectedTravelTime / 60, km: r.distance / 1000, line: coords.map(LatLon.init(coordinate:)), routed: true))
            } else {
                legs.append(Leg(minutes: minutes(a, b), km: a.metres(to: b) / 1000 * detour, line: [a, b], routed: false))
            }
        }
        return legs
    }

    static func total(_ legs: [Leg], stops: Int, dwell: Int) -> Double { legs.reduce(0) { $0 + $1.minutes } + Double(stops * dwell) }

    // MARK: Record

    /// The same shape as the web app's photo walk, so a walk saved on the phone opens on the web.
    static func record(o: Options, route: [Candidate], legs: [Leg], dwell: Int, reach: Double, pool: Int, direct: Double, routed: Bool) -> JSONObject {
        var t = 0.0
        var stops: [JSONValue] = []
        for (i, c) in route.enumerated() {
            t += legs[i].minutes
            var s: JSONObject = ["name": .string(c.name), "ll": c.ll.json, "arrive": .number(t.rounded()), "photos": 0,
                                 "desc": .string([c.saved.isEmpty ? c.kind : "Saved by your group", c.area].filter { !$0.isEmpty }.joined(separator: " · ")),
                                 "saved": .string(c.saved.isEmpty ? "" : c.saved), "top": .bool(i < 3)]
            if !c.apple.isEmpty { s["apple"] = .string(c.apple) }
            stops.append(.object(s))
            t += Double(dwell)
        }
        let walkMin = legs.reduce(0) { $0 + $1.minutes }
        var line: [JSONValue] = []
        for l in legs { for p in l.line where line.last?.latLon != p { line.append(p.json) } }
        let end = o.end ?? o.start
        return [
            "source": "apple", "loop": .bool(o.end == nil), "budget": .number(Double(o.minutes)), "pace": .string(o.easy ? "easy" : "quick"), "dwell": .number(Double(dwell)),
            "km": .number((legs.reduce(0) { $0 + $1.km } * 10).rounded() / 10),
            "minutes": ["walk": .number(walkMin.rounded()), "stops": .number(Double(route.count * dwell)), "total": .number((walkMin + Double(route.count * dwell)).rounded())],
            "direct": ["minutes": .number(o.end == nil ? 0 : (direct * detour / walkKmh * 60).rounded())],
            "topCount": 0, "topOnRoute": 0, "routed": .bool(routed), "line": .array(line), "stops": .array(stops),
            "start": o.start.json, "end": end.json, "pool": .number(Double(pool)), "reachKm": .number((reach * 10).rounded() / 10),
            "at": .string(ISO8601DateFormatter().string(from: Date())),
        ]
    }
}
