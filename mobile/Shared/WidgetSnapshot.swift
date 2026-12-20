import Foundation
import Security

/// What the widgets show, written by the app whenever the trip changes. It's kept in a keychain
/// group the app and its widgets share (no App Group needed), and holds no secrets: the widgets
/// never talk to the server and never see the trip's key.
struct WidgetSnapshot: Codable, Hashable {
    struct Item: Codable, Hashable { var date: String; var time: String; var title: String; var symbol: String; var place: String }
    struct Booking: Codable, Hashable { var date: String; var title: String }

    var title: String
    var start: String
    var end: String
    var items: [Item]          // plan items from today on, in order (a few days' worth)
    var cityByDay: [String: String]
    var openTasks: Int
    var nextBookings: [Booking]
    var updated: Date

    func save() {
        guard let d = try? JSONEncoder().encode(self) else { return }
        SharedKeychain.write(d)
    }
    static func load() -> WidgetSnapshot? {
        guard let d = SharedKeychain.read() else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: d)
    }
    static func clear() { SharedKeychain.delete() }

    static let sample = WidgetSnapshot(title: "Lisbon & Porto", start: "2027-05-01", end: "2027-05-09",
        items: [.init(date: "2027-05-01", time: "09:30", title: "Pastéis at Manteigaria", symbol: "fork.knife", place: "Manteigaria"),
                .init(date: "2027-05-01", time: "14:00", title: "Tram 28 up to Graça", symbol: "tram.fill", place: "")],
        cityByDay: ["2027-05-01": "Lisbon"], openTasks: 3, nextBookings: [.init(date: "2027-04-20", title: "Book the Porto train")], updated: Date())

    // Date helpers shared with the widgets (local calendar days as "YYYY-MM-DD").
    static func iso(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    static func date(_ iso: String) -> Date? {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var c = Calendar(identifier: .gregorian); c.timeZone = .current
        return c.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
    }
    static func daysBetween(_ a: Date, _ isoB: String) -> Int {
        guard let b = date(isoB), let a0 = date(iso(a)) else { return 0 }
        return Calendar(identifier: .gregorian).dateComponents([.day], from: a0, to: b).day ?? 0
    }
}

/// One keychain item in the group "<team id>.com.diwaspoudel.trippy.shared", which both the app and
/// the widget extension list in their entitlements. The team id is read at run time from the
/// keychain itself, so nothing about the team is built into the code.
enum SharedKeychain {
    private static let service = "com.diwaspoudel.trippy.widget"
    private static let account = "snapshot"

    static var group: String? {
        if let cached { return cached }
        // Add (or find) a throwaway item without a group; the keychain says which group it went to.
        let probe: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.diwaspoudel.trippy.probe",
                                    kSecAttrAccount as String: "probe", kSecReturnAttributes as String: true]
        var out: CFTypeRef?
        var status = SecItemCopyMatching(probe as CFDictionary, &out)
        if status == errSecItemNotFound {
            var add = probe; add[kSecValueData as String] = Data()
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, &out)
        }
        guard status == errSecSuccess, let attrs = out as? [String: Any], let g = attrs[kSecAttrAccessGroup as String] as? String,
              let prefix = g.split(separator: ".").first else { return nil }
        cached = "\(prefix).com.diwaspoudel.trippy.shared"
        return cached
    }
    nonisolated(unsafe) private static var cached: String?

    private static func query() -> [String: Any]? {
        guard let group else { return nil }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
                kSecAttrAccessGroup as String: group]
    }
    static func write(_ d: Data) {
        guard let q = query() else { return }
        let attrs: [String: Any] = [kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(q as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var add = q; attrs.forEach { add[$0.key] = $0.value }
            SecItemAdd(add as CFDictionary, nil)
        }
    }
    static func read() -> Data? {
        guard var q = query() else { return nil }
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    static func delete() { if let q = query() { SecItemDelete(q as CFDictionary) } }
}
