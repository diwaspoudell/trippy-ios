import Foundation
import MapKit
import Observation

/// Autopilot: from one place (a trip city or where you are) Trippy picks stays, sights and food
/// with Apple Maps and ranks them for the people on the trip. What they keep becomes a saved
/// place (or the stay for that city); what they remove, and why, changes the next picks.
///
/// Nothing here is tied to a city. Every pick comes from Apple Maps around the centre it is
/// given; the ranking uses Apple's own order of well-known places, the trip's diets and budget,
/// and the reasons given for removals.
enum Shelf: String, CaseIterable, Codable, Identifiable {
    case stay, see, eat
    var id: String { rawValue }
    var title: String { switch self { case .stay: "Places to stay"; case .see: "Things to see"; case .eat: "Places to eat" } }
    var short: String { switch self { case .stay: "Stay"; case .see: "See"; case .eat: "Eat" } }
    var symbol: String { switch self { case .stay: "bed.double.fill"; case .see: "building.columns.fill"; case .eat: "fork.knife" } }
}

/// Why something was removed. Each one changes the next picks in a way Apple Maps data allows.
enum RemoveReason: String, CaseIterable, Identifiable {
    case pricey, style, far, been, touristy, diet
    var id: String { rawValue }
    var label: String {
        switch self {
        case .pricey: "Too pricey"; case .style: "Not my kind of place"; case .far: "Too far"
        case .been: "Been there"; case .touristy: "Too touristy"; case .diet: "Doesn't fit our diet"
        }
    }
    static func options(for s: Shelf) -> [RemoveReason] {
        switch s { case .stay: [.pricey, .style, .far, .been]; case .see: [.style, .touristy, .far, .been]; case .eat: [.pricey, .style, .diet, .far, .been] }
    }
}

struct Pick: Identifiable, Codable, Hashable {
    var id: String            // Apple's id, else name and position
    var shelf: Shelf
    var name: String
    var ll: LatLon
    var kind: String          // Apple's category in words
    var area: String
    var why: String           // one line on why it was picked
    var place: JSONObject     // what gets saved when kept (same fields as the web app's places)
    var score: Double
    static func == (a: Pick, b: Pick) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

@MainActor
@Observable
final class Curator {
    private(set) var picks: [Shelf: [Pick]] = [:]
    /// Every candidate found, best first (the itinerary draws on more than a shelf shows).
    private(set) var pool: [Shelf: [Pick]] = [:]
    private(set) var working: Set<Shelf> = []
    /// What the agent team is doing on a shelf right now ("Food expert is choosing").
    private(set) var stage: [Shelf: String] = [:]
    /// Shelves the agent team picked (the rest are ranked by rules).
    private(set) var byTeam: Set<Shelf> = []
    private(set) var centreName = ""
    private(set) var updated: Date?
    var error = ""

    private let tripId: String
    private var centre: LatLon?
    init(tripId: String) { self.tripId = tripId; load() }

    // MARK: Where to curate

    /// The city the trip is in today, else the next one, else the first; else where you are.
    static func focus(_ s: TripStore) -> (LatLon, String)? {
        let today = Day.today
        let legs = s.legs.filter { s.relevant($0.who) }.sorted { $0.from < $1.from }
        let leg = legs.first { today >= $0.from && today <= $0.to } ?? legs.first { $0.to >= today } ?? legs.first
        if let c = leg.flatMap({ s.cityOf($0.city) }) ?? s.cities.first, let ll = c.ll { return (ll, c.name) }
        if let ll = LocationService.shared.last { return (ll, "Near you") }
        return nil
    }

    // MARK: Curate

    func refresh(_ s: TripStore, force: Bool = false) async {
        guard let (c, name) = Curator.focus(s) else { error = "Add a city to the trip, or allow your location, and Trippy will pick places for you."; return }
        if !force, let centre, centre.metres(to: c) < 500, !picks.isEmpty { return }
        centre = c; centreName = name; error = ""
        for shelf in Shelf.allCases { await curate(shelf, s) }
        updated = Date(); save()
    }

    func curate(_ shelf: Shelf, _ s: TripStore) async {
        guard let c = centre else { return }
        working.insert(shelf); defer { working.remove(shelf) }
        let prefs = Prefs(s, shelf: shelf)
        // The town's centre and old town, so picks land where people walk, not by the station.
        let anchors = await WalkPlanner.anchors(c, end: nil, reach: 3)
        let core = anchors.dropFirst().first?.0 ?? c
        var out: [Pick]
        switch shelf {
        case .see:
            let taste = s.walkTaste()
            let o = WalkPlanner.Options(start: core, end: nil, minutes: 240, saved: [], avoid: taste.1)
            let cands = await WalkPlanner.candidates(anchors: anchors.isEmpty ? [(c, "")] : anchors, reach: 2.5 * prefs.reach, o: o)
            out = cands.prefix(30).map { x in
                Pick(id: x.apple.isEmpty ? "\(x.name)@\(x.ll.lat),\(x.ll.lon)" : x.apple, shelf: .see, name: x.name, ll: x.ll, kind: x.kind, area: x.area,
                     why: x.famous < 8 ? "One of the best known here" : x.queries.count > 2 ? "Comes up in many searches" : x.kind,
                     place: ["src": "apple", "name": .string(x.name), "ll": x.ll.json, "apple": .string(x.apple), "kind": .string(x.kind.lowercased())],
                     score: x.score - (prefs.touristy ? (x.famous < 8 ? 5 : 0) : 0))
            }
        case .stay:
            var queries = ["hotel", "boutique hotel"]
            if prefs.cheap || s.tripInfo?.budget == "low" { queries = ["hostel", "budget hotel", "guesthouse"] }
            else if s.tripInfo?.budget == "high" { queries = ["luxury hotel", "boutique hotel"] }
            out = await search(queries, around: core, km: 1.6 * prefs.reach, include: [.hotel], shelf: .stay) { _, _ in "Central for walking" }
        case .eat:
            let diets = s.partyDiets([])
            var queries = ["restaurant", "local food", "cafe"]
            if diets.contains("vegan") { queries.insert("vegan restaurant", at: 0) } else if diets.contains("vegetarian") || prefs.diet { queries.insert("vegetarian restaurant", at: 0) }
            if prefs.cheap || s.tripInfo?.budget == "low" { queries.append("street food") }
            out = await search(queries, around: core, km: 1.5 * prefs.reach, include: [.restaurant, .cafe, .bakery, .foodMarket], shelf: .eat) { q, _ in
                q.contains("vegan") ? "Vegan" : q.contains("vegetarian") ? "Vegetarian" : q == "street food" ? "Cheap and quick" : q == "cafe" ? "Café" : "Well liked nearby"
            }
        }
        // Gone: removed, already saved, or the same kind as things removed as "not my kind".
        let removed = Set(s.list("taste").filter { $0.data.num("v") == -1 }.map { $0.data.str("t") })
        let saved = Set(s.spots.compactMap { $0.place?.apple }.filter { !$0.isEmpty }) .union(s.spots.map(\.name))
        out = out.filter { !removed.contains("apple:" + $0.id) && !removed.contains($0.id) && !saved.contains($0.id) && !saved.contains($0.name) }
        for i in out.indices {
            let k = out[i].kind.lowercased()
            out[i].score -= 3 * Double(prefs.styleOff[k, default: 0]) + 1.5 * Double(TasteNotes.count(shelf, "style", k))
            out[i].score += 0.8 * Double(min(4, TasteNotes.count(shelf, "keep", k)))
        }
        out.sort { $0.score > $1.score }
        pool[shelf] = out
        let limit = shelf == .stay ? 6 : 10
        // The agent team (Apple's on-device model) picks and explains; rules order them otherwise.
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), let team = await AgentTeam.curate(shelf, candidates: out, brief: TripBrief(s, place: centreName), report: { self.stage[shelf] = $0 }) {
            stage[shelf] = nil
            picks[shelf] = Array(team.prefix(limit)); byTeam.insert(shelf)
            return
        }
        #endif
        stage[shelf] = nil; byTeam.remove(shelf)
        picks[shelf] = Array(out.prefix(limit))
    }

    private func search(_ queries: [String], around c: LatLon, km: Double, include: [MKPointOfInterestCategory], shelf: Shelf, why: (String, Int) -> String) async -> [Pick] {
        var found: [String: Pick] = [:]
        for q in queries {
            let r = MKLocalSearch.Request()
            r.naturalLanguageQuery = q
            r.region = MKCoordinateRegion(center: c.coordinate, latitudinalMeters: km * 2000, longitudinalMeters: km * 2000)
            r.resultTypes = .pointOfInterest
            r.pointOfInterestFilter = MKPointOfInterestFilter(including: include)
            for (i, it) in await WalkPlanner.search(r).prefix(15).enumerated() {
                let ll = LatLon(coordinate: it.placemark.coordinate)
                guard ll.metres(to: c) <= km * 1000 else { continue }
                var place = AppleMaps.placeJSON(it)
                let id = place.str("apple").isEmpty ? "\(it.name ?? "")@\(ll.lat),\(ll.lon)" : place.str("apple")
                place["src"] = "apple"
                // Apple orders results by how well a place fits and how well known it is.
                let score = 10 - Double(i) * 0.6 - ll.metres(to: c) / 1000
                if var have = found[id] { have.score += 2; found[id] = have; continue }
                found[id] = Pick(id: id, shelf: shelf, name: it.name ?? "Place", ll: ll, kind: it.pointOfInterestCategory.map(AppleMaps.kindLabel) ?? shelf.short,
                                 area: it.placemark.subLocality ?? "", why: why(q, i), place: place, score: score)
            }
        }
        return Array(found.values)
    }

    // MARK: Keep and remove

    /// Keep: a sight or food place becomes a saved place; a hotel becomes the stay for that city.
    func keep(_ p: Pick, _ s: TripStore) -> String {
        picks[p.shelf]?.removeAll { $0.id == p.id }; save()
        TasteNotes.kept(p)
        if p.shelf == .stay, let leg = s.legs.first(where: { s.cityOf($0.city)?.ll.map { $0.metres(to: p.ll) < 30000 } ?? false }), leg.where_.isEmpty {
            s.update(leg.id, ["where": .string(p.name)])
            return leg.id
        }
        // No stay in that city yet: this hotel becomes one, on the trip's dates or from tonight.
        if p.shelf == .stay, let city = s.cities.min(by: { ($0.ll?.metres(to: p.ll) ?? .infinity) < ($1.ll?.metres(to: p.ll) ?? .infinity) }),
           (city.ll?.metres(to: p.ll) ?? .infinity) < 30000, !s.legs.contains(where: { $0.city == city.id }) {
            let T = s.tripInfo
            let from = T.flatMap { Day.ok($0.start) ? $0.start : nil } ?? Day.today
            let to = T.flatMap { Day.ok($0.end) && $0.end > from ? $0.end : nil } ?? Day.add(from, 1)
            return AskModel.accept(["type": "stay", "city": .string(city.id), "from": .string(from), "to": .string(to), "where": .string(p.name), "who": []], store: s)
        }
        let cat = p.shelf == .eat ? (p.kind.lowercased().contains("caf") ? "cafe" : "eat") : "see"
        return AskModel.accept(["type": "spot", "name": .string(p.name), "note": .string(p.shelf == .stay ? "Place to stay" : p.why), "cat": .string(cat),
                                "ll": p.ll.json, "place": .object(p.place), "who": .list(s.viewAs.isEmpty ? [] : [s.viewAs])], store: s)
    }

    /// Remove, with an optional reason that the next picks take into account.
    func remove(_ p: Pick, why: RemoveReason?, _ s: TripStore) {
        picks[p.shelf]?.removeAll { $0.id == p.id }; pool[p.shelf]?.removeAll { $0.id == p.id }; save()
        TasteNotes.removed(p, why)
        let ps = s.raters ?? s.people.map(\.id)
        let key = p.place.str("apple").isEmpty ? p.id : "apple:" + p.place.str("apple")
        let x = TasteTarget(t: key, name: p.name, cat: p.shelf == .eat ? "eat" : "see", cuisine: "", hood: "", osm: "")
        if !ps.isEmpty {
            s.rate(x, -1, people: ps)
            for person in ps { s.update(s.tasteId(person, key), ["why": .string(why?.rawValue ?? ""), "shelf": .string(p.shelf.rawValue), "kind": .string(p.kind.lowercased())]) }
        } else {
            // Nobody named yet: keep the removal on the trip so it still counts.
            s.put("taste:trip:\(key)".prefix(120).description, kind: "taste", data: ["p": "", "t": .string(key), "v": -1, "name": .string(p.name), "why": .string(why?.rawValue ?? ""),
                                                                                 "shelf": .string(p.shelf.rawValue), "kind": .string(p.kind.lowercased())])
        }
        if why != nil, why != .been { Task { await curate(p.shelf, s); save() } }
    }

    // MARK: What removals taught

    struct Prefs {
        var cheap = false, touristy = false, diet = false
        var reach = 1.0
        var styleOff: [String: Int] = [:]
        @MainActor init(_ s: TripStore, shelf: Shelf) {
            // What this person showed on earlier trips counts too.
            cheap = TasteNotes.count(shelf, "pricey") >= 2
            touristy = TasteNotes.count(shelf, "touristy") >= 2
            for r in s.list("taste") where r.data.num("v") == -1 && r.data.str("shelf") == shelf.rawValue {
                switch RemoveReason(rawValue: r.data.str("why")) {
                case .pricey: cheap = true
                case .touristy: touristy = true
                case .diet: diet = true
                case .far: reach = max(0.5, reach - 0.15)
                case .style: styleOff[r.data.str("kind"), default: 0] += 1
                default: break
                }
            }
        }
    }

    // MARK: Kept on this phone between launches

    private var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("picks-\(tripId.isEmpty ? "shared" : tripId).json")
    }
    private struct Saved: Codable { var picks: [Shelf: [Pick]]; var pool: [Shelf: [Pick]]?; var centre: LatLon?; var name: String; var at: Date? }
    private func save() { try? JSONEncoder().encode(Saved(picks: picks, pool: pool, centre: centre, name: centreName, at: updated)).write(to: url) }
    private func load() {
        guard let d = try? Data(contentsOf: url), let x = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        picks = x.picks; pool = x.pool ?? x.picks; centre = x.centre; centreName = x.name; updated = x.at
    }
}
