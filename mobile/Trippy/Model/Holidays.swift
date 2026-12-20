import Foundation
import CoreLocation

/// Public holidays, looked up through Trippy's server (date.nager.at) once the trip has dates and
/// a country, and again when those change. Saved on the trip record, so every phone shares them.
@MainActor
enum Holidays {
    private static var asked = Set<String>()
    private static var located = Set<String>()

    static func ensure(_ s: TripStore) {
        Task { await run(s) }
    }

    /// The country a point is in, from Apple's geocoder.
    private static func country(_ ll: LatLon) async -> String? {
        let pm = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: ll.lat, longitude: ll.lon)).first
        guard let cc = pm?.isoCountryCode, cc.count == 2 else { return nil }
        return cc.uppercased()
    }

    private static func run(_ s: TripStore) async {
        guard let T = s.tripInfo, T.hasDates, s.status != .passcode else { return }
        // Cities added without a country: ask where they are, once per city.
        for c in s.cities where c.country.count != 2 && c.ll != nil && !located.contains(c.id) {
            located.insert(c.id)
            if let cc = await country(c.ll!) {
                s.update(c.id, ["country": .string(cc)])
            }
        }
        var cc = s.tripCountries, found = false
        func sig() -> String { "v2|\(cc.joined(separator: ","))|\(T.start)|\(T.end)" }
        if s.get("trip")?.data.str("holidaysFor") == sig() || asked.contains(s.trip.id + sig()) { return }
        if cc.isEmpty {
            guard let ll = s.tripCenter, let c = await country(ll) else { return }
            cc = [c]; found = true
        }
        asked.insert(s.trip.id + sig())
        guard let out = try? await s.api("places", ["op": "holidays", "countries": .list(cc), "start": .string(T.start), "end": .string(T.end)]) else { return }
        var patch: JSONObject = ["holidays": out["holidays"] ?? .array([]), "holidaysMissing": out["missing"] ?? .array([]), "holidaysFor": .string(sig())]
        if found { patch["countries"] = .list(cc) }
        s.update("trip", patch)
    }
}
