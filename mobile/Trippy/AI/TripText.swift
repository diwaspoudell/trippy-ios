import Foundation

enum TripTopic { case day, places, bookings, stays, people }

/// The trip as short text for the on-device model, whose context is small: the instructions
/// carry only the outline, and the tools read the rest when the model asks.
@MainActor
enum TripText {
    static func instructions(_ s: TripStore) -> String {
        let T = s.tripInfo
        let people = s.people.map { $0.diet == "any" ? $0.name : "\($0.name) (\(dietLabel($0.diet).lowercased()))" }.joined(separator: ", ")
        let cities = s.cities.map(\.name).joined(separator: ", ")
        let hoods = s.hoods.prefix(12).map(\.name).joined(separator: ", ")
        let v = s.viewAs
        var lines = [
            "You are Trippy, a friendly trip planner for \(T?.title ?? "a trip")\(T?.hasDates == true ? ", \(T!.start) to \(T!.end)" : " (no dates set yet)").",
            "Decide for the traveller: never ask them to change dates or settings you can change. If a stay needs nights the trip doesn't have, pick sensible dates and propose it; Trippy extends the trip.",
            "Today is \(Day.fmt(Day.today, .dateTime.weekday(.wide).year().month().day())) (\(Day.today)).",
            "Travellers: \(people.isEmpty ? "not named yet" : people). Cities: \(cities.isEmpty ? "none yet" : cities).",
        ]
        if !hoods.isEmpty { lines.append("Neighborhoods: \(hoods).") }
        if let T, !T.interests.isEmpty || !T.pace.isEmpty { lines.append("They like \(T.interests.joined(separator: ", ")); pace \(T.pace); budget \(T.budget).\(T.notes.isEmpty ? "" : " Notes: \(T.notes.prefix(200))")") }
        if !v.isEmpty { lines.append("Plan for \(s.whoLabel([v])) unless they say otherwise.") }
        let nope = s.list("taste").filter { $0.data.num("v") == -1 }.map { $0.data.str("name") }.filter { !$0.isEmpty }.prefix(15)
        if !nope.isEmpty { lines.append("Never suggest: \(nope.joined(separator: ", ")).") }
        lines.append("Rules: use tripData to read what is saved. Use searchPlaces before suggesting any place, and only propose places it returned, by their id. For a walk, walking tour or photo walk, call planWalk with the start the traveller named and propose the walk by its id; describe its stops, not tour companies. Never invent places, opening hours or diet facts. Keep answers short and plain.")
        return lines.joined(separator: "\n")
    }

    static func read(_ topic: TripTopic, date: String) -> String {
        guard let s = AppModel.shared.store else { return "No trip is open." }
        switch topic {
        case .day:
            let iso = Day.ok(date) ? date : Day.today
            let legs = s.legs.filter { iso >= $0.from && iso <= $0.to && s.relevant($0.who) }
            let city = legs.sorted { $0.from > $1.from }.first.map { s.cityName($0.city) } ?? ""
            let items = s.planItems.filter { $0.date == iso && s.relevant($0.who) }.sorted { Day.timeKey($0.time) < Day.timeKey($1.time) }
            let hol = s.holidays(on: iso, in: legs.map(\.city)).map(\.name)
            var out = "\(Day.fmt(iso, .dateTime.weekday(.wide).month().day()))\(city.isEmpty ? "" : " in \(city)")."
            if !hol.isEmpty { out += " Public holiday: \(hol.joined(separator: ", "))." }
            out += items.isEmpty ? " Nothing planned yet." : "\n" + items.map { p in
                "- \(p.time.isEmpty ? "" : p.time + " ")\(p.title)\(s.spot(p.spot).map { " at \($0.name)" } ?? "")\(p.who.isEmpty ? "" : " (\(s.whoLabel(p.who)))")"
            }.joined(separator: "\n")
            return out
        case .places:
            let sp = s.spots.filter { s.relevant($0.who) }
            if sp.isEmpty { return "No places saved yet." }
            return sp.prefix(40).map { p in
                "- \(p.name) (\(p.cat.label.lowercased())\(s.hood(p.hood).map { ", " + $0.name } ?? ""))\(s.isDone(spot: p.id) ? ", done" : "")"
            }.joined(separator: "\n")
        case .bookings:
            let t = s.tasks.filter { s.relevant($0.owner) }
            if t.isEmpty { return "No booking tasks yet." }
            return t.prefix(30).map { "- \($0.title)\(Day.ok($0.date) ? " (opens \($0.date))" : "")\(s.isDone(task: $0.id) ? ", done" : ", open")" }.joined(separator: "\n")
        case .stays:
            let l = s.legs
            if l.isEmpty { return "No stays yet." }
            return l.map { "- \(s.cityName($0.city)) \($0.from) to \($0.to)\($0.who.isEmpty ? "" : " (\(s.whoLabel($0.who)))")\($0.where_.isEmpty ? "" : ": \($0.where_.prefix(80))")" }.joined(separator: "\n")
        case .people:
            let p = s.people
            if p.isEmpty { return "No travellers named yet." }
            return p.map { "- \($0.name): \(dietLabel($0.diet).lowercased())\($0.note.isEmpty ? "" : ", \($0.note)")" }.joined(separator: "\n")
                + (s.groups.isEmpty ? "" : "\nPairs: " + s.groups.map(\.name).joined(separator: ", "))
        }
    }
}
