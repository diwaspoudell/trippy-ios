import Foundation
import MapKit
import Observation

/// Places come from Apple Maps on the phone: search, details, the place card, directions.
/// A place found here is saved with `src: "apple"` and Apple's id, next to the same fields the
/// web app shows (name, address, phone, website, coordinates).
enum AppleMaps {
    static func region(around ll: LatLon?, km: Double = 30) -> MKCoordinateRegion? {
        guard let ll else { return nil }
        return MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: km * 1000, longitudinalMeters: km * 1000)
    }

    static func placeJSON(_ item: MKMapItem) -> JSONObject {
        let pm = item.placemark
        var o: JSONObject = [
            "src": "apple",
            "name": .string(item.name ?? pm.name ?? "Place"),
            "ll": LatLon(coordinate: pm.coordinate).json,
        ]
        if #available(iOS 18.0, *), let id = item.identifier?.rawValue { o["apple"] = .string(id) }
        let address = [pm.subLocality, pm.locality].compactMap { $0 }.filter { !$0.isEmpty }
        if !address.isEmpty { o["address"] = .string(Array(NSOrderedSet(array: address)).compactMap { $0 as? String }.joined(separator: ", ")) }
        if let street = pm.thoroughfare { o["street"] = .string([pm.subThoroughfare, street].compactMap { $0 }.joined(separator: " ")) }
        if let p = item.phoneNumber, !p.isEmpty { o["phone"] = .string(p) }
        if let u = item.url { o["website"] = .string(u.absoluteString) }
        if let c = item.pointOfInterestCategory { o["kind"] = .string(kindName(c)) }
        if let cc = pm.isoCountryCode { o["country"] = .string(cc.uppercased()) }
        return o
    }

    static func kindName(_ c: MKPointOfInterestCategory) -> String {
        c.rawValue.replacingOccurrences(of: "MKPOICategory", with: "").lowercased()
    }

    /// Apple's category in words for a person ("National monument", "Museum").
    static func kindLabel(_ c: MKPointOfInterestCategory) -> String {
        let raw = c.rawValue.replacingOccurrences(of: "MKPOICategory", with: "")
        var out = ""
        for ch in raw { if ch.isUppercase, !out.isEmpty { out.append(" ") }; out.append(ch) }
        return out.prefix(1) + out.dropFirst().lowercased()
    }

    /// Which list a place goes under, from Apple's category.
    static func category(_ c: MKPointOfInterestCategory?) -> Category {
        guard let c else { return .see }
        switch c {
        case .restaurant, .bakery, .foodMarket: return .eat
        case .cafe: return .cafe
        case .nightlife, .brewery, .winery, .theater, .movieTheater: return .music
        case .store, .pharmacy: return .shop
        default: return .see
        }
    }

    /// Finds Apple's own entry for a saved place: by its Apple id, else by name near its pin.
    static func mapItem(for spot: Spot) async -> MKMapItem? {
        if #available(iOS 18.0, *), let raw = spot.place?.apple, !raw.isEmpty {
            let id: MKMapItem.Identifier? = MKMapItem.Identifier(rawValue: raw)
            if let id, let item = try? await MKMapItemRequest(mapItemIdentifier: id).mapItem { return item }
        }
        guard let ll = spot.coordinate else { return nil }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = spot.place?.name.isEmpty == false ? spot.place!.name : spot.name
        req.region = MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: 600, longitudinalMeters: 600)
        req.resultTypes = .pointOfInterest
        guard let items = try? await MKLocalSearch(request: req).start().mapItems else { return nil }
        let near = items.map { ($0, LatLon(coordinate: $0.placemark.coordinate).metres(to: ll)) }.filter { $0.1 < 200 }.min { $0.1 < $1.1 }
        return near?.0
    }

    /// A plain map item at a point, for directions when Apple has no entry for the place.
    static func pin(_ ll: LatLon, name: String) -> MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: ll.coordinate))
        item.name = name
        return item
    }

    static func directions(to spot: Spot, mode: String = MKLaunchOptionsDirectionsModeTransit) {
        Task { @MainActor in
            let item = await mapItem(for: spot) ?? spot.coordinate.map { pin($0, name: spot.name) }
            item?.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: mode])
        }
    }

    /// City search for a trip's stops (Apple Maps addresses, cities and towns only).
    struct CityResult: Identifiable, Hashable {
        var id: String { "\(name)|\(region)|\(ll.lat)" }
        var name: String; var region: String; var country: String; var ll: LatLon
    }
    static func searchCities(_ q: String) async throws -> [CityResult] {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        req.resultTypes = .address
        let items = try await MKLocalSearch(request: req).start().mapItems
        var seen = Set<String>(), out: [CityResult] = []
        for i in items {
            let pm = i.placemark
            let name = pm.locality ?? pm.subAdministrativeArea ?? pm.administrativeArea ?? i.name ?? q
            let region = [pm.administrativeArea, pm.country].compactMap { $0 }.filter { $0 != name }.joined(separator: ", ")
            let key = name + region
            if seen.insert(key).inserted { out.append(CityResult(name: name, region: region, country: (pm.isoCountryCode ?? "").uppercased(), ll: LatLon(coordinate: pm.coordinate))) }
        }
        return out
    }
}

extension LatLon {
    init(coordinate c: CLLocationCoordinate2D) { self.init(lat: c.latitude, lon: c.longitude) }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// Type-ahead place search with Apple Maps, biased to where the trip is.
@MainActor
@Observable
final class PlaceSearch: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" { didSet { completer.queryFragment = query } }
    private(set) var completions: [MKLocalSearchCompletion] = []
    @ObservationIgnored private let completer = MKLocalSearchCompleter()

    init(near: LatLon?, pointsOnly: Bool = false) {
        super.init()
        completer.delegate = self
        completer.resultTypes = pointsOnly ? [.pointOfInterest] : [.pointOfInterest, .address]
        if let r = AppleMaps.region(around: near, km: 40) { completer.region = r }
    }

    nonisolated func completerDidUpdateResults(_ c: MKLocalSearchCompleter) {
        let results = c.results
        Task { @MainActor in self.completions = Array(results.prefix(12)) }
    }
    nonisolated func completer(_ c: MKLocalSearchCompleter, didFailWithError error: Error) {}

    func resolve(_ c: MKLocalSearchCompletion) async -> MKMapItem? {
        try? await MKLocalSearch(request: MKLocalSearch.Request(completion: c)).start().mapItems.first
    }
}
