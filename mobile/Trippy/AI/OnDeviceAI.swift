import Foundation
import MapKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (Foundation Models) runs Trippy's planner chat, quick add and the
/// day brief. Apple Maps feeds it places through tools, so everything it proposes is a real
/// place Apple Maps returned. The server planner is only a fallback for phones without
/// Apple Intelligence, or when the on-device model can't answer.
enum OnDeviceAI {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// A short reason an on-device answer failed, in words for the person.
    static func describe(_ error: Error) -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), let e = error as? LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize: return "the question and trip didn't fit in its memory"
            case .guardrailViolation: return "Apple's safety check stopped it"
            case .unsupportedLanguageOrLocale: return "it doesn't support this language yet"
            case .assetsUnavailable: return "Apple Intelligence isn't ready on this iPhone"
            case .rateLimited: return "it's busy; try again in a moment"
            default: return "it hit an error"
            }
        }
        #endif
        return "it hit an error"
    }

    /// Why it can't run, in words for the person (nil when it can).
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return "This iPhone can't run Apple Intelligence, so the planner uses Trippy's online AI."
            case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in Settings to plan on this iPhone. Until then the planner uses Trippy's online AI."
            case .unavailable(.modelNotReady): return "Apple Intelligence is still getting ready on this iPhone. Until then the planner uses Trippy's online AI."
            case .unavailable: return "Apple Intelligence isn't available right now, so the planner uses Trippy's online AI."
            }
        }
        #endif
        return "Planning on the iPhone needs iOS 26 with Apple Intelligence, so the planner uses Trippy's online AI."
    }
}

/// Places the tools found in one conversation turn, by the short ids the model sees ("p3").
/// A proposal may only point at a place listed here.
@MainActor
final class FoundPlaces {
    private(set) var items: [String: MKMapItem] = [:]
    private var n = 0
    func add(_ item: MKMapItem) -> String {
        if let k = items.first(where: { $0.value.placemark.coordinate.latitude == item.placemark.coordinate.latitude && $0.value.name == item.name })?.key { return k }
        n += 1; let k = "p\(n)"; items[k] = item; return k
    }
    func get(_ id: String) -> MKMapItem? { items[id.trimmingCharacters(in: .whitespaces).lowercased()] }

    let budget = ToolBudget()

    /// Walks planWalk made in this turn ("w1"), with where they start and end.
    private(set) var walks: [String: (walk: JSONObject, from: String, to: String)] = [:]
    func addWalk(_ w: JSONObject, from: String, to: String) -> String { let k = "w\(walks.count + 1)"; walks[k] = (w, from, to); return k }
    func walk(_ id: String) -> (walk: JSONObject, from: String, to: String)? { walks[id.trimmingCharacters(in: .whitespaces).lowercased()] }
}

/// Limits tool calls in one answer: a repeated call gets its earlier result back with a nudge to
/// answer, and after the limit every call is told to answer from what it has. Without this the
/// on-device model can alternate between two searches until it runs out of room.
@MainActor
final class ToolBudget {
    let limit: Int
    private(set) var calls = 0
    private var results: [String: String] = [:]
    init(limit: Int = 6) { self.limit = limit }

    /// nil: run the tool. Otherwise the text to return in its place.
    func gate(_ key: String) -> String? {
        calls += 1
        if calls > limit { return "No more tool calls for this question. Answer now with what you already found." }
        if let r = results[key] { return "You already did this; the result was:\n\(r)\nDon't repeat it. Answer now, or try something different." }
        return nil
    }
    func record(_ key: String, _ result: String) { results[key] = result }
}

/// Words the planner and the tools use to find a place in the trip ("Alfama", "Lisbon", "me").
@MainActor
enum TripPlaces {
    static func center(for name: String, store: TripStore) -> (LatLon, String, Double)? {
        let q = name.lowercased().trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return store.tripCenter.map { ($0, "the trip", 15) } }
        if ["me", "here", "near me", "my location", "current location"].contains(q), let ll = LocationService.shared.last {
            return (ll, "where you are", 2)
        }
        if let h = store.hoods.first(where: { $0.name.lowercased().contains(q) || q.contains($0.label.lowercased()) }), let ll = h.ll { return (ll, h.name, 2.5) }
        if let c = store.cities.first(where: { $0.name.lowercased().contains(q) || q.contains($0.name.lowercased()) }), let ll = c.ll { return (ll, c.name, 12) }
        if let s = store.spots.first(where: { $0.name.lowercased().contains(q) }), let ll = s.coordinate { return (ll, s.name, 1.5) }
        return nil
    }

    /// Like center(for:), but a place the trip doesn't know yet ("Frankfurt Hbf", "the Louvre")
    /// is looked up in Apple Maps, near the trip city it names. A city name alone means the city.
    static func resolve(_ name: String, store: TripStore) async -> (LatLon, String, Double)? {
        let q = name.lowercased().trimmingCharacters(in: .whitespaces)
        if q.isEmpty || ["me", "here", "near me", "my location", "current location"].contains(q) { return center(for: q, store: store) }
        if let s = store.spots.first(where: { $0.name.lowercased() == q || $0.name.lowercased().contains(q) }), let ll = s.coordinate { return (ll, s.name, 1.5) }
        if let h = store.hoods.first(where: { $0.name.lowercased().contains(q) }), let ll = h.ll { return (ll, h.name, 2.5) }
        if let c = store.cities.first(where: { $0.name.lowercased() == q }), let ll = c.ll { return (ll, c.name, 12) }
        let near = store.cities.first(where: { q.contains($0.name.lowercased()) })?.ll ?? store.tripCenter
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = name
        if let near { req.region = MKCoordinateRegion(center: near.coordinate, latitudinalMeters: 80000, longitudinalMeters: 80000) }
        req.resultTypes = [.pointOfInterest, .address]
        if let item = try? await MKLocalSearch(request: req).start().mapItems.first {
            let isPoint = item.pointOfInterestCategory != nil
            return (LatLon(coordinate: item.placemark.coordinate), item.name ?? name, isPoint ? 1.5 : 4)
        }
        return center(for: name, store: store)
    }
}

#if canImport(FoundationModels)

@available(iOS 26.0, *)
@Generable
enum ProposalKind { case spot, plan, task, stay, area, walk }

@available(iOS 26.0, *)
@Generable
struct ProposalDraft {
    @Guide(description: "spot = save a place; plan = something to do on a day; task = something to book or decide; stay = where to sleep; area = a neighborhood; walk = a walk from planWalk")
    var kind: ProposalKind
    @Guide(description: "For spot and plan: the place id from searchPlaces, like p2. For walk: the walk id from planWalk, like w1. Empty if there is none.")
    var placeId: String
    @Guide(description: "For area: the neighborhood name. For spot: the place name. Otherwise empty.")
    var name: String
    @Guide(description: "For stay and area: the trip city it is in. Otherwise empty.")
    var city: String
    @Guide(description: "For plan and task: the day as YYYY-MM-DD. For stay: the first night. Empty if none.")
    var date: String
    @Guide(description: "For stay: the checkout day as YYYY-MM-DD. Otherwise empty.")
    var endDate: String
    @Guide(description: "For plan: a time like 09:30, or empty.")
    var time: String
    @Guide(description: "For plan and task: a short title.")
    var title: String
    @Guide(description: "One short sentence on why it suits these travellers.")
    var note: String
}

@available(iOS 26.0, *)
@Generable
struct PlannerReply {
    @Guide(description: "The answer in plain text, at most five short sentences, no markdown.")
    var text: String
    @Guide(description: "Things to add to the trip, only if the question asks for suggestions. At most 6.")
    var proposals: [ProposalDraft]
}

/// searchPlaces: Apple Maps points of interest near a trip city, neighborhood, saved place or the traveller.
@available(iOS 26.0, *)
struct SearchPlacesTool: Tool {
    let name = "searchPlaces"
    let description = "Finds real places with Apple Maps. Use it before suggesting any place."
    let found: FoundPlaces
    let progress: JobProgress?

    @Generable
    struct Arguments {
        @Guide(description: "What to look for, like 'vegetarian restaurant', 'specialty coffee' or 'viewpoint'")
        var query: String
        @Guide(description: "Where: a city, neighborhood or saved place from the trip, or 'me' for the traveller's location")
        var near: String
    }

    func call(arguments: Arguments) async throws -> String {
        // The small on-device model can call the same tool again and again; the budget stops that.
        let key = "\(name)|\(String(describing: arguments))".lowercased()
        if let early = await found.budget.gate(key) { return early }
        let out = try await run(arguments: arguments)
        await found.budget.record(key, out)
        return out
    }
    private func run(arguments: Arguments) async throws -> String {
        let step = await progress?.begin("Search Apple Maps for “\(arguments.query)” near \(arguments.near)", beforeLast: true)
        let out = await search(arguments)
        if let step { await progress?.finish(step, out.1) }
        return out.0
    }

    private func search(_ arguments: Arguments) async -> (String, String) {
        let (store, _) = await MainActor.run { () -> (TripStore?, (LatLon, String, Double)?) in
            let s = AppModel.shared.store
            return (s, nil)
        }
        var center: (LatLon, String, Double)?
        if let store { center = await TripPlaces.resolve(arguments.near, store: store) }
        guard store != nil, let c = center else { return ("Apple Maps couldn't find '\(arguments.near)'. Use a trip city, neighborhood or a place name.", "Couldn't find \(arguments.near)") }
        let (ll, label, km) = c
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = arguments.query
        req.region = MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: km * 2000, longitudinalMeters: km * 2000)
        req.resultTypes = .pointOfInterest
        guard let items = try? await MKLocalSearch(request: req).start().mapItems, !items.isEmpty else { return ("Apple Maps found nothing for '\(arguments.query)' near \(label).", "Nothing found") }
        var lines: [String] = []
        for item in items.prefix(6) {
            let id = await found.add(item)
            let d = LatLon(coordinate: item.placemark.coordinate).metres(to: ll)
            let kind = item.pointOfInterestCategory.map(AppleMaps.kindName) ?? "place"
            let area = item.placemark.subLocality ?? item.placemark.locality ?? ""
            lines.append("\(id): \(item.name ?? "Place") (\(kind)\(area.isEmpty ? "" : ", \(area)"), \(String(format: "%.1f", d / 1000)) km from \(label))")
        }
        let names = items.prefix(6).compactMap(\.name)
        return (lines.joined(separator: "\n"), "Found \(names.count): \(names.prefix(3).joined(separator: ", "))\(names.count > 3 ? "…" : "")")
    }
}

final class StepBox: @unchecked Sendable { var id: UUID? }

/// planWalk: a walking tour planned on the phone with Apple Maps (see WalkPlanner).
@available(iOS 26.0, *)
struct PlanWalkTool: Tool {
    let name = "planWalk"
    let description = "Plans a walking tour or photo walk with Apple Maps: the sights within reach, in order, with the walking route. Use it for any walk or walking tour."
    let found: FoundPlaces
    let progress: JobProgress?

    @Generable
    struct Arguments {
        @Guide(description: "Where the walk starts: a place name like 'Frankfurt Hbf', a saved place, neighborhood, city or 'me'")
        var from: String
        @Guide(description: "Where it ends, or empty to come back to the start")
        var to: String
        @Guide(description: "How long the walk may take in minutes, stops included. 120 if not said.")
        var minutes: Int
    }

    func call(arguments: Arguments) async throws -> String {
        // The small on-device model can call the same tool again and again; the budget stops that.
        let key = "\(name)|\(String(describing: arguments))".lowercased()
        if let early = await found.budget.gate(key) { return early }
        let out = try await run(arguments: arguments)
        await found.budget.record(key, out)
        return out
    }
    private func run(arguments: Arguments) async throws -> String {
        let store = await MainActor.run { AppModel.shared.store }
        guard let store else { return "No trip is open." }
        let step = await progress?.begin("Find \(arguments.from) in Apple Maps", beforeLast: true)
        guard let a = await TripPlaces.resolve(arguments.from, store: store) else {
            if let step { await progress?.finish(step, "Not found", failed: true) }
            return "Apple Maps couldn't find '\(arguments.from)'."
        }
        let toName = arguments.to.trimmingCharacters(in: .whitespaces)
        let b = toName.isEmpty ? nil : await TripPlaces.resolve(toName, store: store)
        if let step { await progress?.finish(step, a.1) }
        let taste = await MainActor.run { store.walkTaste() }
        let minutes = min(480, max(30, arguments.minutes == 0 ? 120 : arguments.minutes))
        let o = WalkPlanner.Options(start: a.0, end: b?.0, minutes: minutes, saved: taste.0, avoid: taste.1)
        let walk: JSONObject
        do {
            let prog = progress
            let open = StepBox()
            walk = try await WalkPlanner.plan(o) { title, result in
                if !title.isEmpty { open.id = await prog?.begin(title, beforeLast: true) }
                else if let s = open.id { await prog?.finish(s, result); open.id = nil }
            }
        } catch { return error.localizedDescription }
        let id = await found.addWalk(walk, from: a.1, to: b?.1 ?? a.1)
        let d = WalkData(json: walk)
        let stops = d.stops.enumerated().map { "\($0.offset + 1). \($0.element.name) (\($0.element.desc), at \(fmtMin($0.element.arrive)))" }.joined(separator: "\n")
        return "\(id): walk from \(a.1)\(b == nil ? " and back" : " to \(b!.1)"), \(d.summary).\n\(stops)"
    }
}

/// tripData: what's already saved on the trip, read from this phone.
@available(iOS 26.0, *)
struct TripDataTool: Tool {
    let name = "tripData"
    let description = "Reads the trip as saved: the plan for a day, saved places, bookings, stays or people."
    let found: FoundPlaces
    let progress: JobProgress?

    @Generable
    enum Topic { case day, places, bookings, stays, people }

    @Generable
    struct Arguments {
        @Guide(description: "What to read")
        var topic: Topic
        @Guide(description: "For day: the date as YYYY-MM-DD. Otherwise empty.")
        var date: String
    }

    func call(arguments: Arguments) async throws -> String {
        // The small on-device model can call the same tool again and again; the budget stops that.
        let key = "\(name)|\(String(describing: arguments))".lowercased()
        if let early = await found.budget.gate(key) { return early }
        let out = try await run(arguments: arguments)
        await found.budget.record(key, out)
        return out
    }
    private func run(arguments: Arguments) async throws -> String {
        let t: TripTopic
        switch arguments.topic { case .day: t = .day; case .places: t = .places; case .bookings: t = .bookings; case .stays: t = .stays; case .people: t = .people }
        let label: String
        switch t { case .day: label = "the plan for \(Day.ok(arguments.date) ? Day.fmt(arguments.date) : "today")"; case .places: label = "saved places"; case .bookings: label = "bookings"; case .stays: label = "stays"; case .people: label = "travellers and diets" }
        let step = await progress?.begin("Read \(label)", beforeLast: true)
        let text = await MainActor.run { TripText.read(t, date: arguments.date) }
        let n = text.split(separator: "\n").filter { $0.hasPrefix("- ") }.count
        if let step { await progress?.finish(step, n > 0 ? "\(n) item\(n == 1 ? "" : "s")" : String(text.prefix(80))) }
        return text
    }
}

/// travelTime: how long between two places, from Apple Maps routing.
@available(iOS 26.0, *)
struct TravelTimeTool: Tool {
    let name = "travelTime"
    let description = "Gets the travel time between two places of the trip with Apple Maps."
    let found: FoundPlaces
    let progress: JobProgress?

    @Generable
    struct Arguments {
        @Guide(description: "From: a saved place, neighborhood, city or 'me'")
        var from: String
        @Guide(description: "To: a saved place, neighborhood or city")
        var to: String
        @Guide(description: "walking or transit")
        var mode: String
    }

    func call(arguments: Arguments) async throws -> String {
        // The small on-device model can call the same tool again and again; the budget stops that.
        let key = "\(name)|\(String(describing: arguments))".lowercased()
        if let early = await found.budget.gate(key) { return early }
        let out = try await run(arguments: arguments)
        await found.budget.record(key, out)
        return out
    }
    private func run(arguments: Arguments) async throws -> String {
        let store = await MainActor.run { AppModel.shared.store }
        guard let store else { return "No trip is open." }
        let pts = (await TripPlaces.resolve(arguments.from, store: store)?.0, await TripPlaces.resolve(arguments.to, store: store)?.0)
        guard let a = pts.0, let b = pts.1 else { return "Couldn't find one of those places on the trip." }
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: a.coordinate))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: b.coordinate))
        req.transportType = arguments.mode.lowercased().contains("transit") ? .transit : .walking
        let step = await progress?.begin("Route \(arguments.from) → \(arguments.to) with Apple Maps", beforeLast: true)
        guard let eta = try? await MKDirections(request: req).calculateETA() else {
            if let step { await progress?.finish(step, "No route found", failed: true) }
            return "Apple Maps has no route for that right now."
        }
        if let step { await progress?.finish(step, "About \(Int((eta.expectedTravelTime / 60).rounded())) min") }
        return "About \(Int((eta.expectedTravelTime / 60).rounded())) minutes \(req.transportType == .transit ? "by public transport" : "on foot"), \(String(format: "%.1f", eta.distance / 1000)) km."
    }
}

@available(iOS 26.0, *)
@MainActor
enum OnDevicePlanner {
    /// Answers one question with Apple's on-device model. Returns the reply text and proposals
    /// in the same shape the server planner uses, so the chat treats both the same.
    static func ask(_ question: String, history: [AskMessage], store: TripStore, progress: JobProgress? = nil) async throws -> (String, [JSONObject], Int) {
        let found = FoundPlaces()
        let session = LanguageModelSession(tools: [SearchPlacesTool(found: found, progress: progress), PlanWalkTool(found: found, progress: progress), TripDataTool(found: found, progress: progress), TravelTimeTool(found: found, progress: progress)],
                                           instructions: TripText.instructions(store))
        // The model's context is small: a new session per question, with the last turns as text.
        let recent = history.suffix(4).map { "\($0.role == "user" ? "Traveller" : "Planner"): \(String($0.text.prefix(300)))" }.joined(separator: "\n")
        let prompt = (recent.isEmpty ? "" : "Earlier in this chat:\n\(recent)\n\n") + "Question: \(question)"
        let reply: PlannerReply
        do { reply = try await session.respond(to: prompt, generating: PlannerReply.self).content }
        catch {
            // Answer from what the tools found rather than failing the whole question.
            let items = found.items.sorted { $0.key < $1.key }.prefix(4)
            guard !items.isEmpty else { throw error }
            let out = items.map { k, it -> JSONObject in
                let place = AppleMaps.placeJSON(it)
                return ["type": "spot", "name": place["name"] ?? "", "note": "Found in Apple Maps", "cat": .string(AppleMaps.category(it.pointOfInterestCategory).rawValue),
                        "ll": place["ll"] ?? .null, "place": .object(place), "who": .list(store.viewAs.isEmpty ? [] : [store.viewAs])]
            }
            return ("Here's what Apple Maps found for that. Add any you like.", Array(out), 0)
        }
        var out: [JSONObject] = []
        let drafts = Array(reply.proposals.prefix(6))
        for d in drafts { if let p = await proposal(d, found: found, store: store) { out.append(p) } }
        // A walk planWalk made is always offered, even when the model forgot to propose it.
        for (k, w) in found.walks.sorted(by: { $0.key < $1.key }) where !out.contains(where: { $0.str("type") == "walk" && $0.str("key") == k }) {
            out.append(walkProposal(k, w, date: "", store: store))
        }
        return (reply.text, out, drafts.count - drafts.filter { $0.kind == .walk }.count - out.filter { $0.str("type") != "walk" }.count)
    }

    /// Turns a draft into a proposal card, or drops it when it isn't grounded.
    private static func proposal(_ d: ProposalDraft, found: FoundPlaces, store: TripStore) async -> JSONObject? {
        let note = d.note.trimmingCharacters(in: .whitespacesAndNewlines)
        switch d.kind {
        case .spot:
            guard let item = found.get(d.placeId) else { return nil }
            let place = AppleMaps.placeJSON(item)
            return ["type": "spot", "name": place["name"] ?? .string(d.name), "note": .string(note), "cat": .string(AppleMaps.category(item.pointOfInterestCategory).rawValue),
                    "ll": place["ll"] ?? .null, "place": .object(place), "who": .list(store.viewAs.isEmpty ? [] : [store.viewAs])]
        case .plan:
            guard Day.ok(d.date), !d.title.isEmpty else { return nil }
            var p: JSONObject = ["type": "plan", "date": .string(d.date), "time": .string(d.time.count >= 4 ? d.time : ""), "title": .string(d.title), "note": .string(note),
                                 "who": .list(store.viewAs.isEmpty ? [] : [store.viewAs])]
            if !d.placeId.isEmpty {
                guard let item = found.get(d.placeId) else { return nil }
                let place = AppleMaps.placeJSON(item)
                p["place"] = .object(place); p["cat"] = .string(AppleMaps.category(item.pointOfInterestCategory).rawValue)
            }
            return p
        case .task:
            guard !d.title.isEmpty else { return nil }
            return ["type": "task", "title": .string(d.title), "note": .string(note), "date": .string(Day.ok(d.date) ? d.date : ""), "owner": .list(store.viewAs.isEmpty ? [] : [store.viewAs])]
        case .stay:
            guard let c = store.cities.first(where: { $0.name.lowercased() == d.city.lowercased() || d.city.lowercased().contains($0.name.lowercased()) }) ?? (store.cities.count == 1 ? store.cities.first : nil) else { return nil }
            // No usable dates from the model: tonight for one night, or the trip's own dates.
            var d = d
            if !(Day.ok(d.date) && Day.ok(d.endDate) && d.date < d.endDate) {
                let T = store.tripInfo
                let start = T.flatMap { Day.ok($0.start) && $0.start >= Day.today ? $0.start : nil } ?? Day.today
                d.date = start
                d.endDate = T.flatMap { Day.ok($0.end) && $0.end > start ? $0.end : nil } ?? Day.add(start, 1)
            }
            return ["type": "stay", "city": .string(c.id), "from": .string(d.date), "to": .string(d.endDate), "where": .string(d.name), "note": .string(note), "who": []]
        case .walk:
            let k = found.walk(d.placeId) != nil ? d.placeId.trimmingCharacters(in: .whitespaces).lowercased() : (found.walks.keys.sorted().first ?? "")
            guard let w = found.walk(k) else { return nil }
            return walkProposal(k, w, date: d.date, store: store)
        case .area:
            let city = store.cities.first { $0.name.lowercased() == d.city.lowercased() || d.city.lowercased().contains($0.name.lowercased()) }
            guard !d.name.isEmpty, let cll = city?.ll ?? store.tripCenter else { return nil }
            // Grounded in Apple Maps: the neighborhood has to be found near the city.
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = "\(d.name), \(city?.name ?? "")"
            req.region = MKCoordinateRegion(center: cll.coordinate, latitudinalMeters: 40000, longitudinalMeters: 40000)
            req.resultTypes = .address
            guard let item = try? await MKLocalSearch(request: req).start().mapItems.first else { return nil }
            let ll = LatLon(coordinate: item.placemark.coordinate)
            guard ll.metres(to: cll) < 40000 else { return nil }
            return ["type": "area", "name": .string(d.name), "city": .string(city?.id ?? ""), "ll": ll.json, "note": .string(note)]
        }
    }

    static func walkProposal(_ key: String, _ w: (walk: JSONObject, from: String, to: String), date: String, store: TripStore) -> JSONObject {
        let loop = w.walk["loop"]?.bool ?? true
        let d = WalkData(json: w.walk)
        return ["type": "walk", "key": .string(key), "walk": .object(w.walk), "from": .string(w.from), "to": .string(w.to),
                "title": .string("\(w.from)\(loop ? " loop" : " to \(w.to)")"), "date": .string(Day.ok(date) ? date : ""),
                "note": .string("\(d.summary): \(d.stops.prefix(4).map(\.name).joined(separator: ", "))\(d.stops.count > 4 ? "…" : "")"),
                "who": .list(store.viewAs.isEmpty ? [] : [store.viewAs])]
    }

    /// Plan text typed in plain words ("dinner at Time Out Market Friday 8pm") as a plan item.
    @Generable
    struct QuickAdd {
        @Guide(description: "The day as YYYY-MM-DD, worked out from today's date and the trip dates. Empty if not said.")
        var date: String
        @Guide(description: "Time as HH:MM in 24 hours, or empty")
        var time: String
        @Guide(description: "A short title for the plan item")
        var title: String
        @Guide(description: "note, meal, booking, travel or bday")
        var kind: String
        @Guide(description: "The name of the place it happens at, if one is named, else empty")
        var placeName: String
    }

    static func quickAdd(_ text: String, store: TripStore) async throws -> (JSONObject, MKMapItem?) {
        let T = store.tripInfo
        let session = LanguageModelSession(instructions: "Turn a traveller's note into a plan item. Today is \(Day.fmt(Day.today, .dateTime.weekday(.wide).year().month().day())) (\(Day.today)). The trip runs \(T?.start ?? "?") to \(T?.end ?? "?").")
        let q = try await session.respond(to: text, generating: QuickAdd.self).content
        var data: JSONObject = ["title": .string(q.title.isEmpty ? text : q.title), "kind": .string(["note", "meal", "booking", "travel", "bday"].contains(q.kind) ? q.kind : "note"),
                                "date": .string(Day.ok(q.date) ? q.date : (T?.start ?? Day.today)), "time": .string(q.time.count >= 4 ? q.time : ""),
                                "who": .list(store.viewAs.isEmpty ? [] : [store.viewAs])]
        var item: MKMapItem?
        if !q.placeName.isEmpty, let ll = store.tripCenter {
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = q.placeName
            req.region = MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: 40000, longitudinalMeters: 40000)
            req.resultTypes = .pointOfInterest
            item = try? await MKLocalSearch(request: req).start().mapItems.first
            if item == nil { data["title"] = .string("\(q.title) (\(q.placeName))") }
        }
        return (data, item)
    }

    /// Two sentences on the day ahead, from what's saved (nothing new is invented).
    static func dayBrief(_ iso: String, store: TripStore) async throws -> String {
        let session = LanguageModelSession(instructions: "You write a warm two-sentence brief of a traveller's day from their saved plan. Only use the facts given. No markdown.")
        return try await session.respond(to: TripText.read(.day, date: iso)).content
    }
}

#endif
