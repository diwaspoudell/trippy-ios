import Foundation
import SwiftUI
import WidgetKit
import Observation

enum AppTab: String, Hashable, CaseIterable { case plan, map, ask, book, people, money }

/// What the whole app shares: the trips on this phone, the open trip's store, and where to go.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let registry = TripsRegistry()
    private(set) var store: TripStore?
    /// The planner chat and its background jobs for the open trip.
    private(set) var chat: AskModel?
    private(set) var curator: Curator?
    var tab: AppTab = .plan
    /// A neighborhood or place to show on the Map tab.
    var mapFocus: MapFocus?
    /// A question to send to the planner (from a button anywhere in the app).
    var pendingQuestion: String?
    var showSettings = false
    var showSetup = false
    var showJoin = false
    var toast: Toast?

    struct MapFocus: Equatable { var hood: String?; var spot: String?; var walk: String? = nil }
    struct Toast: Identifiable, Equatable {
        let id = UUID(); var text: String; var undo: (() -> Void)?
        static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    }

    @ObservationIgnored private var snapshotTask: Task<Void, Never>?

    private init() {
        #if DEBUG
        // Test builds: -TrippyDebugPasscode <passcode> opens the shared trip of a local server.
        if let p = UserDefaults.standard.string(forKey: "TrippyDebugPasscode"), registry.trips.isEmpty {
            registry.add(TripRef(id: "", key: p, title: "Shared trip"))
        }
        // -TrippyDebugTrip <id>:<key> opens a trip made on a local server (CI's city tests).
        if let t = UserDefaults.standard.string(forKey: "TrippyDebugTrip"), let i = t.firstIndex(of: ":"), !registry.trips.contains(where: { $0.id == String(t[..<i]) }) {
            registry.add(TripRef(id: String(t[..<i]), key: String(t[t.index(after: i)...]), title: "Test trip"))
            registry.open(String(t[..<i]))
        }
        #endif
        openActive()
        #if DEBUG
        if let t = UserDefaults.standard.string(forKey: "TrippyTab").flatMap(AppTab.init(rawValue:)) { tab = t }
        if let q = UserDefaults.standard.string(forKey: "TrippyAsk"), !q.isEmpty { pendingQuestion = q; tab = .ask }
        if let q = UserDefaults.standard.string(forKey: "TrippyBackground"), !q.isEmpty { startInBackground(q) }
        if let q = UserDefaults.standard.string(forKey: "TrippyWalkTest"), !q.isEmpty { Task { await WalkCheck.run(q) } }
        // First-time walkthroughs in CI: start a trip as a new person would by typing a place.
        if let q = UserDefaults.standard.string(forKey: "TrippyStartTrip"), !q.isEmpty, registry.trips.isEmpty {
            Task { if let c = try? await AppleMaps.searchCities(q).first { _ = await startTrip(c) } }
        }
        if UserDefaults.standard.bool(forKey: "TrippyShowSetup") { showSetup = true }
        if let w = UserDefaults.standard.string(forKey: "TrippySay"), !w.isEmpty, let s = store {
            var x = Journey.wishes(s); _ = x.apply(w); Journey.save(x, s)
        }
        #endif
    }

    private func openActive() {
        store?.stop()
        if let t = registry.active {
            let s = TripStore(trip: t)
            s.onChange = { [weak self] in self?.storeChanged() }
            store = s
            chat = AskModel(tripId: t.id)
            curator = Curator(tripId: t.id)
            s.start()
            Holidays.ensure(s)
            writeSnapshot()
        } else {
            store = nil
            chat = nil
            curator = nil
            WidgetSnapshot.clear()
        }
    }

    func open(tripId: String?) {
        registry.open(tripId)
        tab = .plan; mapFocus = nil
        openActive()
    }

    /// Adds a trip from an invite and checks it with the server. Returns an error to show, or nil.
    /// Starts a trip from one answer, a place: a city record, one traveller ("Me"), no dates yet.
    /// Returns an error to show, or nil.
    func startTrip(_ c: AppleMaps.CityResult) async -> String? {
        do {
            let ref = try await API.createTrip()
            let now = (Date().timeIntervalSince1970 * 1000).rounded()
            let name = "\(c.name) trip"
            let recs = [
                Record(id: "trip", kind: "trip", data: ["title": .string(name), "start": "", "end": "", "summary": "", "interests": [], "pace": "balanced", "budget": "mid", "notes": "",
                                                       "countries": .list(c.country.isEmpty ? [] : [c.country])], ts: now),
                Record(id: TripStore.newId("city"), kind: "city", data: ["name": .string(c.name), "ll": c.ll.json, "country": .string(c.country), "osm": "", "order": 0], ts: now),
                Record(id: TripStore.newId("person"), kind: "person", data: ["name": "Me", "diet": "any", "order": 0], ts: now),
            ]
            registry.add(TripRef(id: ref.id, key: ref.key, title: name))
            open(tripId: ref.id)
            store?.seed(recs)
            return nil
        } catch {
            return (error as? API.Failure)?.errorDescription ?? "Couldn't start the trip. \(error.localizedDescription)"
        }
    }

    /// Back to "Where to?" for another trip; this one stays on the phone.
    func newTrip() { registry.open(nil); openActive() }

    func join(_ text: String) async -> String? {
        guard let inv = Invite.parse(text) else { return "That doesn't look like an invite. It ends with a code like ab12cd34-…" }
        let ref = TripRef(id: inv.id, key: inv.key, title: "")
        do { _ = try await API.post("sync", body: ["since": 0, "ops": []], trip: ref) }
        catch API.Failure.passcode { return "That invite couldn't be opened. The link is wrong or no longer works. Ask someone on the trip for a new one." }
        catch { return error.localizedDescription }
        registry.add(ref)
        open(tripId: ref.id)
        return nil
    }

    /// The original shared trip, opened with its passcode.
    func unlockShared(passcode: String) async -> String? {
        let ref = TripRef(id: "", key: passcode, title: "Shared trip")
        do { _ = try await API.post("sync", body: ["since": 0, "ops": []], trip: ref) }
        catch { return (error as? API.Failure)?.errorDescription ?? error.localizedDescription }
        registry.add(ref)
        open(tripId: "")
        return nil
    }

    func leave(_ id: String) {
        registry.leave(id)
        openActive()
    }

    func ask(_ q: String) { pendingQuestion = q; tab = .ask }
    /// Starts a planner job without leaving the screen; its steps show under "In the background".
    func startInBackground(_ q: String) {
        guard let s = store, let c = chat else { return }
        c.send(q, store: s, origin: "plan")
        say("Working on it in the background. Follow the steps on the Trip tab.")
    }
    func showOnMap(hood: String? = nil, spot: String? = nil, walk: String? = nil) { mapFocus = MapFocus(hood: hood, spot: spot, walk: walk); tab = .map }

    func say(_ text: String, undo: (() -> Void)? = nil) { toast = Toast(text: text, undo: undo) }

    /// Soft delete with an Undo, as the web app does (deletes are never a confirm dialog).
    func removeWithUndo(_ id: String, what: String) {
        guard let s = store, let r = s.get(id) else { return }
        s.remove(id)
        let n = r.displayName
        say("Deleted \(what)\(n.isEmpty ? "" : " “\(n.count > 34 ? String(n.prefix(32)) + "…" : n)”")") { s.restore(id) }
    }

    private func storeChanged() {
        if let s = store, let t = s.tripInfo, !t.title.isEmpty { registry.setTitle(t.title, for: s.trip.id) }
        if let s = store, s.rejectedCount > 0 {
            let n = s.rejectedCount; s.rejectedCount = 0
            say("\(n) change\(n == 1 ? "" : "s") couldn't be saved (too large or not allowed) and \(n == 1 ? "was" : "were") undone.")
        }
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.writeSnapshot()
        }
    }

    func writeSnapshot() {
        guard let s = store else { return }
        WidgetSnapshot.make(from: s).save()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
