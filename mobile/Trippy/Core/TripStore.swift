import Foundation
import Network
import Observation

/// Offline-first shared data for one trip, the same protocol as the web app's src/data.js:
/// every change applies on this phone at once, is queued, and is sent to /api/sync; other
/// people's changes come back the same way. Records are last-writer-wins by `ts`.
@MainActor
@Observable
final class TripStore {
    enum Status: Equatable { case idle, syncing, synced, offline, error, passcode }
    enum AuthError: Equatable { case wrong, locked(Int) }

    let trip: TripRef
    private(set) var records: [String: Record] = [:]
    private(set) var pending: [String: Record] = [:]
    private(set) var seq: Double = 0
    private(set) var status: Status = .idle
    private(set) var authError: AuthError?
    /// Bumped on every change, so views and widgets can cheaply notice one.
    private(set) var revision = 0
    /// Local changes the server refused since the last time this was read (for a notice).
    var rejectedCount = 0
    var onChange: (() -> Void)?

    @ObservationIgnored private var inflight: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var refusedKey: String?
    @ObservationIgnored private var lockedUntil = Date.distantPast
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private(set) var online = true

    init(trip: TripRef) {
        self.trip = trip
        load()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let was = self.online
                self.online = path.status == .satisfied
                if self.online && !was { self.sync() }
                if !self.online { self.setStatus(.offline) }
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }

    // MARK: files

    nonisolated static func fileURL(tripId: String) -> URL {
        AppGroup.directory.appendingPathComponent(tripId.isEmpty ? "trip-db-v1.json" : "trip-db-v1-\(tripId).json")
    }
    nonisolated static func deleteLocalFiles(tripId: String) {
        try? FileManager.default.removeItem(at: fileURL(tripId: tripId))
        let d = UserDefaults.standard
        for k in ["trip-ask-v1", "trip-view-as", "trip-nudges-hidden"] { d.removeObject(forKey: "\(k):\(tripId)") }
    }

    private struct Saved: Codable { var records: [String: Record]; var seq: Double; var pending: [String: Record] }

    private func load() {
        guard let d = try? Data(contentsOf: Self.fileURL(tripId: trip.id)), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        records = s.records; seq = s.seq; pending = s.pending
    }
    private func save() {
        let s = Saved(records: records, seq: seq, pending: pending)
        guard let d = try? JSONEncoder().encode(s) else { return }
        try? d.write(to: Self.fileURL(tripId: trip.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    /// Seeds a brand-new trip's queue with its first records (from the setup).
    func seed(_ recs: [Record]) {
        for r in recs { records[r.id] = r; pending[r.id] = r }
        changed()
        schedule(after: 0.1)
    }

    private func changed() {
        revision += 1
        save()
        onChange?()
    }
    /// Something kept outside the records changed ("viewing as", hidden nudges): redraw.
    func viewAsRevision() { revision += 1; onChange?() }
    private func setStatus(_ s: Status) { if status != s { status = s } }

    // MARK: reading

    func get(_ id: String) -> Record? { guard let r = records[id], !r.deleted else { return nil }; return r }
    func list(_ kind: String, deleted: Bool = false) -> [Record] {
        records.values.filter { $0.kind == kind && $0.deleted == deleted }
            .sorted { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }
    }
    func flag(_ id: String) -> Bool { get(id)?.data.flag("v") ?? false }
    var pendingCount: Int { pending.count }
    var hasTrip: Bool { self.get("trip") != nil }

    // MARK: writing

    @discardableResult
    func put(_ id: String, kind: String, data: JSONObject, deleted: Bool = false) -> Record {
        let now = Date().timeIntervalSince1970 * 1000
        let ts = max(now.rounded(.down), (records[id]?.ts ?? 0) + 1)
        let r = Record(id: id, kind: kind, data: data, deleted: deleted, ts: ts)
        records[id] = r; pending[id] = r
        changed()
        schedule(after: 0.25)
        return r
    }
    func update(_ id: String, _ patch: JSONObject) {
        guard let r = records[id] else { return }
        put(id, kind: r.kind, data: r.data.merging(patch) { _, new in new })
    }
    func remove(_ id: String) { if let r = records[id] { put(id, kind: r.kind, data: r.data, deleted: true) } }
    func restore(_ id: String) { if let r = records[id] { put(id, kind: r.kind, data: r.data, deleted: false) } }
    func setFlag(_ id: String, kind: String, _ on: Bool) { put(id, kind: kind, data: ["v": .number(on ? 1 : 0)], deleted: !on) }

    nonisolated static func newId(_ kind: String) -> String {
        let t = String(Int64(Date().timeIntervalSince1970 * 1000), radix: 36)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        let r = String((0..<4).map { _ in alphabet.randomElement()! })
        return "\(kind):u\(t)\(r)"
    }

    // MARK: sync

    func start() {
        sync()
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                await MainActor.run { _ = self?.sync() }
            }
        }
    }
    func stop() { timer?.cancel(); timer = nil }

    private func schedule(after seconds: Double) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.sync()
        }
    }

    /// The passcode for the shared (legacy) trip was changed on this phone.

    @discardableResult
    func sync() -> Task<Void, Never> {
        if let inflight { return inflight }
        let t = Task { [weak self] in
            guard let self else { return }
            await self.runSync()
            self.inflight = nil
        }
        inflight = t
        return t
    }

    private func runSync() async {
        if let refusedKey, refusedKey == trip.key { return }
        if Date() < lockedUntil { return }
        guard online else { setStatus(.offline); return }
        setStatus(.syncing)
        let sent = Array(pending.values)
        let ops: [JSONValue] = sent.map { r in
            ["id": .string(r.id), "kind": .string(r.kind), "data": .object(r.data), "deleted": .bool(r.deleted), "ts": .number(r.ts)]
        }
        do {
            let out = try await API.post("sync", body: ["since": .number(max(0, seq - 25)), "ops": .array(ops)], trip: trip)
            authError = nil
            for op in sent where pending[op.id]?.ts == op.ts { pending[op.id] = nil }
            var any = false
            for id in out["rejected"]?.stringList ?? [] where pending[id] == nil && records[id] != nil {
                records[id] = nil; any = true; rejectedCount += 1
            }
            for v in out["records"]?.array ?? [] {
                guard let d = try? JSONEncoder().encode(v), let r = try? JSONDecoder().decode(Record.self, from: d) else { continue }
                if let mine = pending[r.id], mine.ts > r.ts { continue }
                let local = records[r.id]
                if local == nil || local!.ts != r.ts || local!.deleted != r.deleted || local!.data != r.data { records[r.id] = r; any = true }
            }
            seq = max(seq, out["seq"]?.double ?? 0)
            if any { changed() } else { save() }
            setStatus(pending.isEmpty ? .synced : .syncing)
            if !pending.isEmpty { schedule(after: 0.5) }
        } catch API.Failure.passcode {
            authError = .wrong; refusedKey = trip.key; setStatus(.passcode)
        } catch API.Failure.locked(let m) {
            authError = .locked(m); lockedUntil = Date().addingTimeInterval(Double(m) * 60); setStatus(.passcode)
        } catch API.Failure.offline {
            setStatus(.offline); schedule(after: 15)
        } catch {
            setStatus(online ? .error : .offline); schedule(after: 15)
        }
    }

    /// Server helpers (place search, AI, backups, photo walks) with this trip's key.
    func api(_ path: String, _ body: JSONValue) async throws -> JSONValue {
        if Date() < lockedUntil { throw API.Failure.locked(minutes: max(1, Int(lockedUntil.timeIntervalSinceNow / 60))) }
        do { return try await API.post(path, body: body, trip: trip) }
        catch API.Failure.passcode { authError = .wrong; refusedKey = trip.key; setStatus(.passcode); throw API.Failure.passcode }
    }

    var exportJSON: Data {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(Array(records.values).sorted { $0.id < $1.id })) ?? Data()
    }
}

enum AppGroup {
    static let id = "group.com.diwaspoudel.trippy"
    /// The shared container (so the widgets can read the snapshot), or Application Support
    /// when the App Group isn't set up.
    static var directory: URL {
        if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) { return u }
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
