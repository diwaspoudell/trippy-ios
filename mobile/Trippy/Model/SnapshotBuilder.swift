import Foundation

extension WidgetSnapshot {
    @MainActor
    static func make(from s: TripStore) -> WidgetSnapshot {
        let T = s.tripInfo
        let today = Day.today
        let viewAs = s.viewAs
        let items = s.planItems
            .filter { Day.ok($0.date) && $0.date >= today && s.relevant($0.who) }
            .sorted { $0.date != $1.date ? $0.date < $1.date : Day.timeKey($0.time) < Day.timeKey($1.time) }
            .prefix(24)
            .map { p in Item(date: p.date, time: p.time, title: p.title, symbol: p.symbol, place: s.spot(p.spot)?.name ?? "") }
        var cityByDay: [String: String] = [:]
        let legs = s.legs.filter { s.relevant($0.who) }
        for d in Day.days(T?.start ?? "", T?.end ?? "") where d >= today {
            if let l = legs.filter({ d >= $0.from && d <= $0.to }).sorted(by: { $0.from > $1.from }).first { cityByDay[d] = s.cityName(l.city) }
            if cityByDay.count > 14 { break }
        }
        let open = s.tasks.filter { !s.isDone(task: $0.id) && s.relevant($0.owner) }
        let next = open.filter { Day.ok($0.date) }.sorted { $0.date < $1.date }.prefix(3).map { Booking(date: $0.date, title: $0.title) }
        _ = viewAs
        return WidgetSnapshot(title: T?.title ?? "Trippy", start: T?.start ?? "", end: T?.end ?? "", items: Array(items), cityByDay: cityByDay,
                              openTasks: open.count, nextBookings: Array(next), updated: Date())
    }
}
