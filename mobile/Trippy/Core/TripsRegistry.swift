import Foundation
import Security
import Observation

/// The trips on this phone. Each trip's key is a secret (anyone holding it can edit the trip),
/// so the list lives in the Keychain, not in plain files. The original shared trip has the id ""
/// and uses its passcode as the key.
struct TripRef: Codable, Hashable, Identifiable {
    var id: String
    var key: String
    var title: String
    var isLegacy: Bool { id.isEmpty }
    var inviteCode: String { isLegacy ? "" : "\(id)-\(key)" }
    var inviteLink: URL? { isLegacy ? nil : URL(string: "\(API.base.absoluteString)/#join=\(inviteCode)") }
}

enum Invite {
    /// Invite codes look like "ab12cd34-<20 letters>", alone or at the end of a link (#join=…).
    static func parse(_ text: String) -> (id: String, key: String)? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let re = try? NSRegularExpression(pattern: "(?:join=|join/)?([a-z2-9]{8})-([a-z2-9]{20})(?![a-z0-9])") else { return nil }
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let a = Range(m.range(at: 1), in: s), let b = Range(m.range(at: 2), in: s) else { return nil }
        return (String(s[a]), String(s[b]))
    }
}

enum Keychain {
    private static let service = "com.diwaspoudel.trippy.trips"
    static func read(_ account: String) -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess { return out as? Data }
        #if DEBUG
        return UserDefaults.standard.data(forKey: "debug-keychain-" + account)
        #else
        return nil
        #endif
    }
    static func write(_ account: String, _ data: Data) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        let attrs: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = q; attrs.forEach { add[$0.key] = $0.value }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        #if DEBUG
        // Unsigned simulator builds in CI have no keychain; keep test trips across launches there.
        if status != errSecSuccess { UserDefaults.standard.set(data, forKey: "debug-keychain-" + account) }
        #endif
    }
}

@MainActor
@Observable
final class TripsRegistry {
    private(set) var trips: [TripRef] = []
    private(set) var activeId: String? // nil = no trip open (welcome screen)

    private static let account = "trips-v1"
    private static let activeKey = "trippy-active"

    init() {
        if let d = Keychain.read(Self.account), let list = try? JSONDecoder().decode([TripRef].self, from: d) { trips = list }
        let a = UserDefaults.standard.string(forKey: Self.activeKey)
        if let a, trips.contains(where: { $0.id == a }) { activeId = a } else { activeId = trips.first?.id }
    }

    var active: TripRef? { activeId.flatMap { id in trips.first { $0.id == id } } }

    private func persist() {
        if let d = try? JSONEncoder().encode(trips) { Keychain.write(Self.account, d) }
        UserDefaults.standard.set(activeId, forKey: Self.activeKey)
    }

    /// Adds (or refreshes) a trip and opens it.
    func add(_ t: TripRef, open: Bool = true) {
        var t = t
        if t.title.isEmpty, let old = trips.first(where: { $0.id == t.id }) { t.title = old.title }
        trips.removeAll { $0.id == t.id }
        trips.insert(t, at: 0)
        if open { activeId = t.id }
        persist()
    }
    func open(_ id: String?) { activeId = id; persist() }
    func setTitle(_ title: String, for id: String) {
        guard let i = trips.firstIndex(where: { $0.id == id }), trips[i].title != title, !title.isEmpty else { return }
        trips[i].title = title; persist()
    }
    /// Forgets a trip on this phone (it stays for everyone else).
    func leave(_ id: String) {
        trips.removeAll { $0.id == id }
        TripStore.deleteLocalFiles(tripId: id)
        if activeId == id { activeId = trips.first?.id }
        persist()
    }
}
