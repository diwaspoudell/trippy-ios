import Foundation
import Observation
import os
import UIKit

let aiLog = Logger(subsystem: "com.diwaspoudel.trippy", category: "ai")

struct AskMessage: Codable, Identifiable, Hashable {
    var id = UUID()
    var role: String          // "user" or "assistant"
    var text: String
    var proposals: [JSONObject] = []
    var error = false
    var source = ""           // "device" (Apple's on-device model) or "online" (Trippy's server)
    // An assistant message is also a planner job: its steps, state and when it last changed.
    var status = "done"       // "queued", "working", "done", "failed"
    var steps: [JobStep] = []
    var goal = ""
    var origin = "ask"        // where it was started: "ask" or "plan"
    var updated = Date()
    var dismissed = false

    enum CodingKeys: String, CodingKey { case id, role, text, proposals, error, source, status, steps, goal, origin, updated, dismissed }
    init(role: String, text: String, proposals: [JSONObject] = [], error: Bool = false, source: String = "") {
        self.role = role; self.text = text; self.proposals = proposals; self.error = error; self.source = source
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); role = try c.decode(String.self, forKey: .role); text = try c.decode(String.self, forKey: .text)
        proposals = (try? c.decode([JSONObject].self, forKey: .proposals)) ?? []
        error = (try? c.decode(Bool.self, forKey: .error)) ?? false
        source = (try? c.decode(String.self, forKey: .source)) ?? ""
        status = (try? c.decode(String.self, forKey: .status)) ?? "done"
        steps = (try? c.decode([JobStep].self, forKey: .steps)) ?? []
        goal = (try? c.decode(String.self, forKey: .goal)) ?? ""
        origin = (try? c.decode(String.self, forKey: .origin)) ?? "ask"
        updated = (try? c.decode(Date.self, forKey: .updated)) ?? Date()
        dismissed = (try? c.decode(Bool.self, forKey: .dismissed)) ?? false
    }
    var isJob: Bool { role == "assistant" && !steps.isEmpty }
    var isActive: Bool { status == "queued" || status == "working" }
}

/// The planner chat for one trip. It stays on this phone, like the web app's. Every question runs
/// as a job in the background: it keeps going when you leave the screen, shows its steps as they
/// happen, and tells you (Live Activity, notification) when it's done. Jobs run one at a time.
@MainActor
@Observable
final class AskModel {
    private(set) var messages: [AskMessage] = []
    var preferOnline = false { didSet { UserDefaults.standard.set(preferOnline, forKey: "ask-online") } }
    private let key: String
    @ObservationIgnored private var running = false

    init(tripId: String) {
        key = "trip-ask-native:\(tripId)"
        preferOnline = UserDefaults.standard.bool(forKey: "ask-online")
        if let d = UserDefaults.standard.data(forKey: key), let m = try? JSONDecoder().decode([AskMessage].self, from: d) {
            // A job that was running when the app was closed didn't finish: say so.
            messages = m.map { var x = $0; if x.isActive { x.status = "failed"; x.error = true; x.text = "This stopped when the app was closed. Ask again to run it." }; return x }
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(Array(messages.suffix(40))) { UserDefaults.standard.set(d, forKey: key) }
    }

    func clear() { messages.removeAll { !$0.isActive }; save() }
    var busy: Bool { messages.contains { $0.isActive } }
    var usesDevice: Bool { !preferOnline && OnDeviceAI.isAvailable }
    /// Jobs worth showing on the Plan tab: running ones, and finished ones not yet put away.
    var backgroundJobs: [AskMessage] { messages.filter { $0.isJob && !$0.dismissed && ($0.isActive || $0.updated > Date().addingTimeInterval(-12 * 3600)) && $0.origin == "plan" } }

    func dismiss(_ id: UUID) { updateJob(id) { $0.dismissed = true } }

    func updateJob(_ id: UUID, _ change: (inout AskMessage) -> Void) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[i]); messages[i].updated = Date(); save()
    }

    /// Adds a question and starts it (or queues it behind the one that's running).
    func send(_ raw: String, store: TripStore, origin: String = "ask", forceOnline: Bool = false) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        messages.append(AskMessage(role: "user", text: text))
        var job = AskMessage(role: "assistant", text: "")
        job.status = "queued"; job.goal = text; job.origin = origin; job.source = forceOnline ? "online" : ""
        job.steps = [JobStep(title: "Waiting for the planner", state: .pending)]
        messages.append(job); save()
        JobNotice.prepare()
        if !running { Task { await runQueue(store: store) } }
    }

    private func runQueue(store: TripStore) async {
        running = true
        defer { running = false }
        while let job = messages.first(where: { $0.status == "queued" }) {
            let bg = UIApplication.shared.beginBackgroundTask(withName: "planner") {}
            await run(job, store: store)
            UIApplication.shared.endBackgroundTask(bg)
        }
    }

    private func run(_ job: AskMessage, store: TripStore) async {
        guard let qi = messages.firstIndex(where: { $0.id == job.id }) else { return }
        let text = job.goal, forceOnline = job.source == "online"
        let history = messages[..<max(0, qi - 1)].filter { !$0.error && !$0.isActive && !$0.text.isEmpty }
        updateJob(job.id) { $0.status = "working"; $0.steps = [] }
        let progress = JobProgress(model: self, messageId: job.id, goal: text, trip: store.tripInfo?.title ?? "Trippy")

        let read = progress.begin("Read the trip")
        progress.finish(read, tripLine(store))

        var deviceError: String?
        #if canImport(FoundationModels)
        if !forceOnline && usesDevice {
            if #available(iOS 26.0, *) {
                let think = progress.begin("Work it out on this iPhone", detail: "Apple Intelligence, with Apple Maps for places")
                let t0 = Date()
                do {
                    let (reply, props, dropped) = try await OnDevicePlanner.ask(text, history: Array(history), store: store, progress: progress)
                    progress.finish(think, "Answered in \(Int(Date().timeIntervalSince(t0).rounded())) s")
                    let check = progress.begin("Check suggestions against Apple Maps")
                    progress.finish(check, props.isEmpty && dropped == 0 ? "No places to check" : "\(props.count) kept\(dropped > 0 ? ", \(dropped) dropped (not found in Apple Maps)" : "")")
                    complete(job.id, progress: progress, text: reply, proposals: props, source: "device")
                    return
                } catch {
                    deviceError = OnDeviceAI.describe(error)
                    progress.finish(think, "Couldn't answer: \(deviceError!)", failed: true)
                    aiLog.error("on-device planner failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
        #endif
        let online = progress.begin("Ask Trippy's online planner", detail: "It searches OpenStreetMap and reads the shared trip")
        do {
            let msgs: [JSONValue] = (Array(history) + [AskMessage(role: "user", text: text)]).map { ["role": .string($0.role), "text": .string($0.text)] }
            let out = try await store.api("ai", ["messages": .array(msgs), "viewAs": .string(store.viewAs), "today": .string(Day.today)])
            let props = (out["proposals"]?.array ?? []).compactMap(\.object)
            let tools = (out["tools"]?.array ?? []).compactMap { $0.string ?? $0["name"]?.string }
            progress.finish(online, tools.isEmpty ? "Answered" : "Looked up: \(Array(NSOrderedSet(array: tools)).compactMap { $0 as? String }.joined(separator: ", "))")
            complete(job.id, progress: progress, text: out["text"]?.string ?? "", proposals: props, source: "online")
        } catch {
            let msg: String
            let f = error as? API.Failure
            if case .passcode? = f { msg = "Enter the trip passcode first (Settings)." }
            else if case .offline? = f { msg = "You're offline, and the planner on this iPhone couldn't answer that. Ask again when you have a connection." }
            else { msg = error.localizedDescription }
            progress.finish(online, msg, failed: true)
            let full = deviceError.map { "The planner on this iPhone couldn't answer (\($0)), and the online planner said: \(msg)" } ?? msg
            updateJob(job.id) { $0.status = "failed"; $0.error = true; $0.text = full }
            progress.end(failed: true, summary: msg)
            JobNotice.finished(goal: text, summary: msg, failed: true)
        }
    }

    private func complete(_ id: UUID, progress: JobProgress, text: String, proposals: [JSONObject], source: String) {
        updateJob(id) { $0.status = "done"; $0.text = text; $0.proposals = proposals; $0.source = source }
        let summary = proposals.isEmpty ? "Answered" : "\(proposals.count) suggestion\(proposals.count == 1 ? "" : "s") to review"
        progress.end(failed: false, summary: summary)
        JobNotice.finished(goal: messages.first { $0.id == id }?.goal ?? "", summary: summary, failed: false)
    }

    private func tripLine(_ s: TripStore) -> String {
        let T = s.tripInfo
        let days = Day.days(T?.start ?? "", T?.end ?? "").count
        let cities = s.cities.map(\.name)
        return [days > 0 ? "\(days) days" : nil, cities.isEmpty ? nil : cities.joined(separator: " and "), "\(s.spots.count) saved places",
                "\(s.people.count) traveller\(s.people.count == 1 ? "" : "s")"].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: proposals

    func setAdded(_ mi: Int, _ pi: Int, _ id: String) {
        guard messages.indices.contains(mi), messages[mi].proposals.indices.contains(pi) else { return }
        messages[mi].proposals[pi]["added"] = .string(id); save()
    }
    func setNoped(_ mi: Int, _ pi: Int, _ on: Bool) {
        guard messages.indices.contains(mi), messages[mi].proposals.indices.contains(pi) else { return }
        messages[mi].proposals[pi]["noped"] = .bool(on); save()
    }

    /// Turns an accepted proposal into a shared record (same rules as the web app) and returns its id.
    static func accept(_ p0: JSONObject, store s: TripStore) -> String {
        var p = p0
        for k in ["title", "note", "where"] where p[k] != nil { p[k] = .string(Ids.hide(p.str(k), store: s)) }
        let order: JSONValue = .number((Date().timeIntervalSince1970 * 1000).rounded())
        switch p.str("type") {
        case "city":
            if let have = s.list("city").first(where: { (!p.str("osm").isEmpty && $0.data.str("osm") == p.str("osm")) || $0.data.str("name") == p.str("name") }) {
                if have.data.str("country").isEmpty, !p.str("country").isEmpty { s.update(have.id, ["country": .string(p.str("country"))]) }
                return have.id
            }
            let id = TripStore.newId("city")
            s.put(id, kind: "city", data: ["name": .string(p.str("name")), "ll": p["ll"] ?? .null, "osm": .string(p.str("osm")), "country": .string(p.str("country")), "by": "ai", "order": order])
            return id
        case "area":
            if let have = s.list("hood").first(where: { (!p.str("osm").isEmpty && $0.data.str("osm") == p.str("osm")) || $0.data.str("name") == p.str("name") }) { return have.id }
            let id = TripStore.newId("hood")
            s.put(id, kind: "hood", data: ["name": .string(p.str("name")), "ll": p["ll"] ?? .null, "osm": .string(p.str("osm")), "r": [85, 85], "gw": "", "city": .string(p.str("city")),
                                           "note": .string(p.str("note")), "by": "ai", "order": order])
            return id
        case "stay":
            // A stay outside the trip's dates (or on a trip without dates) moves the dates to fit,
            // rather than being refused.
            let from = p.str("from"), to = p.str("to")
            if Day.ok(from), Day.ok(to), let T = s.tripInfo {
                var patch: JSONObject = [:]
                if !Day.ok(T.start) || from < T.start { patch["start"] = .string(from) }
                if !Day.ok(T.end) || to > T.end { patch["end"] = .string(to) }
                if !patch.isEmpty { s.update("trip", patch) }
            }
            let id = TripStore.newId("leg")
            s.put(id, kind: "leg", data: ["from": .string(p.str("from")), "to": .string(p.str("to")), "city": .string(p.str("city")), "where": .string(p.str("where")),
                                          "who": p["who"] ?? [], "approx": false, "by": "ai", "order": order])
            return id
        case "spot":
            let place = p["place"]?.object
            if let place, let have = s.spots.first(where: { (!place.str("osm").isEmpty && $0.place?.osm == place.str("osm")) || (!place.str("apple").isEmpty && $0.place?.apple == place.str("apple")) }) { return have.id }
            let ll = p["ll"]?.latLon ?? place?.ll()
            let hood = (s.hood(p.str("hood")) ?? s.nearestHood(ll))?.id ?? ""
            let id = TripStore.newId("spot")
            var data: JSONObject = ["hood": .string(hood), "cat": .string(p.str("cat").isEmpty ? "see" : p.str("cat")), "name": .string(p.str("name")), "note": .string(p.str("note")),
                                    "tags": [], "who": p["who"] ?? [], "ll": ll?.json ?? .null, "by": "ai", "order": order]
            if let place { data["place"] = .object(place) }
            s.put(id, kind: "spot", data: data)
            return id
        case "walk":
            // Saved the same way the photo walk screen saves one, so it shows on the map and the web.
            guard var w = p["walk"]?.object else { return "" }
            let loop = w["loop"]?.bool ?? true
            w["title"] = .string(p.str("title"))
            w["from"] = ["name": .string(p.str("from")), "ll": w["start"] ?? .null]
            w["to"] = ["name": .string(loop ? p.str("from") : p.str("to")), "ll": w["end"] ?? .null]
            for k in ["pool", "start", "end", "reachKm", "debug"] { w[k] = nil }
            w["who"] = p["who"] ?? []; w["order"] = order; w["by"] = "ai"
            let id = TripStore.newId("walk")
            s.put(id, kind: "walk", data: w)
            if Day.ok(p.str("date")) {
                s.put(TripStore.newId("plan"), kind: "plan", data: ["date": .string(p.str("date")), "time": "", "title": .string(p.str("title")), "kind": "note", "walk": .string(id),
                                                                "who": p["who"] ?? [], "order": order])
            }
            return id
        case "plan":
            var spot = p.str("spot")
            if spot.isEmpty, let place = p["place"]?.object {
                let cat = Category(rawValue: p.str("cat")) != nil ? p.str("cat") : (place.str("cuisine").isEmpty ? "see" : "eat")
                spot = accept(["type": "spot", "name": .string(place.str("name")), "note": .string(p.str("note")), "cat": .string(cat), "who": p["who"] ?? [],
                               "ll": place["ll"] ?? .null, "place": .object(place)], store: s)
            }
            let id = TripStore.newId("plan")
            s.put(id, kind: "plan", data: ["date": .string(p.str("date")), "time": .string(p.str("time")), "title": .string(p.str("title")), "kind": "note", "who": p["who"] ?? [],
                                           "spot": .string(spot), "note": .string(p.str("note")), "by": "ai", "order": order])
            return id
        default:
            let id = TripStore.newId("task")
            let note = p.str("note")
            s.put(id, kind: "task", data: ["group": "now", "date": .string(p.str("date")), "text": .string(p.str("title") + (note.isEmpty ? "" : " (\(note))")), "optional": false,
                                           "link": .null, "owner": p["owner"] ?? [], "by": "ai", "order": order])
            return id
        }
    }
}

/// Record ids ("city:u…") are for the app and the planner, never for people (src/ids.js).
@MainActor
enum Ids {
    static func hide(_ text: String, store: TripStore) -> String {
        let kinds = "(?:city|hood|spot|leg|plan|task|person|group):[\\w-]+"
        var t = text.replacingOccurrences(of: "\\s*\\(\(kinds)\\)", with: "", options: .regularExpression)
        guard let re = try? NSRegularExpression(pattern: "\\b\(kinds)") else { return t }
        for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
            guard let r = Range(m.range, in: t) else { continue }
            let id = String(t[r])
            if let rec = store.get(id) { t.replaceSubrange(r, with: rec.data.str("name").isEmpty ? rec.data.str("title") : rec.data.str("name")) }
        }
        return t
    }
}
