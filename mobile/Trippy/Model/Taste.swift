import Foundation

/// Loved it / Not for me, per person and place (shared `taste` records, same ids as the web app,
/// so the planners on every phone see them).
struct TasteTarget { var t: String; var name: String; var cat: String; var cuisine: String; var hood: String; var osm: String }

extension TripStore {
    func tasteId(_ person: String, _ target: String) -> String { String("taste:\(person):\(target)".prefix(120)) }

    func tasteTarget(spot id: String) -> TasteTarget? {
        guard let s = spot(id) else { return nil }
        return TasteTarget(t: id, name: s.name, cat: s.cat.rawValue, cuisine: s.place?.cuisine ?? "", hood: s.hood, osm: s.place?.osm ?? "")
    }
    /// A proposed place that isn't saved yet is rated by its OpenStreetMap or Apple id.
    func tasteTarget(place: JSONObject, cat: String, hood: String) -> TasteTarget? {
        let key = place.str("osm").isEmpty ? (place.str("apple").isEmpty ? "" : "apple:" + place.str("apple")) : place.str("osm")
        if key.isEmpty { return nil }
        if let saved = spots.first(where: { (!place.str("osm").isEmpty && $0.place?.osm == place.str("osm")) || (!place.str("apple").isEmpty && $0.place?.apple == place.str("apple")) }) {
            return tasteTarget(spot: saved.id)
        }
        return TasteTarget(t: key, name: place.str("name"), cat: cat, cuisine: place.str("cuisine"), hood: hood, osm: place.str("osm"))
    }

    /// Who is rating: the people "viewing as" covers; the only traveller; or nil (ask who).
    var raters: [String]? {
        let v = viewAs
        if !v.isEmpty { return Array(resolve([v])) }
        if people.count == 1 { return [people[0].id] }
        return nil
    }
    private func vOf(_ p: String, _ t: String) -> Double { get(tasteId(p, t))?.data.num("v") ?? 0 }
    /// 1 or -1 when everyone rating agrees, else 0.
    func rating(_ t: String) -> Int {
        guard let ps = raters, !ps.isEmpty else { return 0 }
        let vs = ps.map { vOf($0, t) }
        return vs.allSatisfy { $0 == vs[0] } ? Int(vs[0]) : 0
    }
    func lovedBy(_ t: String) -> [String] { people.filter { vOf($0.id, t) == 1 }.map(\.name) }

    /// Sets (or, tapped again, takes back) a rating for these people. Returns the new value.
    @discardableResult
    func rate(_ x: TasteTarget, _ v: Int, people ps: [String]) -> Int {
        let same = ps.allSatisfy { vOf($0, x.t) == Double(v) }
        let nv = same ? 0 : v
        for p in ps {
            let id = tasteId(p, x.t)
            if nv != 0 {
                put(id, kind: "taste", data: ["p": .string(p), "t": .string(x.t), "v": .number(Double(nv)), "name": .string(x.name), "cat": .string(x.cat),
                                              "cuisine": .string(x.cuisine), "hood": .string(x.hood), "osm": .string(x.osm), "at": .number((Date().timeIntervalSince1970 * 1000).rounded())])
            } else if get(id) != nil { remove(id) }
        }
        return nv
    }
}
