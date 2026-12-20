import Foundation
import SwiftUI

// Typed views over the shared records. The records stay raw JSON underneath; these structs
// are read-only snapshots for the screens, and every edit goes back through TripStore.

enum Category: String, CaseIterable, Identifiable {
    case see, shop, cafe, eat, music
    var id: String { rawValue }
    var label: String {
        switch self { case .see: "See and do"; case .shop: "Shop"; case .cafe: "Coffee"; case .eat: "Eat"; case .music: "Music and bars" }
    }
    var symbol: String {
        switch self { case .see: "camera.fill"; case .shop: "bag.fill"; case .cafe: "cup.and.saucer.fill"; case .eat: "fork.knife"; case .music: "music.note" }
    }
    var color: Color {
        switch self { case .see: .purple; case .shop: .pink; case .cafe: .brown; case .eat: .orange; case .music: .indigo }
    }
    static func of(_ s: String) -> Category { Category(rawValue: s) ?? .see }
}

let TAGS: [(String, String)] = [("book", "Book ahead"), ("vegan", "Vegan"), ("dashi", "Ask about dashi"), ("chicken", "Chicken-friendly")]
let DIETS: [(String, String)] = [("any", "Eats everything"), ("vegetarian", "Vegetarian"), ("vegan", "Vegan"), ("chicken_eggs", "Chicken and eggs only"), ("pescatarian", "Pescatarian")]
func dietLabel(_ d: String) -> String { DIETS.first { $0.0 == d }?.1 ?? d }

struct Place: Hashable {
    var json: JSONObject
    var osm: String { json.str("osm") }
    var apple: String { json.str("apple") }
    var name: String { json.str("name") }
    var ll: LatLon? { json.ll() }
    var kind: String { json.str("kind") }
    var cuisine: String { json.str("cuisine") }
    var hours: String { json.str("hours") }
    var website: String { json.str("website") }
    var phone: String { json.str("phone") }
    var address: String { json.str("address") }
    var diet: [String: String] { (json["diet"]?.object ?? [:]).compactMapValues(\.string) }
}

struct Person: Identifiable, Hashable { var id: String; var name: String; var diet: String; var note: String }
struct PartyGroup: Identifiable, Hashable { var id: String; var name: String; var members: [String]; var pair: Bool }
struct City: Identifiable, Hashable {
    var id: String; var name: String; var ll: LatLon?; var country: String; var index: Int
    static let palette: [Color] = [.purple, .pink, .green, .blue, .orange, .teal, .yellow, .mint]
    var color: Color { City.palette[index % City.palette.count] }
}
struct Hood: Identifiable, Hashable {
    var id: String; var name: String; var short: String; var ll: LatLon?; var city: String; var gw: String; var by: String
    var label: String { short.isEmpty ? String(name.split(whereSeparator: { $0 == "," || $0 == "&" }).first ?? Substring(name)).trimmingCharacters(in: .whitespaces) : short }
}
struct Spot: Identifiable, Hashable {
    var id: String; var name: String; var note: String; var cat: Category; var hood: String; var who: [String]
    var tags: [String]; var ll: LatLon?; var place: Place?; var by: String; var deleted: Bool
    var coordinate: LatLon? { ll ?? place?.ll }
}
struct Leg: Identifiable, Hashable { var id: String; var from: String; var to: String; var who: [String]; var city: String; var where_: String; var approx: Bool; var by: String }
struct PlanItem: Identifiable, Hashable {
    var id: String; var date: String; var time: String; var title: String; var kind: String; var spot: String; var who: [String]; var walk: String; var note: String; var by: String
    var symbol: String {
        switch kind { case "meal": "fork.knife"; case "booking": "bookmark.fill"; case "travel": "tram.fill"; case "bday": "birthday.cake.fill"; default: "note.text" }
    }
}
struct TaskItem: Identifiable, Hashable {
    var id: String; var text: String; var group: String; var owner: [String]; var date: String; var optional: Bool; var linkLabel: String; var linkURL: String; var by: String
    var title: String { TextSplit.split(text).0 }
    var detail: String { TextSplit.split(text).1 }
}
let TASK_GROUPS: [(String, String)] = [("now", "Book now"), ("decide", "Decide"), ("release", "Book on release day")]

struct TripInfo: Hashable {
    var title: String; var start: String; var end: String; var summary: String
    var interests: [String]; var pace: String; var budget: String; var notes: String; var countries: [String]
    var holidays: [Holiday]; var holidaysMissing: [String]
    var hasDates: Bool { Day.ok(start) && Day.ok(end) }
}
struct Holiday: Hashable { var date: String; var name: String; var local: String; var country: String }

extension TripStore {
    var tripInfo: TripInfo? {
        guard let d = get("trip")?.data else { return nil }
        let hol = (d["holidays"]?.array ?? []).compactMap { $0.object }.map { Holiday(date: $0.str("date"), name: $0.str("name"), local: $0.str("local"), country: $0.str("country")) }
        return TripInfo(title: d.str("title"), start: d.str("start"), end: d.str("end"), summary: d.str("summary"), interests: d.list("interests"),
                        pace: d.str("pace"), budget: d.str("budget"), notes: d.str("notes"), countries: d.list("countries"), holidays: hol, holidaysMissing: d.list("holidaysMissing"))
    }
    var people: [Person] { list("person").map { Person(id: $0.id, name: $0.data.str("name"), diet: $0.data.str("diet").isEmpty ? "any" : $0.data.str("diet"), note: $0.data.str("note")) } }
    var groups: [PartyGroup] {
        list("group").map { r in PartyGroup(id: r.id, name: r.data.str("name"), members: r.data.list("members").filter { get($0) != nil }, pair: r.data.flag("pair")) }
    }
    var cities: [City] { list("city").enumerated().map { i, r in City(id: r.id, name: r.data.str("name"), ll: r.data.ll(), country: r.data.str("country"), index: i) } }
    var hoods: [Hood] { list("hood").map(Self.hood).filter { $0.ll != nil } }
    static func hood(_ r: Record) -> Hood { Hood(id: r.id, name: r.data.str("name"), short: r.data.str("short"), ll: r.data.ll(), city: r.data.str("city"), gw: r.data.str("gw"), by: r.data.str("by")) }
    func hood(_ id: String) -> Hood? { get(id).flatMap { $0.kind == "hood" ? Self.hood($0) : nil } }
    static func spot(_ r: Record) -> Spot {
        let d = r.data
        return Spot(id: r.id, name: d.str("name"), note: d.str("note"), cat: .of(d.str("cat")), hood: d.str("hood"), who: d.list("who"), tags: d.list("tags"),
                    ll: d.ll(), place: d["place"]?.object.map(Place.init(json:)), by: d.str("by"), deleted: r.deleted)
    }
    var spots: [Spot] { list("spot").map(Self.spot) }
    var removedSpots: [Spot] { list("spot", deleted: true).map(Self.spot) }
    func spot(_ id: String) -> Spot? { get(id).flatMap { $0.kind == "spot" ? Self.spot($0) : nil } }
    var legs: [Leg] {
        list("leg").map { r in Leg(id: r.id, from: r.data.str("from"), to: r.data.str("to"), who: r.data.list("who"), city: r.data.str("city"), where_: r.data.str("where"), approx: r.data.flag("approx"), by: r.data.str("by")) }
            .filter { Day.ok($0.from) && Day.ok($0.to) }.sorted { $0.from < $1.from }
    }
    static func planItem(_ r: Record) -> PlanItem {
        let d = r.data
        return PlanItem(id: r.id, date: d.str("date"), time: d.str("time"), title: d.str("title"), kind: d.str("kind").isEmpty ? "note" : d.str("kind"), spot: d.str("spot"), who: d.list("who"), walk: d.str("walk"), note: d.str("note"), by: d.str("by"))
    }
    var planItems: [PlanItem] { list("plan").map(Self.planItem) }
    var tasks: [TaskItem] {
        list("task").map { r in
            let d = r.data, link = d["link"]?.array
            let g = d.str("group")
            return TaskItem(id: r.id, text: d.str("text"), group: TASK_GROUPS.contains { $0.0 == g } ? g : "now", owner: d.list("owner"), date: d.str("date"),
                            optional: d.flag("optional"), linkLabel: link?.first?.string ?? "", linkURL: (link?.count ?? 0) > 1 ? link![1].string ?? "" : "", by: d.str("by"))
        }
    }
    func isDone(spot id: String) -> Bool { flag("done:" + id) }
    func isDone(task id: String) -> Bool { flag("taskdone:" + id) }

    func nameOf(_ id: String) -> String { get(id)?.data.str("name") ?? "" }
    func cityOf(_ key: String) -> City? {
        if key.isEmpty { return nil }
        return cities.first { $0.id == key || $0.id == "city:" + key }
    }
    func cityName(_ key: String) -> String {
        if key.isEmpty { return "" }
        if let c = cityOf(key) { return c.name }
        return key == "other" || key.hasPrefix("city:") ? "Elsewhere" : key.capitalized
    }
    func cityColor(_ key: String) -> Color { cityOf(key)?.color ?? .gray }

    /// Where the trip is: its first city, else the middle of its neighborhoods.
    var tripCenter: LatLon? {
        if let c = cities.first(where: { $0.ll != nil }) { return c.ll }
        let hs = hoods.compactMap(\.ll)
        guard !hs.isEmpty else { return nil }
        return LatLon(lat: hs.map(\.lat).reduce(0, +) / Double(hs.count), lon: hs.map(\.lon).reduce(0, +) / Double(hs.count))
    }
    /// Nearest neighborhood within 5 km, for places added from the map or by the AI.
    func nearestHood(_ ll: LatLon?, maxKm: Double = 5) -> Hood? {
        guard let ll else { return nil }
        let best = hoods.compactMap { h in h.ll.map { (h, $0.metres(to: ll)) } }.min { $0.1 < $1.1 }
        return best.flatMap { $0.1 <= maxKm * 1000 ? $0.0 : nil }
    }
    func nearestCity(_ ll: LatLon?) -> City? {
        guard let ll else { return nil }
        return cities.compactMap { c in c.ll.map { (c, $0.metres(to: ll)) } }.min { $0.1 < $1.1 }?.0
    }
    var tripCountries: [String] {
        var seen = Set<String>(), out: [String] = []
        for c in cities.map(\.country) + (tripInfo?.countries ?? []) where c.count == 2 && !seen.contains(c) { seen.insert(c); out.append(c) }
        return out
    }
    /// Public holidays on a day, only for the countries of the cities given (when known).
    func holidays(on iso: String, in cityKeys: [String]) -> [Holiday] {
        let all = (tripInfo?.holidays ?? []).filter { $0.date == iso }
        let cc = Set(cityKeys.compactMap { cityOf($0)?.country }.filter { $0.count == 2 })
        let list = cc.isEmpty ? all : all.filter { $0.country.isEmpty || cc.contains($0.country) }
        var seen = Set<String>()
        return list.filter { seen.insert($0.name).inserted }
    }
}

enum Day {
    static let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }()
    static func ok(_ s: String) -> Bool { s.count == 10 && date(s) != nil }
    static func date(_ iso: String) -> Date? {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
    }
    static func iso(_ d: Date) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    static var today: String { iso(Date()) }
    static func add(_ iso: String, _ n: Int) -> String { date(iso).flatMap { cal.date(byAdding: .day, value: n, to: $0) }.map(Self.iso) ?? iso }
    static func between(_ a: String, _ b: String) -> Int {
        guard let x = date(a), let y = date(b) else { return 0 }
        return cal.dateComponents([.day], from: x, to: y).day ?? 0
    }
    static func days(_ start: String, _ end: String) -> [String] {
        guard ok(start), ok(end), start <= end else { return [] }
        var out: [String] = [], d = start
        while d <= end && out.count < 120 { out.append(d); d = add(d, 1) }
        return out
    }
    static func fmt(_ iso: String, _ style: Date.FormatStyle = .dateTime.weekday(.abbreviated).month(.abbreviated).day()) -> String {
        date(iso).map { $0.formatted(style) } ?? ""
    }
    static func short(_ iso: String) -> String { fmt(iso, .dateTime.month(.abbreviated).day()) }
    /// "9:00" sorts after "12:30" as text: pad the hour. Untimed items go last.
    static func timeKey(_ t: String) -> String {
        guard let r = t.range(of: #"(\d{1,2})[:.](\d{2})"#, options: .regularExpression) else { return "99" }
        let parts = t[r].split(whereSeparator: { $0 == ":" || $0 == "." })
        let h = String(parts[0]), m = String(parts[1])
        return (h.count == 1 ? "0" + h : h) + ":" + m
    }
}
