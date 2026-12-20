import Foundation
import MapKit
import Observation

/// Turns the curated picks into days: sights grouped by area so a day doesn't cross town,
/// ordered as a walk, with lunch and dinner near where you'll be. It rebuilds whenever the
/// picks or the traveller's wishes change, so the trip fills itself in.
enum Slot: String, Codable, CaseIterable {
    case morning, lunch, afternoon, dinner
    var label: String { switch self { case .morning: "Morning"; case .lunch: "Lunch"; case .afternoon: "Afternoon"; case .dinner: "Dinner" } }
}

struct Stop: Identifiable, Codable, Hashable {
    var pick: Pick
    var slot: Slot
    var walk: Int?          // minutes on foot from the stop before
    var id: String { pick.id }
}

struct DayPlan: Identifiable, Codable, Hashable {
    var id: String          // the date, or "day1"
    var label: String       // "Mon 21" or "Day 1"
    var stops: [Stop]
}

/// What the traveller asked for in their own words ("slower mornings", "more street food").
struct Wishes: Codable, Equatable {
    var perDay = 4
    var moreFood = false
    var avoid: Set<String> = []     // Apple categories they don't want, like "museum"
    var prefer: Set<String> = []
    var notes: [String] = []

    /// Reads a request in plain words. Returns what changed, or nil when it wasn't understood.
    mutating func apply(_ text: String) -> String? {
        let t = text.lowercased()
        var did: [String] = []
        if ["slow", "relax", "fewer", "less", "lazy", "easy"].contains(where: { t.contains($0) }) { perDay = max(2, perDay - 1); did.append("fewer stops each day") }
        if ["packed", "more stops", "busier", "see more"].contains(where: { t.contains($0) }) { perDay = min(6, perDay + 1); did.append("more stops each day") }
        if ["food", "eat", "snack", "street"].contains(where: { t.contains($0) }), !t.contains("no food") { moreFood = true; did.append("an extra food stop each afternoon") }
        for (word, kind) in [("museum", "museum"), ("church", "church"), ("park", "park"), ("garden", "park"), ("castle", "castle"), ("view", "viewpoint")] where t.contains(word) {
            if ["no ", "skip", "without", "not ", "less "].contains(where: { t.contains($0) }) { avoid.insert(kind); prefer.remove(kind); did.append("no \(kind)s") }
            else if ["more ", "love", "like", "prefer"].contains(where: { t.contains($0) }) { prefer.insert(kind); avoid.remove(kind); did.append("more \(kind)s") }
        }
        if did.isEmpty { return nil }
        notes.append(text)
        return did.joined(separator: ", ")
    }
}

enum ItineraryBuilder {
    static func minutes(_ a: LatLon, _ b: LatLon) -> Int { Int((a.metres(to: b) / 1000 * 1.3 / 4.5 * 60).rounded()) }

    static func build(days: [(String, String)], sights all: [Pick], food: [Pick], wishes w: Wishes) -> [DayPlan] {
        guard !days.isEmpty else { return [] }
        let sights = all.filter { p in !w.avoid.contains(where: { p.kind.lowercased().contains($0) }) }
            .map { p -> Pick in var p = p; if w.prefer.contains(where: { p.kind.lowercased().contains($0) }) { p.score += 4 }; return p }
            .sorted { $0.score > $1.score }
        let want = min(sights.count, days.count * w.perDay)
        var pool = Array(sights.prefix(want))
        // One seed per day, spread out: the best sight, then each time the one farthest from the seeds.
        var seeds: [Pick] = []
        if let first = pool.first { seeds.append(first) }
        while seeds.count < min(days.count, pool.count) {
            let next = pool.filter { p in !seeds.contains(p) }.max { a, b in
                seeds.map { $0.ll.metres(to: a.ll) }.min()! < seeds.map { $0.ll.metres(to: b.ll) }.min()!
            }
            guard let next else { break }
            seeds.append(next)
        }
        var groups: [[Pick]] = seeds.map { [$0] }
        pool.removeAll { seeds.contains($0) }
        for p in pool {
            let order = groups.indices.sorted { p.ll.metres(to: groups[$0][0].ll) < p.ll.metres(to: groups[$1][0].ll) }
            if let g = order.first(where: { groups[$0].count < w.perDay }) { groups[g].append(p) }
        }
        var usedFood = Set<String>()
        func nearestFood(_ ll: LatLon) -> Pick? {
            let f = food.filter { !usedFood.contains($0.id) }.min { $0.ll.metres(to: ll) - $0.score * 40 < $1.ll.metres(to: ll) - $1.score * 40 }
            if let f { usedFood.insert(f.id) }
            return f
        }
        var out: [DayPlan] = []
        for (i, d) in days.enumerated() {
            var g = i < groups.count ? groups[i] : []
            // Order the day as a walk: nearest next from the day's best sight.
            var walk: [Pick] = []
            if !g.isEmpty { walk.append(g.removeFirst()) }
            while !g.isEmpty, let last = walk.last {
                let j = g.indices.min { g[$0].ll.metres(to: last.ll) < g[$1].ll.metres(to: last.ll) }!
                walk.append(g.remove(at: j))
            }
            let half = (walk.count + 1) / 2
            var stops: [Stop] = walk.prefix(half).map { Stop(pick: $0, slot: .morning) }
            if let ll = (walk.prefix(half).last ?? walk.first)?.ll, let f = nearestFood(ll) { stops.append(Stop(pick: f, slot: .lunch)) }
            stops += walk.dropFirst(half).map { Stop(pick: $0, slot: .afternoon) }
            if w.moreFood, let ll = walk.last?.ll, let f = nearestFood(ll) { stops.append(Stop(pick: f, slot: .afternoon)) }
            if let ll = walk.last?.ll ?? stops.last?.pick.ll, let f = nearestFood(ll) { stops.append(Stop(pick: f, slot: .dinner)) }
            for k in stops.indices.dropFirst() { stops[k].walk = minutes(stops[k - 1].pick.ll, stops[k].pick.ll) }
            out.append(DayPlan(id: d.0, label: d.1, stops: stops))
        }
        return out
    }

    /// The trip's days: its dates (up to a week), or three days when it has none yet.
    @MainActor static func days(_ s: TripStore) -> [(String, String)] {
        if let T = s.tripInfo, T.hasDates {
            let all = Day.days(T.start, T.end)
            let from = all.firstIndex { $0 >= Day.today } ?? 0
            return Array(all[from...].prefix(7)).map { ($0, Day.fmt($0, .dateTime.weekday(.abbreviated).day())) }
        }
        return (1...3).map { ("day\($0)", "Day \($0)") }
    }
}

/// Look Around imagery for a stop: Apple's own street-level view, as a picture.
@MainActor
enum StopImages {
    private static var cache: [String: UIImage] = [:]
    private static var missing: Set<String> = []
    static func image(for p: Pick) async -> UIImage? {
        if let i = cache[p.id] { return i }
        if missing.contains(p.id) { return nil }
        guard let scene = try? await MKLookAroundSceneRequest(coordinate: p.ll.coordinate).scene else { missing.insert(p.id); return nil }
        let o = MKLookAroundSnapshotter.Options()
        o.size = CGSize(width: 240, height: 240)
        guard let snap = try? await MKLookAroundSnapshotter(scene: scene, options: o).snapshot else { missing.insert(p.id); return nil }
        cache[p.id] = snap.image
        return snap.image
    }
}
