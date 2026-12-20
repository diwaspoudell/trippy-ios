import Foundation

// Who things are for. Anything with a `who` list (stays, plan items, spots, tasks, ideas) is
// for those people or groups; an empty list means everyone. Same rules as src/people.js.

extension TripStore {
    func resolve(_ who: [String]) -> Set<String> {
        let all = people.map(\.id)
        if who.isEmpty { return Set(all) }
        var out = Set<String>()
        for id in who {
            guard let r = get(id) else { continue }
            if r.kind == "person" { out.insert(id) }
            if r.kind == "group" { for m in r.data.list("members") where get(m) != nil { out.insert(m) } }
        }
        return out
    }

    /// "Everyone", "Ana & Ben", "Ana & Ben + Maya"…
    func whoLabel(_ who: [String]) -> String {
        let set = resolve(who), all = people
        if who.isEmpty || set.count == all.count { return "Everyone" }
        var parts: [String] = [], left = set
        for g in groups where g.members.count > 1 && g.members.allSatisfy({ left.contains($0) }) {
            parts.append(g.name); g.members.forEach { left.remove($0) }
        }
        for p in all where left.contains(p.id) { parts.append(p.name) }
        return parts.isEmpty ? "Nobody" : parts.joined(separator: " + ")
    }

    /// The person or group this phone views the trip as ("" = everyone).
    var viewAs: String {
        get {
            _ = revision
            let v = UserDefaults.standard.string(forKey: "trip-view-as:\(trip.id)") ?? ""
            return !v.isEmpty && get(v) != nil ? v : ""
        }
    }
    func setViewAs(_ id: String) {
        UserDefaults.standard.set(id, forKey: "trip-view-as:\(trip.id)")
        viewAsRevision()
    }

    /// Is an item relevant to the current view? Items for everyone always are.
    func relevant(_ who: [String]) -> Bool {
        let v = viewAs
        if v.isEmpty { return true }
        return !resolve([v]).isDisjoint(with: resolve(who))
    }

    func partyDiets(_ who: [String]) -> Set<String> { Set(resolve(who).map { get($0)?.data.str("diet") ?? "any" }.map { $0.isEmpty ? "any" : $0 }) }

    struct DietFit { var ok: Bool; var unknown: Bool; var label: String }
    /// Does a place to eat work for a party's diets? Untagged means unknown, never a yes.
    func dietFit(_ s: Spot, who: [String]) -> DietFit? {
        guard s.cat == .eat || s.cat == .cafe else { return nil }
        let needs = partyDiets(who)
        let needVegan = needs.contains("vegan"), needVeg = needVegan || needs.contains("vegetarian")
        guard needVeg else { return nil }
        let diet = s.place?.diet ?? [:]
        let yes: (String?) -> Bool = { v in (v ?? "").contains("yes") || (v ?? "").contains("only") }
        let vegan = s.tags.contains("vegan") || yes(diet["vegan"])
        let veg = vegan || yes(diet["vegetarian"])
        if needVegan ? vegan : veg { return DietFit(ok: true, unknown: false, label: "Works for \(whoLabel(who))") }
        if s.tags.contains("dashi") { return DietFit(ok: false, unknown: false, label: "Ask about fish stock (dashi)") }
        if needVegan && diet["vegan"] == "no" { return DietFit(ok: false, unknown: false, label: veg ? "Vegetarian options; not vegan" : "No vegan options") }
        if !needVegan && diet["vegetarian"] == "no" { return DietFit(ok: false, unknown: false, label: "No vegetarian options") }
        if needVegan && veg { return DietFit(ok: false, unknown: true, label: "Vegetarian options; vegan unknown") }
        return DietFit(ok: false, unknown: true, label: needVegan ? "Vegan options unknown" : "Vegetarian options unknown")
    }
}

/// Builds the people and optional pairs for a new trip (names only; same as src/party.js).
struct PartyRow: Identifiable, Hashable { var id = UUID().uuidString; var name = ""; var diet = "any"; var pair = "" }

enum Party {
    static func pairName(_ names: [String]) -> String { names.filter { !$0.isEmpty }.joined(separator: " & ") }
    static func records(_ rows: [PartyRow], ts: Double) -> [Record] {
        let named = rows.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        var byKey: [String: (String, String)] = [:], out: [Record] = []
        for (i, p) in named.enumerated() {
            let id = TripStore.newId("person"), name = p.name.trimmingCharacters(in: .whitespaces)
            byKey[p.id] = (id, name)
            out.append(Record(id: id, kind: "person", data: ["name": .string(name), "diet": .string(p.diet), "order": .number(Double(i))], ts: ts))
        }
        var paired = Set<String>(), order = 0
        for p in named {
            guard let a = byKey[p.id], !p.pair.isEmpty, p.pair != p.id, let b = byKey[p.pair], !paired.contains(a.0), !paired.contains(b.0) else { continue }
            paired.insert(a.0); paired.insert(b.0)
            out.append(Record(id: TripStore.newId("group"), kind: "group", data: ["name": .string(pairName([a.1, b.1])), "members": .list([a.0, b.0]), "pair": true, "order": .number(Double(order))], ts: ts))
            order += 1
        }
        return out
    }
    /// Pairs stay one-to-one: pairing A with B frees their old partners.
    static func setPair(_ rows: [PartyRow], _ a: String, _ b: String) -> [PartyRow] {
        rows.map { p in
            var p = p
            if p.id == a { p.pair = b != a ? b : "" }
            else if !b.isEmpty && p.id == b { p.pair = a }
            else if p.pair == a || (!b.isEmpty && p.pair == b) { p.pair = "" }
            return p
        }
    }
}

// Stay coverage from dates alone (src/stays.js). A stay covers the nights from `from` up to
// the night before `to`, so a checkout on the day of the next check-in is a handover.
enum Stays {
    static func nights(_ days: [String]) -> [String] { Array(days.dropLast()) }
    static func covers(_ l: Leg, _ n: String) -> Bool { n >= l.from && n < l.to }
    static func firstGap(_ nights: [String], _ legs: [Leg]) -> String? { nights.first { n in !legs.contains { covers($0, n) } } }
    static func tripLegs(_ legs: [Leg], _ nights: [String]) -> [Leg] { legs.filter { l in nights.contains { covers(l, $0) } } }
    static func overlap(_ legs: [Leg], _ nights: [String]) -> (a: Leg, b: Leg, night: String)? {
        let s = legs.filter { $0.from < $0.to }.sorted { $0.from != $1.from ? $0.from < $1.from : $0.to < $1.to }
        for i in s.indices { for j in s.indices where j > i {
            let a = s[i], b = s[j]
            guard b.from < a.to else { continue }
            let end = min(a.to, b.to)
            if let n = nights.first(where: { $0 >= b.from && $0 < end }) { return (a, b, n) }
        } }
        return nil
    }
    static func ownGap(_ nights: [String], _ legs: [Leg]) -> String? {
        let t = tripLegs(legs, nights)
        guard let a = t.map(\.from).min(), let z = t.map(\.to).max() else { return nil }
        return firstGap(nights.filter { $0 >= a && $0 < z }, t)
    }
    static func stayGap(_ nights: [String], _ byPerson: [(String, [Leg])]) -> (night: String, ids: [String])? {
        var night: String?
        for (_, legs) in byPerson { if let n = ownGap(nights, legs) { night = n; break } }
        guard let night else { return nil }
        let ids = byPerson.filter { _, legs in
            let t = tripLegs(legs, nights)
            if t.isEmpty || t.contains(where: { covers($0, night) }) { return false }
            return t.contains { $0.from <= night } && t.contains { $0.to > night }
        }.map(\.0)
        return (night, ids)
    }
    /// Defaults for a new stay: the first uncovered night, in the city after the stay before it.
    static func next(_ days: [String], _ legs: [Leg], _ cityIds: [String]) -> (from: String, to: String, city: String)? {
        let n = nights(days)
        guard let gap = firstGap(n, legs) else { return nil }
        let after = n.first { x in x > gap && legs.contains { covers($0, x) } }
        let before = legs.filter { $0.to <= gap }.sorted { $0.to < $1.to }.last
        var city = cityIds.first ?? ""
        if let before {
            if let i = cityIds.firstIndex(of: before.city), i + 1 < cityIds.count { city = cityIds[i + 1] } else if !before.city.isEmpty { city = before.city }
        }
        return (gap, after ?? days.last ?? gap, city)
    }
}
